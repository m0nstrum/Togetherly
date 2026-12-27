import 'package:flutter_test/flutter_test.dart';
import 'package:love_app/models/memory_frames.dart';

void main() {
  const a = 'pb://media/a/photo.webp', b = 'pb://media/b/photo.webp';
  const c = 'pb://media/c/photo.webp', d = 'pb://media/d/photo.webp';
  final added = [MemoryFrame.picked('c.jpg'), MemoryFrame.picked('d.jpg')];
  final initial = MemoryFrames.existing([a, b]).append(added);

  test('новая обложка не убирает старые кадры', () {
    final changed = initial.cover(3);
    expect(changed.newPhotos, ['d.jpg', 'c.jpg']);
    expect(changed.resolve([d, c]), [d, a, b, c]);
    expect(changed.cover(2).resolve([d, c]), [b, d, a, c]);
    expect(initial.resolve([c, d]), [a, b, c, d]);
  });
  test('удаление конкретного кадра после перестановок', () {
    final changed = initial.cover(2).remove(1);
    expect(changed.resolve([c, d]), [c, b, d]);
    expect(changed.remove(0).resolve([d]), [b, d]);
    expect(changed.remove(-1), same(changed));
    expect(changed.cover(8), same(changed));
    expect(() => changed.resolve([c]), throwsStateError);
    expect(() => changed.resolve([c, '']), throwsStateError);
  });
  test('пути с одинаковым именем учитываются отдельно', () {
    final same = MemoryFrames.existing([
      '',
      '/remote/file.jpg',
    ]).append([added.first, added.first]);
    expect(same.newPhotos, ['c.jpg', 'c.jpg']);
    expect(same.resolve([c, d]), ['/remote/file.jpg', c, d]);
  });
  test(
    'файл без расширения распознаётся по MIME, второе видео не теряется',
    () {
      final video = MemoryFrame.picked('clip', mimeType: 'video/quicktime');
      final mixed = initial.append([video]);
      expect(mixed.newPhotos, ['c.jpg', 'd.jpg']);
      expect(mixed.video, 'clip');
      expect(mixed.tooManyVideos, isFalse);
      final two = mixed.append([MemoryFrame.picked('2.M4V')]);
      expect(two.tooManyVideos, isTrue);
      expect(() => two.video, throwsStateError);
      expect(two.remove(4).video, '2.M4V');
      expect(
        MemoryFrame.picked('photo.mp4', mimeType: 'image/heic').video,
        isFalse,
      );
    },
  );

  test('обложка смешанной записи совпадает с первым сохранённым фото', () {
    final frames = MemoryFrames([MemoryFrame.picked('clip.mov'), ...added]);
    expect(frames.items.first.value, 'c.jpg');
    expect(frames.cover(2), same(frames));
    expect(frames.cover(1).resolve([d, c]).first, d);
    expect(frames.video, 'clip.mov');
  });
}
