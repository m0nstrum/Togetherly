import 'package:flutter_test/flutter_test.dart';
import 'package:love_app/models/memory.dart';
import 'package:love_app/models/memory_photos.dart';

/// Выбор фото для виджета берёт снимки из ленты воспоминаний. Одна запись
/// бывает и с несколькими кадрами, и без единого.
Memory _photo(String id, {String? url, List<String>? urls, String? caption}) =>
    Memory(
      id: id,
      groupId: 'g',
      authorUid: 'u',
      authorName: 'Я',
      type: MemoryType.photo,
      imageUrl: url,
      imageUrls: urls,
      caption: caption,
      createdAt: DateTime(2026, 8, 1),
    );

void main() {
  test('секретная запись не показывает подпись и обложку в выборе', () {
    final secret = _photo('1', url: 'a', urls: ['a', 'b'], caption: 'Личное')
      ..isSecret = true;
    final visible = _photo('2', url: 'c', caption: 'Парк');
    final photos = photosFromMemories([secret, visible]);
    expect(photos, [(url: 'c', caption: 'Парк')]);
  });

  test('капсула появляется только со времени открытия', () {
    final now = DateTime.utc(2026, 12, 31, 12);
    final capsule = _photo('1', url: 'a', urls: ['a', 'b'])
      ..sealed = true
      ..openAt = now;
    final before = now.subtract(const Duration(microseconds: 1));
    expect(photosFromMemories([capsule], now: before), isEmpty);
    final opened = photosFromMemories([capsule], now: now);
    expect(opened.map((p) => p.url), ['a', 'b']);
    capsule.openAt = null;
    expect(photosFromMemories([capsule], now: now), isEmpty);
    capsule.openAt = now;
    capsule.isSecret = true;
    expect(photosFromMemories([capsule], now: now), isEmpty);
  });

  test('одна ссылка занимает только одну плитку при выборе', () {
    final out = photosFromMemories([
      _photo('1', url: 'a', urls: ['b', 'b'], caption: 'Первая'),
      _photo('2', url: 'b', urls: ['a', 'c'], caption: 'Вторая'),
    ]);
    expect(out.map((p) => p.url), ['a', 'b', 'c']);
    expect(out[1].caption, 'Первая');
  });

  test('берём и обложку, и остальные кадры записи', () {
    final out = photosFromMemories([
      _photo('1', url: 'a.jpg', urls: ['a.jpg', 'b.jpg'], caption: 'Прогулка'),
    ]);
    expect(out.map((p) => p.url), ['a.jpg', 'b.jpg']);
    expect(out.first.caption, 'Прогулка');
  });

  test('один кадр не задваивается', () {
    final out = photosFromMemories([
      _photo('1', url: 'a.jpg', urls: ['a.jpg']),
    ]);
    expect(out.length, 1);
  });

  test('записи других видов пропускаем', () {
    final note = Memory(
      id: '2',
      groupId: 'g',
      authorUid: 'u',
      authorName: 'Я',
      type: MemoryType.text,
      createdAt: DateTime(2026, 8, 1),
    );
    expect(photosFromMemories([note]), isEmpty);
  });

  // Обращение 256 (11.10.2026): снимок из листа выбора уезжает в виджет на
  // рабочем столе, а плитки листа ничем не закрыты.
  test('запись 18+ в выбор фото для виджета не попадает', () {
    final adult = _photo('5', url: 'x.jpg', urls: ['x.jpg', 'y.jpg'])
      ..isAdult = true;
    final out = photosFromMemories([adult, _photo('6', url: 'a.jpg')]);
    expect(out.map((p) => p.url), ['a.jpg']);
  });

  test('запись без единой ссылки не даёт битой плитки', () {
    expect(photosFromMemories([_photo('3')]), isEmpty);
    expect(photosFromMemories([_photo('4', url: '')]), isEmpty);
  });
}
