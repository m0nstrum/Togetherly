/// Крашрепорты форка: свой Bugsink, только с согласия, без PII
/// (docs/history/PLAN.md, решение 6).
///
/// - Без `SENTRY_DSN` в сборке отправки нет вовсе.
/// - Без согласия SDK стартует с пустым DSN: выключены и Dart-, и нативные
///   краши. Согласие спрашивается один раз после первого кадра и меняется
///   переключателем в настройках.
/// - Отзыв согласия действует сразу: [beforeSend] выбрасывает всё, а SDK
///   закрывается. Включение — со следующего запуска.
/// - `user`, запрос, breadcrumbs с текстом и данными, свои контексты не
///   уходят; в сообщениях вырезаются токены и похожие на координаты числа.
library;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:sentry_flutter/sentry_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../services/locale_service.dart';
import '../widgets/settings_scaffold.dart';
import 'config/endpoints.dart';

abstract final class ForkCrashReports {
  static const String prefsKey = 'fork_crash_reports_consent';

  /// Согласие в этом запуске. null — человека ещё не спрашивали.
  static final ValueNotifier<bool?> consent = ValueNotifier<bool?>(null);

  /// Есть ли куда слать: DSN задан в сборке.
  static bool get configured => Endpoints.current.sentryDsn.isNotEmpty;

  /// Было ли согласие на момент старта SDK (DSN ставится только тогда).
  static bool _enabledAtStart = false;

  /// Читает сохранённое согласие. Звать до `SentryFlutter.init`.
  static Future<void> load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      consent.value = prefs.getBool(prefsKey);
    } catch (_) {
      consent.value = null;
    }
  }

  static Future<void> setConsent(bool value) async {
    consent.value = value;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(prefsKey, value);
    } catch (_) {} // тихо: согласие в памяти уже сменено
    if (!value && _enabledAtStart) {
      _enabledAtStart = false;
      await Sentry.close();
    }
  }

  /// Настройки SDK вместо апстримовских: DSN только при согласии, без PII.
  /// [upstreamFilter] — фильтр шума апстрима (`isCrashNoise`), остаётся.
  static void configure(
    SentryFlutterOptions options, {
    required bool Function(Object throwable) upstreamFilter,
  }) {
    _enabledAtStart = !kDebugMode && configured && consent.value == true;
    options.dsn = _enabledAtStart ? Endpoints.current.sentryDsn : '';
    options.sendDefaultPii = false;
    options.enableAutoSessionTracking = false;
    options.attachScreenshot = false;
    options.beforeSend = (event, hint) {
      final t = event.throwable;
      if (t != null && upstreamFilter(t)) return null;
      return beforeSend(event);
    };
    options.beforeBreadcrumb = (crumb, hint) => scrubBreadcrumb(crumb);
  }

  /// Последний рубеж перед отправкой. Видна тестам.
  @visibleForTesting
  static SentryEvent? beforeSend(SentryEvent event) {
    if (consent.value != true) return null;
    return scrubEvent(event);
  }

  /// Событие по списку разрешённых полей. Даже стандартный контекст
  /// устройства может включать имя, а приложения — пути открытых экранов.
  @visibleForTesting
  static SentryEvent scrubEvent(SentryEvent e) {
    final device = e.contexts['device'];
    final app = e.contexts['app'];
    final os = e.contexts['os'];
    final runtimes = e.contexts['runtimes'];
    final context = Contexts(
      device: device is SentryDevice
          ? SentryDevice(
              family: device.family,
              model: device.model,
              arch: device.arch,
              orientation: device.orientation,
              lowMemory: device.lowMemory,
              screenWidthPixels: device.screenWidthPixels,
              screenHeightPixels: device.screenHeightPixels,
              screenDensity: device.screenDensity,
              simulator: device.simulator,
            )
          : null,
      app: app is SentryApp
          ? SentryApp(
              version: app.version,
              build: app.build,
              inForeground: app.inForeground,
              textScale: app.textScale,
            )
          : null,
      operatingSystem: os is SentryOperatingSystem
          ? SentryOperatingSystem(
              name: os.name,
              version: os.version,
              build: os.build,
            )
          : null,
      runtimes: runtimes is List
          ? [
              for (final runtime in runtimes.whereType<SentryRuntime>())
                SentryRuntime(
                  name: runtime.name,
                  version: runtime.version,
                  compiler: runtime.compiler,
                ),
            ]
          : null,
    );
    final msg = e.message;
    final debug = e.debugMeta;
    return SentryEvent(
      eventId: e.eventId,
      timestamp: e.timestamp,
      sdk: e.sdk,
      release: e.release,
      level: e.level,
      platform: e.platform,
      dist: e.dist,
      environment: e.environment,
      contexts: context,
      breadcrumbs: e.breadcrumbs
          ?.map(scrubBreadcrumb)
          .whereType<Breadcrumb>()
          .toList(),
      message: msg == null ? null : SentryMessage(scrubText(msg.formatted)),
      exceptions: e.exceptions?.map(_exception).toList(),
      threads: e.threads
          ?.map(
            (t) => SentryThread(
              id: t.id,
              current: t.current,
              crashed: t.crashed,
              stacktrace: _trace(t.stacktrace),
            ),
          )
          .toList(),
      debugMeta: debug == null
          ? null
          : DebugMeta(
              images: [
                for (final image in debug.images)
                  DebugImage(
                    type: image.type,
                    uuid: image.uuid,
                    debugId: image.debugId,
                    codeId: image.codeId,
                    arch: image.arch,
                    imageAddr: image.imageAddr,
                    imageVmAddr: image.imageVmAddr,
                    imageSize: image.imageSize,
                  ),
              ],
            ),
    );
  }

  static SentryException _exception(SentryException ex) {
    final mechanism = ex.mechanism;
    final type = ex.type;
    // Даже исключение без адреса может содержать целиком текст ответа,
    // строку редактора или аргумент из записи. Для группировки нужны тип и стек.
    return SentryException(
      type: type == null ? null : scrubText(type),
      value: null,
      threadId: ex.threadId,
      stackTrace: _trace(ex.stackTrace),
      mechanism: mechanism == null
          ? null
          : Mechanism(
              type: scrubText(mechanism.type),
              handled: mechanism.handled,
              synthetic: mechanism.synthetic,
            ),
    );
  }

  /// Адрес и строка помогают найти место ошибки. Локальные переменные,
  /// содержимое строки и путь на устройстве для этого не нужны.
  static SentryStackTrace? _trace(SentryStackTrace? trace) {
    if (trace == null) return null;
    return SentryStackTrace(
      frames: [
        for (final frame in trace.frames)
          SentryStackFrame(
            fileName: _fileName(frame.fileName),
            function: frame.function == null
                ? null
                : scrubText(frame.function!),
            module: frame.module == null ? null : scrubText(frame.module!),
            lineNo: frame.lineNo,
            colNo: frame.colNo,
            inApp: frame.inApp,
            native: frame.native,
            platform: frame.platform,
            imageAddr: frame.imageAddr,
            symbolAddr: frame.symbolAddr,
            instructionAddr: frame.instructionAddr,
            stackStart: frame.stackStart,
          ),
      ],
    );
  }

  static String? _fileName(String? value) {
    if (value == null || value.contains('?') || value.contains('#')) {
      return null;
    }
    final name = value.split(RegExp(r'[/\\]')).last;
    return RegExp(r'^[\w.-]+\.(dart|kt|swift|java|cpp|cc|m|h)$').hasMatch(name)
        ? name
        : null;
  }

  /// Оставляет от breadcrumb только тип, категорию и время: в сообщениях и
  /// данных бывают тексты, адреса с токенами и координаты.
  @visibleForTesting
  static Breadcrumb? scrubBreadcrumb(Breadcrumb? b) {
    if (b == null) return null;
    return Breadcrumb(
      type: b.type == null ? null : scrubText(b.type!),
      category: b.category == null ? null : scrubText(b.category!),
      level: b.level,
      timestamp: b.timestamp,
    );
  }

  static final _privateField = RegExp(
    r'''(?:^|[\s{,?&;#\["'])(?:password(?:confirm)?|oldpassword|newpassword|device[_-]?key|secret|pin|identity|auth(?:orization)?|invite[_-]?code|(?:access[_-]?|refresh[_-]?)?token|cookie|set-cookie|key|code)["']?\s*[:=]''',
    caseSensitive: false,
  );
  static final _privateLink = RegExp(
    r'(?:/(?:api/)?(?:invite|invite[-_]codes|auth/device)(?:[/?#\s]|$)|(?:pb|localfile|file)://|/(?:private/var|storage/emulated|data/user|data/data|Users)/|\bClientException\b)',
    caseSensitive: false,
  );
  static final _encoded = RegExp(r'%([0-9a-fA-F]{2})');
  static final _hasToken = RegExp(
    r'(?:\btoken|access[_-]?token|refresh[_-]?token)=',
    caseSensitive: false,
  );
  static final _bearer = RegExp(
    r'(Bearer\s+)[A-Za-z0-9._~+\-/]+=*',
    caseSensitive: false,
  );
  static final RegExp _jwt = RegExp(
    r'eyJ[A-Za-z0-9_\-]+\.[A-Za-z0-9_\-]+\.[A-Za-z0-9_\-]+',
  );
  static final RegExp _email = RegExp(r'[\w.+\-]+@[\w\-]+\.[\w.\-]+');
  // Число с 4+ знаками после точки — координата или около того.
  static final RegExp _coord = RegExp(r'-?\d{1,3}\.\d{4,}');

  @visibleForTesting
  static String scrubText(String s) {
    if (s.length > 8192) return '[long message]';
    // Не пытаемся угадать границу пароля или расшифрованного ответа
    // по пробелу. Для ссылки, заголовка или карты скрываем её целиком.
    var inspect = s;
    for (var n = 0; n < 2 && inspect.contains('%'); n++) {
      inspect = inspect.replaceAllMapped(
        _encoded,
        (m) => String.fromCharCode(int.parse(m[1]!, radix: 16)),
      );
    }
    if (_privateField.hasMatch(inspect) || _privateLink.hasMatch(inspect)) {
      return _hasToken.hasMatch(inspect) ? 'token=[redacted]' : '[redacted]';
    }
    if (inspect != s &&
        (_bearer.hasMatch(inspect) ||
            _jwt.hasMatch(inspect) ||
            _email.hasMatch(inspect) ||
            _coord.hasMatch(inspect))) {
      return '[redacted]';
    }
    return s
        .replaceAllMapped(_bearer, (m) => '${m[1]}[redacted]')
        .replaceAll(_jwt, '[jwt]')
        .replaceAll(_email, '[email]')
        .replaceAll(_coord, '[num]');
  }

  /// Спрашивает согласие один раз. Звать после первого кадра.
  static Future<void> askOnceIfNeeded(
    GlobalKey<NavigatorState> navigatorKey,
  ) async {
    if (!configured || consent.value != null) return;
    final context = navigatorKey.currentContext;
    if (context == null || !context.mounted) return;
    final t = _Strings.of();
    final agreed = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        title: Text(t.askTitle),
        content: Text(t.askBody),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text(t.no),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(t.yes),
          ),
        ],
      ),
    );
    await setConsent(agreed ?? false);
  }
}

/// Строка в настройках: переключатель отчётов о сбоях. Без DSN в сборке её нет.
class ForkCrashReportsRow extends StatelessWidget {
  const ForkCrashReportsRow({super.key});

  @override
  Widget build(BuildContext context) {
    if (!ForkCrashReports.configured) return const SizedBox.shrink();
    final t = _Strings.of();
    return ValueListenableBuilder<bool?>(
      valueListenable: ForkCrashReports.consent,
      builder: (context, value, _) => SettingsRow(
        icon: Icons.bug_report_rounded,
        title: t.rowTitle,
        subtitle: t.rowHint,
        trailing: Switch(
          value: value == true,
          onChanged: (v) => ForkCrashReports.setConsent(v),
        ),
        onTap: () => ForkCrashReports.setConsent(value != true),
      ),
    );
  }
}

/// Свои строки форка: в словарь апстрима не лезем (конфликты при мёржах).
class _Strings {
  const _Strings._ru()
    : askTitle = 'Отправлять отчёты о сбоях?',
      askBody =
          'Если приложение упадёт, оно отправит технический отчёт на '
          'сервер вашего инстанса: модель телефона, версию системы и место '
          'ошибки в коде. Без текстов, имён, адресов и координат. Изменить '
          'можно в настройках.',
      yes = 'Отправлять',
      no = 'Не надо',
      rowTitle = 'Отчёты о сбоях',
      rowHint = 'Без личных данных. Включение — после перезапуска';

  const _Strings._en()
    : askTitle = 'Send crash reports?',
      askBody =
          'If the app crashes, it will send a technical report to your '
          'instance\'s server: phone model, OS version and where the error '
          'happened. No texts, names, addresses or locations. You can change '
          'this in settings.',
      yes = 'Send',
      no = 'No thanks',
      rowTitle = 'Crash reports',
      rowHint = 'No personal data. Turning on applies after restart';

  final String askTitle;
  final String askBody;
  final String yes;
  final String no;
  final String rowTitle;
  final String rowHint;

  static _Strings of() {
    final code = LocaleService.instance.language.code.toLowerCase();
    return code == 'ru' || code == 'uk' || code == 'be'
        ? const _Strings._ru()
        : const _Strings._en();
  }
}
