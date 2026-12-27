import '../fork/config/endpoints.dart';
import '../fork/identity.dart';
import 'invite_code.dart';

/// Обычный инвайт содержит шесть символов. Свободное место пары в
/// ожидании — восемь (server/internal/usecase/pairs/waiting.go, freeCode).
bool isInviteCode(String value) =>
    (value.length == 6 || value.length == 8) &&
    RegExp(r'^[A-Z0-9]+$').hasMatch(value);

/// На сервер и в поле ввода идёт только короткий код. Фрагмент ссылки
/// существует в памяти отдельно и передаётся локальной службе E2E.
class Invitation {
  const Invitation._(this.code, this.fragment);
  final String code;
  final String fragment;

  static Invitation? fromUri(
    Uri uri, {
    EndpointsConfig config = Endpoints.current,
  }) {
    final List<String> parts;
    try {
      final path = uri.pathSegments;
      parts = path.isNotEmpty && path.last.isEmpty
          ? path.take(path.length - 1).toList()
          : path;
    } on FormatException {
      return null;
    }
    final direct =
        uri.scheme == ForkIdentity.inviteScheme &&
        uri.host == 'invite' &&
        parts.length == 1;
    final web =
        uri.scheme == 'https' &&
        config.ownHosts.contains(uri.host) &&
        parts.length == 2 &&
        parts.first == 'invite';
    if (!direct && !web) return null;
    final code = normalizeInviteCode(parts.last);
    if (!isInviteCode(code)) return null;
    return Invitation._(code, _localFragment(uri.fragment));
  }

  static Invitation? parse(String raw) {
    final text = raw.trim();
    if (text.contains('://')) {
      final uri = Uri.tryParse(text);
      return uri == null ? null : fromUri(uri);
    }
    final code = normalizeInviteCode(text);
    if (!isInviteCode(code)) return null;
    final hash = text.indexOf('#');
    return Invitation._(
      code,
      hash < 0 ? '' : _localFragment(text.substring(hash + 1)),
    );
  }

  static String _localFragment(String raw) {
    if (raw.isEmpty) return '';
    try {
      final values = Uri.splitQueryString(raw);
      final secret = values['s'];
      final fingerprint = values['f'];
      if (secret == null ||
          secret.isEmpty ||
          fingerprint == null ||
          fingerprint.isEmpty) {
        return '';
      }
      return Uri(queryParameters: {'s': secret, 'f': fingerprint}).query;
    } on FormatException {
      return '';
    } on ArgumentError {
      return '';
    }
  }
}
