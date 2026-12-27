import 'dart:async';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:love_app/fork/memories/photo_batch.dart'
    show PhotoBatch, PhotoUploader;
import 'package:love_app/models/memory_frames.dart';
import 'package:love_app/models/upload_failure.dart';
import 'package:love_app/services/memory_submission.dart';

void main() {
  late bool current;
  final requests = <({String path, String destination, bool clean})>[];
  final saves = <MemoryAttachments>[];
  final photo = MemoryFrame.picked('frame.jpg'),
      video = MemoryFrame.picked('clip.mov');
  final clips = MemoryFrames([video]);
  late MemorySubmission form;
  Future<UploadOutcome> Function(String)? onUpload;
  Future<File?> Function(String)? thumbnail;
  Future<List<String>?> batch(List<String> paths, PhotoUploader upload) async {
    final result = await PhotoBatch.upload(paths, upload);
    return result.complete ? result.urls : null;
  }

  Future<bool> write(MemoryAttachments record) async {
    saves.add(record);
    return true;
  }

  setUp(() {
    requests.clear();
    saves.clear();
    current = true;
    onUpload = null;
    thumbnail = null;
    form = MemorySubmission(
      groupId: 'pair',
      active: () => current,
      thumbnail: (path) => thumbnail?.call(path) ?? Future.value(),
      upload:
          (path, destination, {required active, required privateStill}) async {
            expect(active(), true);
            requests.add((
              path: path,
              destination: destination,
              clean: privateStill,
            ));
            return await onUpload?.call(path) ??
                UploadOutcome.ok('pb://media/item/$path');
          },
    );
  });
  test(
    'отказ локальной записи не считается успехом, доступен повтор',
    () async {
      expect(
        await form.submit(uploadPhotos: batch, persist: (_) async => false),
        MemorySaveResult.failed,
      );
      expect(
        await form.submit(uploadPhotos: batch, persist: write),
        MemorySaveResult.saved,
      );
      expect(saves, hasLength(1));
      expect(requests, isEmpty);
    },
  );
  test(
    'пока сохраняется запись, повторное нажатие не создаёт вторую',
    () async {
      final gate = Completer<bool>();
      final first = form.submit(
        uploadPhotos: batch,
        persist: (_) => gate.future,
      );
      expect(
        await form.submit(uploadPhotos: batch, persist: write),
        MemorySaveResult.busy,
      );
      gate.complete(true);
      expect(await first, MemorySaveResult.saved);
      expect(saves, isEmpty);
    },
  );
  test(
    'пара изменилась во время первого кадра, дальше ничего не отправляем',
    () async {
      onUpload = (path) async {
        current = false;
        return const UploadOutcome.ok('pb://media/item/frame.webp');
      };
      expect(
        await form.submit(
          frames: MemoryFrames([photo, photo, video]),
          uploadPhotos: batch,
          persist: write,
        ),
        MemorySaveResult.unavailable,
      );
      expect(requests.single.clean, isTrue);
      expect(requests.single.destination, startsWith('memories/pair/'));
      expect(saves, isEmpty);
    },
  );
  test('частичная загрузка не создаёт запись без всех кадров', () async {
    onUpload = (path) async => requests.length == 2
        ? const UploadOutcome.failed(UploadFailure.network)
        : const UploadOutcome.ok('pb://media/item/frame.webp');
    expect(
      await form.submit(
        frames: MemoryFrames([photo, photo, video]),
        uploadPhotos: batch,
        persist: write,
      ),
      MemorySaveResult.cancelled,
    );
    expect(requests.length, 2);
    expect(saves, isEmpty);
  });
  test('в смешанной записи сохраняются обложка, порядок и видео', () async {
    var generated = false;
    thumbnail = (_) async {
      generated = true;
      return null;
    };
    final media = MemoryFrames([photo, const MemoryFrame.kept('old'), video]);
    expect(
      await form.submit(frames: media, uploadPhotos: batch, persist: write),
      MemorySaveResult.saved,
    );
    expect(generated, isFalse);
    expect(saves.single.cover, 'pb://media/item/frame.jpg');
    expect(saves.single.photos, ['pb://media/item/frame.jpg', 'old']);
    expect(saves.single.video, 'pb://media/item/clip.mov');
    expect(requests.map((r) => r.clean), [true, false]);
  });
  test('два ролика требуют выбора до загрузки', () async {
    expect(
      await form.submit(
        frames: MemoryFrames([video, video]),
        uploadPhotos: batch,
        persist: write,
      ),
      MemorySaveResult.failed,
    );
    expect(requests, isEmpty);
    expect(saves, isEmpty);
  });
  test(
    'сбой обложки не мешает сохранить ролик, временный файл удаляется',
    () async {
      final dir = await Directory.systemTemp.createTemp('memory_thumb_');
      addTearDown(() => dir.delete(recursive: true));
      final thumb = await File('${dir.path}/thumb.jpg').writeAsBytes([1, 2]);
      thumbnail = (_) async => thumb;
      onUpload = (path) async {
        if (path == thumb.path) throw StateError('thumbnail upload failed');
        return const UploadOutcome.ok('localfile:///offline/video.mov');
      };
      expect(
        await form.submit(frames: clips, uploadPhotos: batch, persist: write),
        MemorySaveResult.saved,
      );
      expect(saves.single.cover, isNull);
      expect(saves.single.video, 'localfile:///offline/video.mov');
      expect(requests.last.clean, isTrue);
      expect(await thumb.exists(), isFalse);
    },
  );
  test('ошибка ролика или аудио оставляет форму открытой', () async {
    onUpload = (_) async => const UploadOutcome.failed(UploadFailure.tooLarge);
    for (final kind in MemoryUploadKind.values) {
      await expectLater(
        form.submit(
          frames: kind == MemoryUploadKind.video ? clips : null,
          musicPath: kind == MemoryUploadKind.music ? 'song.m4a' : null,
          uploadPhotos: batch,
          persist: write,
        ),
        throwsA(
          isA<MemoryUploadException>()
              .having((e) => e.kind, 'kind', kind)
              .having((e) => e.failure, 'failure', UploadFailure.tooLarge),
        ),
      );
    }
    expect(requests.last.destination, startsWith('music/pair/'));
    expect(saves, isEmpty);
  });
  test(
    'смена владельца между записью и ответом не показывает награду',
    () async {
      final result = await form.submit(
        uploadPhotos: batch,
        persist: (_) async {
          current = false;
          return true;
        },
      );
      expect(result, MemorySaveResult.unavailable);
      expect(
        await form.submit(uploadPhotos: batch, persist: write),
        MemorySaveResult.unavailable,
      );
      expect(saves, isEmpty);
    },
  );
}
