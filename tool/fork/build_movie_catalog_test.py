"""Offline checks for the release snapshot builder. No calls to Wikidata."""
import gzip
import json
from pathlib import Path
import runpy
import tempfile
import unittest

builder = runpy.run_path(str(Path(__file__).with_name('build_movie_catalog.py')))


class CatalogTest(unittest.TestCase):
    def setUp(self):
        self.row = {'P31': {'Q11424'}, 'en': {'Sample'}, 'ru': {'Пример'},
                    'zh-hans': {'电影'}, 'P577': {'2000-01-02T00:00:00Z'},
                    'P136': {'Q157443'}, 'P2603': {'12345'}}

    def film(self):
        return builder['compact']('Q10', self.row, 2026)

    def test_adult_in_any_position(self):
        for field in ('P31', 'P136'):
            self.row[field].add('Q185529')
            self.assertIsNone(self.film())
            self.row[field].remove('Q185529')

    def test_only_known_kind_and_released(self):
        self.row['P31'] = {'Q5'}
        self.assertIsNone(self.film())
        self.row['P31'] = {'Q11424'}
        self.row['P577'] = {'2027-01-01T00:00:00Z'}
        self.assertIsNone(self.film())
        self.row['P577'].clear()
        self.assertIsNone(self.film())
        self.row['P580'] = {'1980-01-01T00:00:00Z', '1981-01-01T00:00:00Z'}
        self.assertEqual(self.film()['year'], 1980)

    def test_class_precedence_genres_and_labels_match_search(self):
        self.row['P31'].update({'Q202866', 'Q20650540'})
        film = self.film()
        self.assertEqual(film['kind'], 'anime')
        self.assertEqual(film['genres'], ['comedy'])
        self.assertEqual(film['names']['zh'], '电影')
        self.assertEqual(film['kp'], 12345)

    def test_link_fields_are_ids_not_untrusted_urls(self):
        self.row.update({'P2603': {'21/../abc'}, 'P345': {'javascript:alert(1)'},
                         'ru': {'a\u202eb', 'https://example.invalid'}})
        film = self.film()
        self.assertNotIn('kp', film)
        self.assertNotIn('imdb', film)
        self.assertNotIn('ru', film['names'])
        with self.assertRaises(ValueError):
            builder['details'](None, ['Q1 } UNION {'])

    def test_reproducible_output(self):
        with tempfile.TemporaryDirectory() as directory:
            p = Path(directory) / 'out.gz'
            builder['dump'](p, self.film())
            original = p.read_bytes()
            self.assertEqual(json.loads(gzip.decompress(original)), self.film())
            builder['dump'](p, dict(reversed(self.film().items())))
            self.assertEqual(original, p.read_bytes())


if __name__ == '__main__':
    unittest.main()
