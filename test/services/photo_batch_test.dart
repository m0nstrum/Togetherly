import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:love_app/services/photo_batch.dart';

void main() {
  const saved = 'pb://media/item/saved.jpg';
  const first = 'pb://media/new/first.webp';
  const second = 'pb://media/new/second.png';
  late PhotoBatch batch;
  final uploads = <String>[];
  final published = <List<String>>[];
  final memories = <String>[];
  var current = true;
  setUp(() {
    batch = PhotoBatch();
    uploads.clear();
    published.clear();
    memories.clear();
    current = true;
  });

  Future<void> save(
    List<String> paths, {
    Future<String?> Function(String)? upload,
    Future<bool> Function(String)? add,
    Future<bool> Function(List<String>)? publish,
    bool slots = false,
    bool clear = false,
    bool feed = false,
  }) => batch.save(
    paths,
    active: () => current,
    upload: (path) async {
      uploads.add(path);
      if (upload != null) return upload(path);
      return path == '/first' ? first : second;
    },
    publish: (urls) async {
      published.add(urls);
      return publish == null || await publish(urls);
    },
    addToFeed: feed
        ? (url) async {
            memories.add(url);
            return add == null || await add(url);
          }
        : null,
    slots: slots,
    allowClear: clear,
  );

  test(
    'a partial upload never replaces the previous carousel; retry reuses successes',
    () async {
      final selection = ['/first', saved, '/second'];
      await expectLater(
        save(
          selection,
          feed: true,
          upload: (p) async => p == '/first' ? first : null,
        ),
        throwsA(isA<PhotoBatchFailure>()),
      );
      expect(published, isEmpty);
      expect(memories, isEmpty);
      await save(selection, feed: true);
      expect(uploads, ['/first', '/second', '/second']);
      expect(memories, [first, second]);
      expect(published.single, [first, saved, second]);
    },
  );

  test(
    'upload exception and pending offline reference both keep the old photos',
    () async {
      for (final failure in [
        (String _) async => throw StateError('unavailable'),
        (String _) async => 'localfile://pending',
        (String _) async => '',
        (String _) async => 'pb://media/id/',
      ]) {
        await expectLater(
          save([saved, '/first'], upload: failure),
          throwsA(anything),
        );
      }
      expect(published, isEmpty);
    },
  );

  test(
    'user can remove a failed selection and reorder successful items',
    () async {
      await expectLater(
        save([
          '/first',
          '/second',
        ], upload: (p) async => p == '/first' ? first : null),
        throwsA(isA<PhotoBatchFailure>()),
      );
      await save([saved, '/first', '/first'], feed: true);
      expect(uploads, ['/first', '/second']);
      expect(memories, [first]);
      expect(published.single, [saved, first, first]);
    },
  );

  test('rejected memory and widget writes are retried independently', () async {
    const selection = ['/first', saved, '/second'];
    await expectLater(
      save(selection, feed: true, add: (url) async => url == first),
      throwsA(isA<PhotoBatchFailure>()),
    );
    expect(published, isEmpty);
    await expectLater(
      save(selection, feed: true, publish: (_) async => false),
      throwsA(isA<PhotoBatchFailure>()),
    );
    await save(selection, feed: true);
    expect(uploads, ['/first', '/second']);
    expect(memories, [first, second, second]);
    expect(published, [
      [first, saved, second],
      [first, saved, second],
    ]);
  });

  test(
    'valid remote references do not require a second upload or memory',
    () async {
      final refs = [
        saved,
        'gs://bucket/asset',
        'sb://bucket/file',
        'https://example.invalid/p',
        'http://example.invalid/a',
      ];
      await save(refs, feed: true);
      expect(published.single, refs);
      expect(uploads, isEmpty);
      expect(memories, isEmpty);
    },
  );

  test(
    'malformed items reject the whole selection before any upload',
    () async {
      for (final path in [
        '',
        '  ',
        '//invalid',
        'localfile://test',
        'pb://media/id',
        'pb://other/x/y',
        'https:',
        'file:///path',
      ]) {
        await expectLater(
          save(['/first', path]),
          throwsA(isA<PhotoBatchFailure>()),
          reason: path,
        );
      }
      await expectLater(
        save(List.filled(11, saved)),
        throwsA(isA<PhotoBatchFailure>()),
      );
      expect(uploads, isEmpty);
      expect(published, isEmpty);
    },
  );

  test(
    'holes in a grid preserve their indices; clearing requires explicit intent',
    () async {
      await save(['', saved, '', '/first'], slots: true);
      expect(published.single, ['', saved, '', first]);
      await expectLater(
        save(['', ''], slots: true),
        throwsA(isA<PhotoBatchFailure>()),
      );
      await expectLater(save([]), throwsA(isA<PhotoBatchFailure>()));
      await save([], clear: true);
      expect(published.last, isEmpty);
    },
  );

  test('changing audience cancels all remaining side effects', () async {
    final pending = Completer<String>();
    final initial = ['/first', '/second'];
    final sending = save(initial, upload: (_) => pending.future, feed: true);
    initial.clear();
    await expectLater(save([saved]), throwsA(isA<PhotoBatchFailure>()));
    current = false;
    pending.complete(first);
    await expectLater(sending, throwsA(isA<PhotoBatchFailure>()));
    expect(uploads, ['/first']);
    expect(published, isEmpty);
    expect(memories, isEmpty);
  });

  test(
    'switching during a feed write cannot publish to another widget',
    () async {
      await expectLater(
        save(
          ['/first', '/second'],
          feed: true,
          add: (url) async {
            current = false;
            return true;
          },
        ),
        throwsA(isA<PhotoBatchFailure>()),
      );
      expect(memories, [first]);
      expect(published, isEmpty);
    },
  );
}
