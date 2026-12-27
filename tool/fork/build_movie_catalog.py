#!/usr/bin/env python3
"""Build a public CC0 snapshot from Wikidata. No user or app data is read.

From the repo root: python3 -I tool/fork/build_movie_catalog.py --cache /tmp/films
Keep the cache to resume an interrupted run or rebuild offline. Start with an
empty directory to update. Only this maintainer command contacts Wikidata.
"""

import argparse
import ast
from collections import Counter, defaultdict
from datetime import date
import gzip
import hashlib
import json
from pathlib import Path
import re
import time
import unicodedata
import urllib.error
import urllib.parse
import urllib.request

ROOT = Path(__file__).resolve().parents[2]
ASSET = ROOT / 'assets/fork/movies/catalog.json.gz'
WDQS = 'https://query.wikidata.org/sparql'
AGENT = 'TetheredCatalog/1.0 (https://github.com/m0nstrum/Togetherly)'
LIMITS = {'movie': 900, 'tv-series': 300, 'cartoon': 150, 'anime': 150}
# Oversample. Animation is often both a film and an animated film.
POOL = {
    'Q11424': 1250, 'Q5398426': 470, 'Q202866': 200, 'Q29168811': 180,
    'Q581714': 165, 'Q63952888': 220, 'Q20650540': 150,
}
QID = re.compile(r'Q[1-9][0-9]{0,12}')
PROPS = ('P31', 'P136', 'P2603', 'P345', 'P577', 'P580', 'P495', 'P364', 'P57')


def tables():
    """Read the same constants as the search service without importing its code."""
    source = ROOT / 'pocketbase/hotpath/movies.py'
    wanted = {'_KINDS', '_KIND_RANK', 'ADULT', '_GENRE_GROUPS', 'GENRE_NAMES',
              '_GENRE_ZH', 'LANGS', '_ZH_VARIANTS'}
    values = {n.targets[0].id: ast.literal_eval(n.value)
              for n in ast.parse(source.read_text(encoding='utf8')).body
              if isinstance(n, ast.Assign) and isinstance(n.targets[0], ast.Name)
              and n.targets[0].id in wanted}
    if set(values) != wanted:
        raise ValueError('Search tables changed, review before regenerating')
    for key, zh in values['_GENRE_ZH'].items():
        values['GENRE_NAMES'][key]['zh'] = zh
    return values


T = tables()
GENRES = {qid: key for key, qids in T['_GENRE_GROUPS'].items() for qid in qids.split()}
LANGS = (*T['LANGS'], *T['_ZH_VARIANTS'], 'mul')


class Source:
    def __init__(self, cache, offline=False):
        self.cache = cache
        self.offline = offline
        self.next = 0

    def query(self, query):
        key = hashlib.sha256(query.encode()).hexdigest()
        path = self.cache / (key + '.json.gz')
        if path.is_file():
            return json.loads(gzip.decompress(path.read_bytes()))
        if self.offline:
            raise ValueError(f'Missing query in offline cache: {key}')
        params = urllib.parse.urlencode({'query': query, 'format': 'json'})
        req = urllib.request.Request(WDQS + '?' + params, headers={
            'User-Agent': AGENT, 'Accept': 'application/sparql-results+json'})
        for attempt in range(3):
            time.sleep(max(0, self.next - time.monotonic()))
            start = time.monotonic()
            try:
                with urllib.request.urlopen(req, timeout=70) as response:
                    rows = json.load(response)['results']['bindings']
                # Sequential, leave idle time even for cache hits at WDQS.
                self.next = time.monotonic() + max(2, time.monotonic() - start)
                if not rows:
                    raise ValueError('WDQS returned no data')
                dump(path, rows)
                return rows
            except urllib.error.HTTPError as error:
                if error.code not in (429, 502, 503, 504) or attempt == 2:
                    raise
                delay = int(error.headers.get('Retry-After', '0'))
                self.next = time.monotonic() + max(30 * (attempt + 1), delay)
                print('WDQS', error.code, 'retrying after backoff', flush=True)


def dump(path, content):
    data = json.dumps(content, ensure_ascii=False, sort_keys=True, separators=(',', ':'))
    path.parent.mkdir(parents=True, exist_ok=True)
    part = path.with_suffix('.part')
    part.write_bytes(gzip.compress(data.encode('utf8'), mtime=0))
    part.replace(path)


def item(cell):
    prefix = 'http://www.wikidata.org/entity/'
    value = cell['value']
    if cell['type'] == 'uri' and value.startswith(prefix):
        q = value[len(prefix):]
        if QID.fullmatch(q):
            return q
    raise ValueError('Invalid Wikidata identifier')


def candidates(source):
    scores = {}
    for kind, count in POOL.items():
        print('Pool', kind, flush=True)
        rows = source.query(f'''SELECT ?film ?n WHERE {{
  ?film wdt:P31 wd:{kind} ; wikibase:sitelinks ?n .
  FILTER(?n >= 5)
}} ORDER BY DESC(?n) ?film LIMIT {count}''')
        for row in rows:
            q, n = item(row['film']), int(row['n']['value'])
            scores[q] = max(scores.get(q, 0), n)
        print(len(rows), 'total distinct', len(scores), flush=True)
    return dict(sorted(scores.items(), key=lambda it: (-it[1], it[0])))


def details(source, ids, props=()):
    if any(not QID.fullmatch(q) for q in ids):
        raise ValueError('Unexpected identifier')
    films = ' '.join('wd:' + q for q in ids)
    languages = ','.join('"' + lang + '"' for lang in LANGS)
    keys = ' '.join('wdt:' + p for p in props)
    rows = source.query(f'''SELECT ?film ?p ?v WHERE {{
  VALUES ?film {{ {films} }}
  VALUES ?p {{ rdfs:label {keys} }}
  ?film ?p ?v .
  FILTER(?p != rdfs:label || LANG(?v) IN ({languages}))
}}''')
    data = {q: defaultdict(set) for q in ids}
    for row in rows:
        rec, key, v = data[item(row['film'])], row['p']['value'], row['v']
        if key == 'http://www.w3.org/2000/01/rdf-schema#label':
            lang = v['xml:lang']
            if lang in LANGS:
                rec[lang].add(v['value'])
        else:
            prop = key.rsplit('/', 1)[-1]
            if prop in props and v['type'] != 'bnode':
                if prop in ('P31', 'P136', 'P495', 'P364', 'P57'):
                    if v['type'] == 'uri' and QID.fullmatch(v['value'].split('/')[-1]):
                        rec[prop].add(item(v))
                else:
                    rec[prop].add(v['value'])
    return data


def labels(rec):
    result = {}
    for lang in LANGS:
        for raw in sorted(rec.get(lang, [])):
            label = ' '.join(unicodedata.normalize('NFC', raw).split())
            if (not label or len(label) > 250 or '://' in label or
                    any(unicodedata.category(c) in {'Cc', 'Cf', 'Cs'} for c in label)):
                continue
            result.setdefault('zh' if lang in T['_ZH_VARIANTS'] else lang, label)
            break
    if 'en' not in result and 'mul' in result:
        result['en'] = result['mul']
    result.pop('mul', None)
    return {k: v for k, v in result.items() if k == 'en' or v != result.get('en')}


def compact(qid, rec, through):
    """Omit unsupported titles, adult class/genre and unreleased titles."""
    classes = rec.get('P31', set())
    genres = rec.get('P136', set())
    if T['ADULT'].intersection(classes | genres):
        return None
    kinds = [v for k, v in T['_KINDS'].items() if k in classes]
    names = labels(rec)
    if not kinds or 'en' not in names:
        return None
    kind = max(kinds, key=lambda value: T['_KIND_RANK'].get(value, 0))

    def year(prop):
        years = [int(raw[:4]) for raw in rec.get(prop, [])
                 if re.match(r'^[12][0-9]{3}-', raw) and int(raw[:4]) >= 1888]
        return min(years, default=None)

    released = year('P577') or year('P580')
    if not released or released > through:
        return None
    # Stable order independent of the order WDQS chose for a multi-valued property.
    known = list(dict.fromkeys(code for q, code in GENRES.items() if q in genres))
    movie = {'qid': qid, 'kind': kind, 'names': names, 'year': released, 'genres': known[:3]}
    for field, prop in [('country', 'P495'), ('language', 'P364'), ('director', 'P57')]:
        ids = sorted(rec.get(prop, []), key=lambda q: int(q[1:]))
        if ids:
            movie[field] = ids[0]
    for kp in sorted(rec.get('P2603', [])):
        if re.fullmatch('[1-9][0-9]{0,9}', kp):
            movie['kp'] = int(kp)
            break
    for imdb in sorted(rec.get('P345', [])):
        if re.fullmatch('tt[0-9]{5,12}', imdb):
            movie['imdb'] = imdb
            break
    return movie


def batches(ids, size=80):
    for start in range(0, len(ids), size):
        yield ids[start:start + size]


def build(source, through):
    pool = candidates(source)
    chosen = []
    filled = Counter()
    seen = set()
    for chunk in batches(list(pool)):
        raw = details(source, chunk, PROPS)
        for q in chunk:
            film = compact(q, raw[q], through)
            if film is None:
                continue
            kind = film['kind']
            bucket = 'cartoon' if kind == 'animated-series' else kind
            aliases = {film[k] for k in ('kp', 'imdb', 'qid') if k in film}
            if filled[bucket] < LIMITS[bucket] and not seen.intersection(aliases):
                filled[bucket] += 1
                seen.update(aliases)
                chosen.append(film)
        print(len(chosen), 'selected', dict(filled), flush=True)
        if filled == LIMITS:
            break
    if filled != LIMITS:
        raise ValueError(f'Incomplete catalog, review the candidate pool: {filled}')
    people = sorted({m[k] for m in chosen for k in ('country', 'director') if k in m})
    names = {}
    for chunk in batches(people):
        for q, record in details(source, chunk).items():
            if values := labels(record):
                names[q] = values
        print(len(names), 'country and director labels', flush=True)
    return {'version': 1, 'through': through, 'source': 'Wikidata CC0',
            'films': chosen, 'labels': names, 'genres': T['GENRE_NAMES']}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--cache', required=True, type=Path)
    parser.add_argument('--through', type=int, default=date.today().year)
    parser.add_argument('--offline', action='store_true')
    parser.add_argument('--out', type=Path, default=ASSET)
    args = parser.parse_args()
    data = build(Source(args.cache, args.offline), args.through)
    dump(args.out, data)
    print(len(data['films']), 'titles,', args.out.stat().st_size, 'bytes')


if __name__ == '__main__':
    main()
