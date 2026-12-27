import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:love_app/fork/e2e/http_client.dart';
import 'package:love_app/fork/e2e/record_codec.dart';
import 'package:pocketbase/pocketbase.dart';

void main() {
  const base = 'https://fixture.invalid';
  late PocketBase pb;
  late E2EHttpClient client;
  final wire = <http.Request>[];

  setUp(() {
    wire.clear();
    client = E2EHttpClient(
      MockClient((req) async {
        wire.add(req);
        return http.Response(
          '{"id":"fixture"}',
          200,
          headers: {'Content-Type': 'application/json'},
        );
      }),
      codec: () async => null,
    );
    pb = PocketBase(base, httpClientFactory: () => client);
  });

  for (final collection in ['media', 'watch_videos']) {
    test(
      '$collection attachment cannot leave after sign-out before encoding',
      () async {
        await expectLater(
          pb
              .collection(collection)
              .create(
                body: {'group_id': 'fixture', 'kind': 'widget'},
                files: [
                  http.MultipartFile.fromBytes(
                    'file',
                    utf8.encode('fixture'),
                    filename: 'live.gif',
                  ),
                ],
              ),
          throwsA(isA<ClientException>()),
        );
        expect(wire, isEmpty);
      },
    );

    test('$collection direct multipart edit has the same policy', () async {
      final req = http.MultipartRequest(
        'PATCH',
        Uri.parse('$base/api/collections/$collection/records/item'),
      )..files.add(http.MultipartFile.fromString('file', 'sample'));
      await expectLater(client.send(req), throwsA(isA<E2ENoKeyError>()));
      expect(wire, isEmpty);
    });
  }

  for (final (path, body) in [
    ('collections/chat_messages/records', {'text': 'message'}),
    (
      'collections/memories/records',
      {
        'data': {'title': 'memory'},
      },
    ),
    ('collections/widget_data/records', {'photo_url': 'fixture'}),
    ('collections/users/records', {'display_name': 'sample'}),
    ('group/miss-you', {'text': 'note'}),
    ('group/patch-map', {'value': 'sample'}),
    ('gifts/send', {'note': 'sample'}),
    ('gifts/react', {'reply': 'sample'}),
    ('chest/give', {'note': 'sample'}),
  ]) {
    test('signed-out $path cannot pass a private body through', () async {
      await expectLater(
        client.post(Uri.parse('$base/api/$path'), body: jsonEncode(body)),
        throwsA(isA<E2ENoKeyError>()),
      );
      expect(wire, isEmpty);
    });
  }

  test(
    'ordinary sign-up, password sign-in and public reads still pass',
    () async {
      final rec = await pb
          .collection('users')
          .create(
            body: {
              'email': 'sample@example.invalid',
              'password': 'synthetic',
              'passwordConfirm': 'synthetic',
              'emailVisibility': true,
            },
          );
      expect(rec.id, 'fixture');
      await client.post(
        Uri.parse('$base/api/collections/users/auth-with-password'),
        body: jsonEncode({
          'identity': 'sample@example.invalid',
          'password': 'synthetic',
        }),
      );
      await client.get(
        Uri.parse('$base/api/collections/users/records/fixture'),
      );
      await client.post(Uri.parse('$base/api/support/feedback'), body: '{}');
      expect(wire, hasLength(4));
    },
  );
}
