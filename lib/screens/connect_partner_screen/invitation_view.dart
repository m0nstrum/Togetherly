import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../../dict_strings.dart' show ruEn;
import '../../models/pair_data.dart';
import '../../services/locale_service.dart';
import '../../theme/fonts.dart';
import '../../widgets/app_sheet.dart';

/// Mounted only while this particular invitation lacks server confirmation.
/// Disposing the view or putting the app in the background cancels retries.
class PendingInvitation extends StatefulWidget {
  const PendingInvitation({
    super.key,
    required this.pair,
    required this.onChanged,
  });
  final PairData pair;
  final VoidCallback onChanged;

  @override
  State<PendingInvitation> createState() => _PendingInvitationState();
}

class _PendingInvitationState extends State<PendingInvitation>
    with WidgetsBindingObserver {
  late final _connection = widget.pair.manager.activeConnection;
  bool _busy = false;
  bool _foreground = true;
  int _attempt = 0;
  Timer? _timer;

  bool get _pending =>
      mounted &&
      widget.pair.manager.activeConnection == _connection &&
      !widget.pair.isPaired &&
      widget.pair.inviteCodeState == InviteCodeState.pending;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final state = WidgetsBinding.instance.lifecycleState;
    _foreground = state == null || state == AppLifecycleState.resumed;
    WidgetsBinding.instance.addPostFrameCallback((_) => _check());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    if (_foreground) {
      _check();
    } else {
      _timer?.cancel();
    }
  }

  Future<void> _check() async {
    if (!_pending || !_foreground || _busy) return;
    _timer?.cancel();
    setState(() => _busy = true);
    try {
      final pair = widget.pair;
      await (pair.inviteCode.isEmpty
              ? pair.regenerateCode()
              : pair.ensureInviteCodeIsReal())
          .timeout(const Duration(seconds: 20));
    } catch (_) {
      // Keep stale codes hidden. The same backoff covers timeouts and offline.
    }
    if (!mounted) return;
    widget.onChanged();
    if (!_pending) return;
    setState(() => _busy = false);
    final seconds = math.min(30, 5 << math.min(_attempt++, 3));
    if (_foreground) _timer = Timer(Duration(seconds: seconds), _check);
  }

  @override
  void dispose() {
    _timer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = LocaleService.current;
    return Column(
      children: [
        const SizedBox.square(
          dimension: 28,
          child: CircularProgressIndicator(strokeWidth: 3),
        ),
        const SizedBox(height: 8),
        Text(s.inviteCodeLoading, textAlign: TextAlign.center),
        if (_attempt > 0)
          TextButton(onPressed: _busy ? null : _check, child: Text(s.retry)),
      ],
    );
  }
}

/// The link and code come from the same snapshot. A different pair or a new
/// code invalidates this sheet, even while the old QR is on screen.
class InvitationQr extends StatelessWidget {
  const InvitationQr({
    super.key,
    required this.pair,
    required this.code,
    required this.data,
    required this.isCurrent,
    required this.onShare,
  });
  final PairData pair;
  final String code, data;
  final bool Function() isCurrent;
  final VoidCallback onShare;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final s = LocaleService.current;
    return ListenableBuilder(
      listenable: pair,
      builder: (context, _) {
        final valid = isCurrent();
        return SheetScaffold(
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: Text(
                        valid
                            ? s.scanToConnect
                            : ruEn(
                                'Приглашение изменилось',
                                'Invitation changed',
                              ),
                        style: AppFonts.onest(
                          size: 20,
                          weight: 750,
                          color: cs.onSurface,
                        ),
                      ),
                    ),
                    const CloseButton(),
                  ],
                ),
                if (valid) ...[
                  const SizedBox(height: 12),
                  Center(
                    child: Container(
                      color: Colors.white,
                      // Keep a four-module quiet zone even for short links.
                      padding: const EdgeInsets.all(40),
                      child: QrImageView(
                        data: data,
                        version: QrVersions.auto,
                        size: 232,
                        backgroundColor: Colors.white,
                        errorCorrectionLevel: QrErrorCorrectLevel.M,
                        padding: EdgeInsets.zero,
                        semanticsLabel: s.scanToConnect,
                      ),
                    ),
                  ),
                  const SizedBox(height: 18),
                  InviteCodeText(code: code),
                  const SizedBox(height: 16),
                  FilledButton.icon(
                    onPressed: onShare,
                    style: FilledButton.styleFrom(
                      minimumSize: const Size(48, 52),
                    ),
                    icon: const Icon(Icons.share_rounded),
                    label: Text(s.share),
                  ),
                ],
                const SizedBox(height: 8),
                TextButton(
                  onPressed: () => Navigator.pop(context),
                  style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
                  child: Text(s.done),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// The code is a single fixed-length string. Shrink only to avoid clipping
/// characters or moving them to a different line when scaling text.
class InviteCodeText extends StatelessWidget {
  const InviteCodeText({super.key, required this.code});
  final String code;

  @override
  Widget build(BuildContext context) => FittedBox(
    fit: BoxFit.scaleDown,
    child: Text(
      code,
      semanticsLabel: code.split('').join(' '),
      style: AppFonts.unbounded(
        size: 34,
        weight: 750,
        letterSpacing: 3,
        color: Theme.of(context).colorScheme.onSurface,
      ),
    ),
  );
}
