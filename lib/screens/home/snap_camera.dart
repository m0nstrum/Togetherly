import 'dart:io';

import 'package:camera/camera.dart';
import 'package:flutter/material.dart';

/// The screen owns a single silent camera at a time. Device calls are
/// serialized there so switching lenses cannot race a start or stop.
abstract interface class SnapCamera {
  bool get canSwitch;
  bool get front;
  Widget preview();
  Future<void> start();
  Future<String> stop();
  Future<void> close();
}

Future<SnapCamera> openSnapCamera(bool front) async {
  final cameras = await availableCameras();
  if (cameras.isEmpty) throw StateError('No camera');
  final side = front ? CameraLensDirection.front : CameraLensDirection.back;
  final lens = cameras.firstWhere(
    (c) => c.lensDirection == side,
    orElse: () => cameras.first,
  );
  final controller = CameraController(
    lens,
    ResolutionPreset.medium,
    enableAudio: false,
  );
  try {
    await controller.initialize();
    final sides = cameras.map((c) => c.lensDirection).toSet();
    return _DeviceCamera(
      controller,
      sides.contains(CameraLensDirection.front) &&
          sides.contains(CameraLensDirection.back),
    );
  } catch (_) {
    await controller.dispose();
    rethrow;
  }
}

bool cameraAccessDenied(Object error) =>
    error is CameraException && error.code.startsWith('CameraAccess');

class _DeviceCamera implements SnapCamera {
  _DeviceCamera(this.controller, this.canSwitch);

  final CameraController controller;
  @override
  final bool canSwitch;
  @override
  bool get front =>
      controller.description.lensDirection == CameraLensDirection.front;

  @override
  Widget preview() => LayoutBuilder(
    builder: (context, box) {
      final portrait = box.maxWidth < box.maxHeight;
      final size = controller.value.previewSize ?? const Size(1, 1);
      return ClipRect(
        child: FittedBox(
          fit: BoxFit.cover,
          child: SizedBox(
            width: portrait ? size.height : size.width,
            height: portrait ? size.width : size.height,
            child: CameraPreview(controller),
          ),
        ),
      );
    },
  );

  @override
  Future<void> start() => controller.startVideoRecording();
  @override
  Future<String> stop() async => (await controller.stopVideoRecording()).path;

  @override
  Future<void> close() async {
    try {
      if (controller.value.isRecordingVideo) {
        final discarded = await controller.stopVideoRecording();
        File(discarded.path).delete().ignore();
      }
    } finally {
      await controller.dispose();
    }
  }
}
