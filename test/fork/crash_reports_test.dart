import 'package:flutter_test/flutter_test.dart';
import 'package:love_app/fork/crash_reports.dart';
import 'package:sentry_flutter/sentry_flutter.dart';

void main() {
  tearDown(() => ForkCrashReports.consent.value = null);

  group('ForkCrashReports', () {
    test('без согласия событие не уходит', () {
      ForkCrashReports.consent.value = null;
      expect(ForkCrashReports.beforeSend(SentryEvent()), isNull);
      ForkCrashReports.consent.value = false;
      expect(ForkCrashReports.beforeSend(SentryEvent()), isNull);
    });

    test('с согласием уходит, но без человека и его данных', () {
      ForkCrashReports.consent.value = true;
      final e = SentryEvent(
        user: SentryUser(id: 'u123', email: 'a@b.c'),
        message: SentryMessage(
          'open https://x.org/api/files/m/1/a.jpg?token=SECRET at 55.751244, 37.618423',
        ),
        exceptions: [
          SentryException(
            type: 'ClientException',
            value: 'Bearer abc.def.ghi failed for me@mail.ru',
          ),
        ],
        breadcrumbs: [
          Breadcrumb(
            message: 'Привет, любимая',
            category: 'ui',
            data: {'lat': 55.75},
          ),
        ],
        contexts: Contexts(device: SentryDevice(model: 'Pixel'))
          ..['picker'] = {'error': 'x'},
      );
      final out = ForkCrashReports.beforeSend(e)!;
      expect(out.user, isNull);
      expect(out.message!.formatted, isNot(contains('SECRET')));
      expect(out.message!.formatted, isNot(contains('55.751244')));
      expect(out.message!.formatted, contains('token=[redacted]'));
      expect(out.exceptions!.single.value, isNot(contains('abc.def.ghi')));
      expect(out.exceptions!.single.value, isNot(contains('me@mail.ru')));
      final crumb = out.breadcrumbs!.single;
      expect(crumb.message, isNull);
      expect(crumb.data, anyOf(isNull, isEmpty));
      expect(crumb.category, 'ui');
      expect(out.contexts.device?.model, 'Pixel');
      expect(out.contexts['picker'], isNull);
    });

    test(
      'текст аргумента и дополнительные JSON-поля остаются на устройстве',
      () {
        final original =
            SentryEvent.fromJson({
                'custom': 'SAMPLE',
                'event_id': 'aabbccddeeff00112233445566778899',
                'exception': {'values': []},
              })
              ..exceptions = [
                SentryException.fromJson({
                  'type': 'FormatException',
                  'value': 'SAMPLE',
                  'raw_body': 'SAMPLE',
                }),
              ];
        final out = ForkCrashReports.scrubEvent(original);
        expect(out.toJson().toString(), isNot(contains('SAMPLE')));
        expect(out.exceptions!.single.type, 'FormatException');
      },
    );

    test('JWT вырезается', () {
      expect(
        ForkCrashReports.scrubText(
          't=eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxIn0.sig_part-1',
        ),
        isNot(contains('eyJ')),
      );
    });

    test('в отчёт не попадают составные значения и фрагменты приглашений', () {
      for (final sample in [
        '{"deviceKey": "SAMPLE value"}',
        "{'passwordConfirm': 'one, TWO SAMPLE'}",
        'Authorization: Basic SAMPLE',
        'https://example.invalid/invite/ABC123#SAMPLE',
        'app://invite/ABC123#SAMPLE',
        'code%253DABC123%2523SAMPLE',
        'https://example.invalid/api/collections/invite_codes/records?filter=SAMPLE',
        'file:///private/var/tmp/SAMPLE.jpg',
        'localfile:///app/offline/pending_media/SAMPLE.png',
        'pb://media/SAMPLE/one.jpg',
        'ClientException: {response: {contact: SAMPLE}}',
        'Bearer%20SAMPLE',
        'email=SAMPLE%40example.invalid',
        'token=SAMPLE&other=SAMPLE',
      ]) {
        final value = ForkCrashReports.scrubText(sample);
        expect(value, isNot(contains('SAMPLE')));
        expect(value, isNot(contains('ABC123')));
      }
      expect(ForkCrashReports.scrubText('HTTP 503'), 'HTTP 503');
    });

    test(
      'стек сохраняет номер строки, скрывает значения переменных и файлы',
      () {
        final trace = SentryStackTrace(
          frames: [
            SentryStackFrame(
              fileName: '/home/SAMPLE/app.dart',
              absPath: '/private/SAMPLE',
              contextLine: 'SAMPLE',
              vars: {'arg': 'SAMPLE'},
              function: 'save',
              lineNo: 37,
            ),
          ],
        );
        final event = SentryEvent(
          contexts: Contexts(
            device: SentryDevice(
              model: 'Pixel',
              name: 'SAMPLE',
              deviceUniqueIdentifier: 'SAMPLE',
            ),
            app: SentryApp(
              deviceAppHash: 'SAMPLE',
              viewNames: ['SAMPLE'],
              version: '1.2.3',
            ),
          )..['flutter_context'] = {'extra': 'SAMPLE'},
          debugMeta: DebugMeta(
            images: [
              DebugImage(
                type: 'macho',
                debugId: 'build-id',
                codeFile: '/home/SAMPLE/App',
              ),
            ],
          ),
          tags: {'route': 'SAMPLE'},
          transaction: '/invite/SAMPLE',
          fingerprint: ['SAMPLE'],
          logger: 'SAMPLE',
          culprit: 'SAMPLE',
          exceptions: [
            SentryException(
              type: 'ClientException',
              value: 'PB response SAMPLE',
              stackTrace: trace,
              mechanism: Mechanism(type: 'onError', data: {'body': 'SAMPLE'}),
            ),
          ],
          threads: [SentryThread(name: 'SAMPLE', stacktrace: trace)],
        );
        final clean = ForkCrashReports.scrubEvent(event);
        expect(clean.toJson().toString(), isNot(contains('SAMPLE')));
        final frame = clean.exceptions!.single.stackTrace!.frames.single;
        expect(frame.fileName, 'app.dart');
        expect(frame.lineNo, 37);
        expect(frame.function, 'save');
        expect(clean.debugMeta!.images.single.debugId, 'build-id');
        expect(clean.contexts.app!.version, '1.2.3');
        expect(clean.eventId, event.eventId);
        expect(event.contexts.device!.name, 'SAMPLE');
      },
    );
  });
}
