import 'dart:io';

import 'package:path_provider/path_provider.dart';
import 'package:video_compress/video_compress.dart';

import '../models/memory_frames.dart';
import '../models/upload_failure.dart';
import 'media_service.dart';
import 'offline/pb_id.dart';

typedef MemoryFileUpload =
    Future<UploadOutcome> Function(
      String path,
      String destination, {
      required bool Function() active,
      required bool privateStill,
    });
typedef MemoryPhotoUploadBatch =
    Future<List<String>?> Function(
      List<String> paths,
      Future<UploadOutcome> Function(String path, int index) upload,
    );

typedef MemoryAttachments = ({
  String? cover,
  List<String> photos,
  String? video,
  String? music,
});

enum MemorySaveResult { saved, cancelled, unavailable, failed, busy }

enum MemoryUploadKind { video, music }

final class MemoryUploadException implements Exception {
  const MemoryUploadException(this.kind, this.failure);
  final MemoryUploadKind kind;
  final UploadFailure failure;
}

/// Одна форма создания или редактирования воспоминания. Цель сохраняется
/// с открытия формы. После смены пары или аккаунта не загружаем файлы от
/// другого имени. Успех требует подтверждения локального хранилища и очереди.
final class MemorySubmission {
  MemorySubmission({
    required this.groupId,
    required this.active,
    MemoryFileUpload? upload,
    Future<File?> Function(String)? thumbnail,
  }) : _upload = upload ?? _send,
       _thumbnail = thumbnail ?? _makeThumbnail;

  final String groupId;
  final bool Function() active;
  final MemoryFileUpload _upload;
  final Future<File?> Function(String) _thumbnail;
  bool _saving = false;

  static Future<UploadOutcome> _send(
    String path,
    String destination, {
    required bool Function() active,
    required bool privateStill,
  }) => MediaService().uploadFileWithReason(
    path,
    destination,
    active: active,
    privateStill: privateStill,
  );

  static Future<File?> _makeThumbnail(String path) async {
    final bytes = await VideoCompress.getByteThumbnail(
      path,
      quality: 80,
      position: -1,
    ).timeout(const Duration(seconds: 30), onTimeout: () => null);
    if (bytes == null || bytes.isEmpty) return null;
    final temp = await getTemporaryDirectory();
    final file = File('${temp.path}/thumb_${newPbId()}.jpg');
    try {
      return await file.writeAsBytes(bytes);
    } catch (_) {
      await _discard(file);
      rethrow;
    }
  }

  static Future<void> _discard(File file) async {
    try {
      await file.delete();
    } on FileSystemException {
      // Система уже могла очистить каталог миниатюр.
    }
  }

  Future<String?> _cover(String path) async {
    File? file;
    try {
      file = await _thumbnail(path);
      if (file == null || !active()) return null;
      final sent = await _upload(
        file.path,
        'memories/$groupId/thumb_${newPbId()}.jpg',
        active: active,
        privateStill: true,
      );
      return sent.ref;
    } catch (_) {
      // Отсутствие обложки не мешает сохранить само видео.
      return null;
    } finally {
      if (file != null) await _discard(file);
    }
  }

  Future<UploadOutcome> _sendFile(
    String path, {
    bool photo = false,
    bool music = false,
  }) {
    if (!active()) throw const _DestinationChanged();
    final ext = path.split('.').last;
    final suffix = RegExp(r'^[a-zA-Z0-9]{1,10}$').hasMatch(ext) ? ext : 'bin';
    final folder = music ? 'music' : 'memories';
    return _upload(
      path,
      '$folder/$groupId/${newPbId()}.$suffix',
      active: active,
      privateStill: photo,
    );
  }

  Future<MemorySaveResult> submit({
    MemoryFrames? frames,
    String? musicPath,
    required MemoryPhotoUploadBatch uploadPhotos,
    required Future<bool> Function(MemoryAttachments attachments) persist,
  }) async {
    if (_saving) return MemorySaveResult.busy;
    if (groupId.isEmpty || !active()) return MemorySaveResult.unavailable;
    if (frames?.tooManyVideos == true) return MemorySaveResult.failed;
    _saving = true;
    try {
      final paths = frames?.newPhotos ?? const <String>[];
      final photos = paths.isEmpty
          ? const <String>[]
          : await uploadPhotos(
              paths,
              (path, _) => _sendFile(path, photo: true),
            );
      if (!active()) return MemorySaveResult.unavailable;
      if (photos == null) return MemorySaveResult.cancelled;
      final ordered = frames?.resolve(photos) ?? const <String>[];
      String? cover = ordered.firstOrNull;
      final clip = frames?.video;
      String? video;
      if (clip != null) {
        final sent = await _sendFile(clip);
        if (!active()) return MemorySaveResult.unavailable;
        video = sent.ref;
        if (video == null || video.isEmpty) {
          throw MemoryUploadException(
            MemoryUploadKind.video,
            sent.failure ?? UploadFailure.other,
          );
        }
        // В смешанной записи сохраняем выбранную пользователем обложку.
        cover ??= await _cover(clip);
        if (!active()) return MemorySaveResult.unavailable;
      }
      String? music;
      if (musicPath != null) {
        final sent = await _sendFile(musicPath, music: true);
        if (!active()) return MemorySaveResult.unavailable;
        music = sent.ref;
        if (music == null || music.isEmpty) {
          throw MemoryUploadException(
            MemoryUploadKind.music,
            sent.failure ?? UploadFailure.other,
          );
        }
      }
      final saved = await persist((
        cover: cover,
        photos: ordered,
        video: video,
        music: music,
      ));
      if (!active()) return MemorySaveResult.unavailable;
      return saved ? MemorySaveResult.saved : MemorySaveResult.failed;
    } on _DestinationChanged {
      return MemorySaveResult.unavailable;
    } finally {
      _saving = false;
    }
  }
}

final class _DestinationChanged implements Exception {
  const _DestinationChanged();
}
