import 'package:flutter/services.dart';

import '../utils/invitation.dart';
import '../utils/invite_code.dart';

/// Ссылка может быть существенно длиннее самого кода. Разбираем её до
/// ограничения длины TextField. Фрагмент никогда не оказывается в контроллере.
class InviteCodeFormatter extends TextInputFormatter {
  Invitation? _pasted;

  String fragmentFor(String code) =>
      _pasted?.code == code ? _pasted!.fragment : '';

  void clear() => _pasted = null;

  @override
  TextEditingValue formatEditUpdate(
    TextEditingValue oldValue,
    TextEditingValue newValue,
  ) {
    if (oldValue.text == newValue.text) return newValue;
    final raw = newValue.text;
    final hasLink =
        raw.contains('://') || raw.contains('#') || raw.contains('?');
    if (!hasLink && !newValue.composing.isCollapsed) return newValue;
    final parsed = hasLink ? Invitation.parse(raw) : null;
    if (hasLink && parsed == null) return oldValue;
    final text = parsed?.code ?? normalizeInviteCode(raw);
    if (text.length > 8) return oldValue;
    _pasted = parsed;
    int position(int offset) {
      if (hasLink || offset < 0 || offset >= raw.length) return text.length;
      return normalizeInviteCode(
        raw.substring(0, offset),
      ).length.clamp(0, text.length);
    }

    return TextEditingValue(
      text: text,
      selection: TextSelection(
        baseOffset: position(newValue.selection.baseOffset),
        extentOffset: position(newValue.selection.extentOffset),
      ),
    );
  }
}
