import 'package:flutter_test/flutter_test.dart';
import 'package:love_app/services/offline/memory_media_refs.dart';

void main() {
  const local = 'localfile:///app/offline/pending_media/aaaaaaaaaaaaaaa.jpg';
  const other = 'localfile:///app/offline/pending_media/bbbbbbbbbbbbbbb.m4a';
  const remote = 'pb://media/ccccccccccccccc/ready.jpg';

  test('обложка, альбом и звук проверяются до передачи', () {
    const data = {
      'imageUrl': local,
      'imageUrls': [local, remote, local],
      'sound': {'url': other, 'duration': 42},
      'caption': local,
    };
    expect(MemoryMediaRefs.local(data), {local, other});
    final photos = MemoryMediaRefs.replace(data, local, remote);
    expect(photos['imageUrls'], [remote, remote, remote]);
    expect(photos['imageUrl'], remote);
    expect(photos['caption'], local);
    expect(MemoryMediaRefs.local(photos), {other});
    final ready = MemoryMediaRefs.replace(photos, other, remote);
    expect(ready['sound'], {'url': remote, 'duration': 42});
    expect(MemoryMediaRefs.local(ready), isEmpty);
    expect(data['imageUrl'], local);
    expect(data['sound'], {'url': other, 'duration': 42});
  });

  test('все поля медиа в модели сохраняют свои позиции', () {
    for (final key in [
      'imageUrl',
      'videoUrl',
      'musicUrl',
      'musicCoverUrl',
      'bookCoverUrl',
      'moviePosterUrl',
    ]) {
      final original = {key: local, 'title': other};
      expect(MemoryMediaRefs.local(original), {local});
      expect(MemoryMediaRefs.replace(original, local, remote), {
        key: remote,
        'title': other,
      });
    }
  });

  test('подпись не даёт разрешения на чтение файла', () {
    expect(
      MemoryMediaRefs.local({'caption': local, 'imageUrls': null}),
      isEmpty,
    );
    expect(MemoryMediaRefs.local(null), isEmpty);
  });
}
