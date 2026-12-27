import 'dart:io';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:love_app/fork/config/endpoints.dart';
import 'package:love_app/fork/identity.dart';
import 'package:love_app/services/pb_data_service.dart';
import 'package:love_app/utils/invitation.dart';
import 'package:love_app/utils/invite_code.dart';
import 'package:love_app/widgets/invite_code_formatter.dart';

void main() {
  const local = EndpointsConfig(
    pbUrl: 'https://test.invalid',
    legacyHosts: 'old.invalid',
  );
  const fragment = 's=MiXeD-value&f=sample_fingerprint';
  test(
    'accept current and legacy invite paths and only the two E2E fields',
    () {
      for (final host in ['test.invalid', 'old.invalid']) {
        final result = Invitation.fromUri(
          Uri.parse(
            'https://$host/invite/ab23xy?utm=ad#$fragment&other=ignored',
          ),
          config: local,
        );
        expect(result?.code, 'AB23XY');
        expect(result?.fragment, fragment);
      }
      expect(
        Invitation.fromUri(
          Uri.parse('https://different.invalid/invite/AB23XY'),
          config: local,
        ),
        isNull,
      );
      expect(
        Invitation.fromUri(
          Uri.parse('https://test.invalid/profile/AB23XY'),
          config: local,
        ),
        isNull,
      );
      expect(Invitation.parse('tethered://profile/AB23XY'), isNull);
      expect(Invitation.parse('tethered://invite/AB23XY/ignored'), isNull);
      expect(Invitation.parse('tethered://invite/%FF'), isNull);
      expect(Invitation.parse('tethered://invite/AB23XY/')?.code, 'AB23XY');
    },
  );
  test('a direct QR link carries its case-sensitive local fragment', () {
    final qr = ForkIdentity.inviteDeepLink('AB23XY', fragment: fragment);
    final invite = Invitation.parse(qr);
    expect(invite?.code, 'AB23XY');
    expect(invite?.fragment, fragment);
    expect(ForkIdentity.inviteDeepLink('', fragment: fragment), isEmpty);
    expect(
      Invitation.parse('tethered://invite/AB23XY#token=ignored')?.fragment,
      isEmpty,
    );
    expect(
      Invitation.parse('tethered://invite/AB23XY#s=bad%FF&f=f')?.fragment,
      isEmpty,
    );
  });
  test('the fragment cannot replace the original code with a nested link', () {
    const raw = 'tethered://invite/AH2233#s=test/invite/FH9999&f=sample';
    expect(normalizeInviteCode(raw), 'AH2233');
    expect(Invitation.parse(raw)?.code, 'AH2233');
  });
  test('both supported lengths work, without guessing incomplete codes', () {
    expect(Invitation.parse(' “АВ-23ХУ” ')?.code, 'AB23XY');
    expect(Invitation.parse('wait-2345')?.code, 'WAIT2345');
    expect(Invitation.parse('tethered://invite/wait2345')?.code, 'WAIT2345');
    for (final text in ['', 'ABC', 'ABCD123', 'ABC123456']) {
      expect(Invitation.parse(text), isNull);
    }
  });
  test(
    'paste keeps only the code on screen, typing invalidates the old fragment',
    () {
      final formatter = InviteCodeFormatter();
      final pasted = formatter.formatEditUpdate(
        TextEditingValue.empty,
        const TextEditingValue(text: 'tethered://invite/AB23XY#$fragment'),
      );
      expect(pasted.text, 'AB23XY');
      expect(pasted.selection.extentOffset, 6);
      expect(formatter.fragmentFor('AB23XY'), fragment);
      expect(formatter.fragmentFor('ZZ2233'), isEmpty);
      final typed = formatter.formatEditUpdate(
        pasted,
        const TextEditingValue(
          text: 'AB23Х',
          selection: TextSelection.collapsed(offset: 4),
        ),
      );
      expect(typed.text, 'AB23X');
      expect(typed.selection.extentOffset, 4);
      expect(formatter.fragmentFor('AB23XY'), isEmpty);
    },
  );
  test('malformed or unrelated URLs never appear in the text field', () {
    final formatter = InviteCodeFormatter();
    for (final text in [
      'https://unrelated.invalid/?name=test#hidden',
      'tethered://invite/invalid',
      '#wrong',
    ]) {
      expect(
        formatter
            .formatEditUpdate(
              TextEditingValue.empty,
              TextEditingValue(text: text),
            )
            .text,
        isEmpty,
      );
    }
  });
  test(
    'the network boundary refuses full URLs even if a caller skipped parsing',
    () async {
      final api = PbDataService();
      const raw = 'tethered://invite/AB23XY#$fragment';
      final response = await api.acceptInviteCode(raw, myUid: 'synthetic');
      expect(response['success'], false);
      expect(response.toString(), isNot(contains('MiXeD')));
      expect(await api.waitingClaim(raw), isNull);
      expect(api.lastWaitingError, isNot(contains('MiXeD')));
    },
  );
  test(
    'invitation diagnostics exclude codes, incoming URLs and e-mail addresses',
    () {
      for (final path in [
        'services/deep_link_service',
        'models/connections_manager',
        'models/connection',
        'services/pb_data_service',
      ]) {
        final text = File('lib/$path.dart').readAsStringSync();
        final diagnostics = RegExp(
          r'debugPrint\(.*?\);',
          dotAll: true,
        ).allMatches(text);
        for (final m in diagnostics) {
          expect(
            m[0],
            isNot(
              matches(
                RegExp(
                  r'\$\{?(code|email|checked|uri|inviteCode|fragment|lastWaitingError)\b',
                ),
              ),
            ),
            reason: path,
          );
        }
      }
    },
  );
}
