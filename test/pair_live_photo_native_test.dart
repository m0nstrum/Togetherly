// Cross-language contracts. See tool/fork/PairPlaybackTest.kt for executable
// widget binding, stale reference, file confinement and removal cases.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  const root = 'android/app/src/main/kotlin/com/togetherly/love/';
  String read(String path) => File(path).readAsStringSync();
  final provider = read('${root}LoveWidgetProvider.kt');
  final player = read('${root}PairPhotoPlayer.kt');
  final frames = read('${root}LivePhotoFrames.kt');
  final swift = read('ios/Runner/AppDelegate.swift');

  test('local clip channel is registered on both platforms', () {
    expect(
      read('${root}MainActivity.kt'),
      contains('LivePhotoFrames.register('),
    );
    expect(
      swift,
      contains('setupLivePhotoChannel(engineBridge.pluginRegistry)'),
    );
    for (final native in [swift, frames]) {
      for (final argument in ['tethered/live_photo', 'frames', 'stepMs']) {
        expect(native, contains('"$argument"'));
      }
    }
    expect(frames, contains('makeBackgroundTaskQueue()'));
    expect(frames, contains('media.setDataSource(it.fd)'));
    expect(swift, contains('Self.livePhotoFrames(URL(fileURLWithPath: path))'));
    expect(swift, contains('queue.async'));
  });

  test('one immutable tap targets exactly one installed widget', () {
    expect(
      provider,
      contains('getIntExtra(AppWidgetManager.EXTRA_APPWIDGET_ID'),
    );
    expect(
      provider,
      contains('putExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, widgetId)'),
    );
    expect(provider, contains('FLAG_IMMUTABLE'));
    expect(
      provider,
      contains('if (id !in manager.getAppWidgetIds(component)) return'),
    );
    expect(provider, contains('playback(context, prefs, id) == target'));
    expect(player, contains('partiallyUpdateAppWidget(target.id, views)'));
    expect(player, isNot(contains('getAppWidgetIds(')));
    for (final source in [provider, player]) {
      expect(source, isNot(contains('anim_sheet_path')));
      expect(source, isNot(contains('anim_manifest')));
    }
  });

  test('unbound widgets do not silently read another group’s fields', () {
    expect(
      provider,
      contains('groupId == widgetData.getString("love_widget_group_id"'),
    );
    expect(provider, contains('else -> "love.pending.'));
    final ios = read('ios/TogetherlyWidget/LoveWidget.swift');
    expect(ios, contains('owner == group'));
    expect(ios, contains('return shared ? name : "love.pending.'));
  });
}
