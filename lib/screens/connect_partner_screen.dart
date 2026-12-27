import 'dart:async';
import 'package:flutter/material.dart';
import '../utils/couple_days.dart';
import '../utils/safe_text.dart';
import '../widgets/avatar_widget.dart';
import '../widgets/common/app_dialog.dart';
import '../widgets/storage_image.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../widgets/invite_code_formatter.dart';
import '../utils/invitation.dart';
import 'connect_partner_screen/invitation_view.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:share_plus/share_plus.dart';
import '../utils/share_origin.dart';
import '../models/pair_data.dart';
import '../models/connection.dart';
import '../models/profile_icon.dart';
import '../models/user_data.dart';
import '../services/deep_link_service.dart';
import '../widgets/qr/qr_viewfinder.dart';
import '../widgets/waiting/waiting_card.dart';
import '../widgets/waiting/waiting_setup_sheet.dart';
import '../services/pb_auth_service.dart';
import '../services/locale_service.dart';
import '../services/nickname_service.dart';
import '../services/timer_service.dart';
import '../theme/app_theme.dart';
import '../theme/profile_theme.dart';
import '../widgets/connect_expressive.dart';
import 'chat_screen.dart';
import 'connect_partner_screen/connected_view.dart';
import 'connect_partner_screen/connection_bar.dart';
import '../theme/fonts.dart';
import '../theme/motion.dart';
import 'login_screen.dart';
import 'home/widgets/relationship_type_dialog.dart';
import '../widgets/app_sheet.dart';
import '../widgets/common/stable_stream_builder.dart';
import '../widgets/unfold/unfold_route.dart';
import '../utils/invite_code.dart';
import '../widgets/common/badge_image.dart';
import '../fork/e2e/fork_e2e.dart';
import '../dict_strings.dart' show ruEn; // fork (UX A12)

class ConnectPartnerScreen extends StatefulWidget {
  final PairData pairData;
  final AppTheme theme;
  final UserData? userData;
  // Загруженный TimerService из home: «дней вместе» берём из его системного
  // таймера — тот же источник, что виджет и колесо (TimerService не синглтон,
  // свой new даёт пустой инстанс → 0/фолбэк).
  final TimerService? timerService;
  final VoidCallback? onMissYou, onTouch, onWishes;
  final ConnectionSignals signals;
  const ConnectPartnerScreen({
    super.key,
    required this.pairData,
    required this.theme,
    this.userData,
    this.timerService,
    this.onMissYou,
    this.onTouch,
    this.onWishes,
    this.signals = const ConnectionSignals(),
  });

  @override
  State<ConnectPartnerScreen> createState() => _ConnectPartnerScreenState();
}

class _ConnectPartnerScreenState extends State<ConnectPartnerScreen>
    with WidgetsBindingObserver {
  Color get primary => widget.theme.primary;
  Color get primaryLight => widget.theme.primaryLight;
  final _codeController = TextEditingController();
  final _formatter = InviteCodeFormatter();
  bool _showCodeInput = false;
  String? _codeError;
  // Re-entrancy guard: без него быстрый повторный тап по варианту в диалоге
  // «создать подключение» плодил по несколько пустых подключений (сетевой
  // await генерации кода держал диалог открытым).
  bool _creatingConnection = false;
  // Пока на сервере меняется код, прежним уже нельзя делиться.
  bool _generating = false;
  // Приём кода уже в работе — второй запрос тем же кодом не отправляем.
  bool _submitting = false;
  // Копировать → галочка на ~1.3с.
  bool _copied = false;
  bool _switching = false;
  bool _disconnecting = false;
  // Выбранная форма аватарки на партнёра (локально; тап меняет, морф анимирует).
  Map<String, int> _shapeIdx = {};
  StreamSubscription? _deepLinkSub;

  /// Опрос статуса заявки на второе место (пока её не подтвердили).
  Timer? _approvalTimer;
  bool _pollingApproval = false;
  final _invitationScroll = ScrollController();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _loadShapes();

    _deepLinkSub = DeepLinkService().inviteCodeStream.listen((code) {
      if (mounted) {
        // Код пришёл живым событием, буфер ему больше не нужен: иначе следующее
        // открытие вкладки приняло бы тот же код второй раз.
        DeepLinkService().consumePendingInviteCode();
        // acceptCode handles creating/joining group automatically
        _formatter.clear();
        _codeController.text = code;
        _showCodeInput = true;
        setState(() {});
        _submitCode();
      }
    });

    // Экран смонтировался on-demand — на холодном старте deep-link уже мог
    // отдать код в broadcast-стрим до нашей подписки. Забираем буфер.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final buffered = DeepLinkService().consumePendingInviteCode();
      if (buffered != null && buffered.isNotEmpty) {
        _formatter.clear();
        _codeController.text = buffered;
        _showCodeInput = true;
        setState(() {});
        _submitCode();
      }
    });

    widget.pairData.addListener(_onPairDataChanged);
  }

  void _onPairDataChanged() {
    if (mounted) setState(() {});
  }

  @override
  void didUpdateWidget(ConnectPartnerScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.pairData != oldWidget.pairData) {
      oldWidget.pairData.removeListener(_onPairDataChanged);
      widget.pairData.addListener(_onPairDataChanged);
      _resetCodeInput();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _invitationScroll.dispose();
    _codeController.dispose();
    _deepLinkSub?.cancel();
    _approvalTimer?.cancel();
    widget.pairData.removeListener(_onPairDataChanged);
    super.dispose();
  }

  PairData get pair => widget.pairData;

  /// Код, который экран вправе показать и раздать.
  ///
  /// Без пары — только подтверждённый сервером в этом запуске: код из памяти
  /// телефона мог умереть на сервере (его сменили с другого устройства,
  /// аккаунт потерял сессию), и партнёр слышал «Код не найден» 27 раз подряд
  /// (TPNQGP, 23.09.2026). У пары код групповой, его перевыпускает сама пара.
  String get _shownCode =>
      pair.isPaired ? pair.inviteCode : pair.shareableInviteCode;

  bool get _sessionLost =>
      !pair.isPaired && pair.inviteCodeState == InviteCodeState.sessionLost;

  /// Сессия умерла: ведём на вход, как делает запуск приложения с мёртвым
  /// токеном. Вход с `isReturningUser` локальные данные не стирает.
  void _signInAgain() {
    final userData = widget.userData;
    if (userData == null) return;
    Navigator.of(context, rootNavigator: true).pushAndRemoveUntil(
      MaterialPageRoute(builder: (_) => LoginScreen(userData: userData)),
      (_) => false,
    );
  }

  @override
  Widget build(BuildContext context) {
    return Theme(
      data: ProfileTheme.themeFor(widget.theme),
      child: _switching
          ? const Center(child: CircularProgressIndicator())
          : AbsorbPointer(
              absorbing: _disconnecting,
              child: Column(
                children: [
                  if (_disconnecting)
                    LinearProgressIndicator(
                      semanticsLabel: LocaleService.current.loading,
                    )
                  else
                    const SizedBox(height: 4),
                  const SizedBox(height: 4),
                  _buildGroupTabs(),
                  Expanded(
                    // Пара с пустым местом: партнёра ещё нет, но пара уже есть. Ей
                    // нужен свой экран — кого ждём, сколько осталось и код второго
                    // места, — а не карточка партнёра с пустотой вместо человека.
                    child: pair.isPaired
                        ? (pair.waitingMode
                              ? _buildWaitingContent()
                              : _buildConnectedContent())
                        : _buildInviteContent(),
                  ),
                ],
              ),
            ),
    );
  }

  /// «Ждём подтверждения» — так это выглядит у того, кто ввёл код второго места.
  /// Пока хозяйка пары не нажала «это он», группа ему не видна вовсе, поэтому
  /// статус спрашиваем отдельным роутом по таймеру.
  Widget _waitingApprovalCard(ColorScheme cs) {
    final s = LocaleService.current;
    _ensureApprovalPolling();
    return Semantics(
      liveRegion: true,
      child: Container(
        margin: const EdgeInsets.only(top: 4),
        padding: const EdgeInsets.fromLTRB(20, 18, 20, 18),
        decoration: BoxDecoration(
          color: cs.tertiaryContainer,
          borderRadius: BorderRadius.circular(24),
        ),
        child: Row(
          children: [
            Icon(
              Icons.schedule_rounded,
              size: 26,
              color: cs.onTertiaryContainer,
            ),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    s.waitingPendingTitle,
                    style: TextStyle(
                      fontFamily: ProfileTheme.displayFont,
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                      color: cs.onTertiaryContainer,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    pair.awaitingOwnerName.isEmpty
                        ? s.waitingPendingHint
                        : '${pair.awaitingOwnerName}: ${s.waitingPendingHint}',
                    style: TextStyle(
                      fontFamily: ProfileTheme.bodyFont,
                      fontSize: 12.5,
                      height: 1.3,
                      color: cs.onTertiaryContainer,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _approvalTimer?.cancel();
    _approvalTimer = null;
    if (state == AppLifecycleState.resumed) _ensureApprovalPolling();
  }

  bool get _watchApproval {
    final state = WidgetsBinding.instance.lifecycleState;
    return mounted &&
        pair.awaitingApproval &&
        (state == null || state == AppLifecycleState.resumed);
  }

  /// Пока ждём партнёра, один запрос за раз и только на переднем плане.
  void _ensureApprovalPolling() {
    if (_approvalTimer != null || _pollingApproval || !_watchApproval) return;
    _approvalTimer = Timer(const Duration(seconds: 5), () async {
      _approvalTimer = null;
      if (!_watchApproval) return;
      final source = pair;
      _pollingApproval = true;
      try {
        final status = await source.checkWaitingClaim();
        if (!mounted || source != pair) return;
        if (status == 'approved') {
          _showSnack(LocaleService.current.waitingApproved);
        } else if (status == 'rejected' || status == 'gone') {
          _showSnack(LocaleService.current.waitingRejected);
        }
      } catch (_) {
        // Сбой связи не означает отказ. Не теряем заявку.
      } finally {
        _pollingApproval = false;
        _ensureApprovalPolling();
      }
    });
  }

  /// Экран пары, где второе место ждёт своего человека.
  Widget _buildWaitingContent() {
    return ListView(
      padding: const EdgeInsets.only(top: 8, bottom: 120),
      children: [
        if (pair.awaitingApproval)
          _waitingApprovalCard(ProfileTheme.themeFor(widget.theme).colorScheme),
        WaitingCard(pair: pair, theme: widget.theme),
      ],
    );
  }

  /// Кнопка «жду человека» на экране приглашения: пара заводится на одного.
  Widget _buildWaitingEntry() {
    final cs = Theme.of(context).colorScheme;
    final s = LocaleService.current;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
      child: InkWell(
        borderRadius: BorderRadius.circular(24),
        onTap: () async {
          final created = await WaitingSetupSheet.show(
            context,
            pair: pair,
            theme: widget.theme,
          );
          if (created == true && mounted) setState(() {});
        },
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 16),
          decoration: BoxDecoration(
            color: cs.surfaceContainerLow,
            borderRadius: BorderRadius.circular(24),
          ),
          child: Row(
            children: [
              Icon(Icons.hourglass_top_rounded, color: cs.primary),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      s.waitingSetupTitle,
                      style: TextStyle(
                        fontFamily: ProfileTheme.displayFont,
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                        color: cs.onSurface,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      s.waitingSetupHint,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontFamily: ProfileTheme.bodyFont,
                        fontSize: 12.5,
                        height: 1.3,
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              Icon(Icons.chevron_right_rounded, color: cs.onSurfaceVariant),
            ],
          ),
        ),
      ),
    );
  }

  // ═══════════════════════════════════════════════════
  // Выбор связи. Пока менеджер переключает активную группу, ни одна
  // кнопка предыдущей пары не должна обратиться к следующей.
  Widget _buildGroupTabs() {
    final mgr = pair.manager;
    final active = mgr.activeConnection;
    final paired = pair.isPaired && !pair.waitingMode;
    return ConnectionBar(
      connections: mgr.connections,
      active: active,
      onSelect: _activate,
      onAdd: _showAddGroupDialog,
      onManage:
          active != null &&
              !active.isSolo &&
              (paired || mgr.connections.length > 1)
          ? _showConnectionActions
          : null,
    );
  }

  Future<void> _activate(Connection connection) async {
    final mgr = pair.manager;
    final index = mgr.connections.indexOf(connection);
    if (_switching || index < 0 || mgr.activeConnection == connection) return;
    setState(() {
      _switching = true;
      _resetCodeInput();
    });
    try {
      if (connection.isSolo) {
        await mgr.switchToSolo();
      } else {
        await mgr.switchToConnection(index);
      }
    } catch (_) {
      if (mounted) _showSnack(LocaleService.current.error);
    } finally {
      if (mounted) setState(() => _switching = false);
    }
  }

  void _resetCodeInput() {
    _formatter.clear();
    _codeController.clear();
    _showCodeInput = false;
    _codeError = null;
  }

  // ═══════════════════════════════════════════════════
  //  CONNECTED — partner linked
  // ═══════════════════════════════════════════════════
  Widget _buildConnectedContent() {
    final cs = ProfileTheme.themeFor(widget.theme).colorScheme;
    final partner = pair.partners.firstOrNull;
    final uid = partner?.uid ?? '';
    final title = partner == null
        ? pair.partnerName
        : pair.displayNameOf(partner);
    final name = title.trim().isEmpty ? LocaleService.current.waiting : title;
    final relTimer =
        widget.timerService?.systemTimer ?? widget.timerService?.defaultTimer;
    final days =
        coupleDaysTogether(
          timerStart: relTimer?.startDate,
          groupStart: pair.startDate,
          anniversary: pair.anniversaryDate,
        ) ??
        pair.daysInLove;
    final groupId = pair.pairId;
    VoidCallback? forThisPair(VoidCallback? open) => open == null
        ? null
        : () {
            if (_isCurrent(groupId, uid)) open();
          };
    return ConnectedView(
      key: ValueKey((groupId, uid)),
      pair: pair,
      name: name,
      uid: uid,
      days: days,
      avatar: _heroAvatar(84, uid, partner?.avatar ?? '', name, cs),
      pendingApproval: pair.awaitingApproval ? _waitingApprovalCard(cs) : null,
      chat: _chatTile(cs, locked: groupId.isEmpty || uid.isEmpty),
      signals: widget.signals,
      onBadge: _showBadgeInfo,
      onRename: uid.isEmpty ? null : () => _renamePartnerByUid(uid),
      onRelationship: _editRelationship,
      onManage: _showConnectionActions,
      onTouch: forThisPair(widget.onTouch),
      onMissYou: forThisPair(widget.onMissYou),
      onWishes: forThisPair(widget.onWishes),
    );
  }

  bool _isCurrent(String groupId, String uid) =>
      mounted &&
      !_switching &&
      pair.isPaired &&
      !pair.waitingMode &&
      pair.pairId == groupId &&
      (pair.partners.firstOrNull?.uid ?? '') == uid;

  void _editRelationship() {
    showRelationshipTypeSheet(
      context,
      pair: pair,
      theme: widget.theme,
      onChanged: () {
        if (mounted) setState(() {});
      },
    );
  }

  int _shapeIndexFor(String uid) =>
      _shapeIdx[uid] ?? defaultShapeIndexForUid(uid);

  Future<void> _loadShapes() async {
    final prefs = await SharedPreferences.getInstance();
    final map = <String, int>{};
    for (final k in prefs.getKeys()) {
      if (k.startsWith('avatar_shape_')) {
        final v = prefs.get(k);
        if (v is int && v >= 0 && v < kAvatarShapes.length) {
          map[k.substring('avatar_shape_'.length)] = v;
        }
      }
    }
    if (mounted && map.isNotEmpty) {
      setState(() => _shapeIdx = {...map, ..._shapeIdx});
    }
  }

  // Тап по аватарке → следующая форма (морф). Выбор сохраняется локально.
  void _cycleShape(String uid) {
    if (uid.isEmpty) return;
    final next = (_shapeIndexFor(uid) + 1) % kAvatarShapes.length;
    setState(() => _shapeIdx = {..._shapeIdx, uid: next});
    SharedPreferences.getInstance().then(
      (p) => p.setInt('avatar_shape_$uid', next),
    );
  }

  Widget _heroAvatar(
    double size,
    String uid,
    String photo,
    String name,
    ColorScheme cs,
  ) {
    final idx = _shapeIndexFor(uid);
    return Semantics(
      button: uid.isNotEmpty,
      label: uid.isEmpty
          ? name
          : ruEn('Изменить форму аватара', 'Change avatar shape'),
      onTap: uid.isEmpty ? null : () => _cycleShape(uid),
      excludeSemantics: true,
      child: PressableScale(
        onTap: uid.isEmpty ? null : () => _cycleShape(uid),
        child: FramedAvatar(
          refreshFrame: false,
          uid: uid,
          size: size,
          child: MorphAvatar(
            size: size,
            shapeKey: '$uid-$idx',
            shape: kAvatarShapes[idx],
            child: photo.isNotEmpty
                ? StorageImage(
                    imageUrl: photo,
                    fit: BoxFit.cover,
                    errorWidget: (c, u, e) => _heroInitial(name, cs),
                  )
                : _heroInitial(name, cs),
          ),
        ),
      ),
    );
  }

  Widget _heroInitial(String name, ColorScheme cs) {
    return Container(
      color: cs.primary,
      alignment: Alignment.center,
      child: Text(
        name.firstGraphemeUpper('?'),
        style: TextStyle(
          fontFamily: 'Unbounded',
          fontWeight: FontWeight.w700,
          fontVariations: const [FontVariation('wght', 700)],
          fontSize: 26,
          color: cs.onPrimary,
        ),
      ),
    );
  }

  //  INVITE — connect partner (unpaired)
  // ═══════════════════════════════════════════════════
  Future<void> _handleRegenerate() async {
    if (_generating || _sessionLost || _shownCode.isEmpty) return;
    final previous = _shownCode;
    final origin = pair.manager.activeConnection;
    setState(() => _generating = true);
    try {
      await pair.regenerateCode().timeout(const Duration(seconds: 20));
    } catch (_) {
      // Не заменяем подтверждённый код пустым или выдуманным.
    } finally {
      if (mounted) setState(() => _generating = false);
    }
    if (!mounted || pair.manager.activeConnection != origin || pair.isPaired) {
      return;
    }
    if (_shownCode.isNotEmpty && _shownCode != previous) {
      _showSnack(LocaleService.current.newCodeGenerated);
    } else if (_shownCode.isNotEmpty) {
      _showSnack(
        ruEn(
          'Не удалось обновить приглашение. Прежний код сохранён.',
          'Could not update the invitation. Your previous code was kept.',
        ),
      );
    }
  }

  Future<void> _handleCopy() async {
    final code = _shownCode;
    if (code.isEmpty) return;
    final source = pair.manager.activeConnection;
    try {
      await Clipboard.setData(ClipboardData(text: code));
    } catch (_) {
      if (mounted && pair.manager.activeConnection == source) {
        _showSnack(
          ruEn('Не удалось скопировать код', 'Could not copy the code'),
        );
      }
      return;
    }
    if (!mounted ||
        pair.manager.activeConnection != source ||
        _shownCode != code) {
      return;
    }
    _showSnack(LocaleService.current.codeCopied);
    setState(() => _copied = true);
    Future.delayed(const Duration(milliseconds: 1300), () {
      if (mounted) setState(() => _copied = false);
    });
  }

  Future<void> _shareInvite(
    String text, {
    required String subject,
    required Rect? sharePositionOrigin,
  }) async {
    try {
      await Share.share(
        text,
        subject: subject,
        sharePositionOrigin: sharePositionOrigin,
      );
    } catch (_) {
      _showSnack(
        ruEn(
          'Не удалось открыть меню отправки',
          'Could not open the share menu',
        ),
      );
    }
  }

  Future<void> _handleShare() async {
    final code = _shownCode;
    if (code.isEmpty || pair.inviteLink.isEmpty) {
      _showSnack(LocaleService.current.inviteCodeNotReady);
      return;
    }
    final origin = shareOriginFromContext(context);
    await _shareInvite(
      LocaleService.current.shareInviteText(code, pair.inviteLink),
      subject: LocaleService.current.loveAppInvitation,
      sharePositionOrigin: origin,
    );
  }

  // ═══════════════════════════════════════════════════
  //  INVITE — M3 Expressive
  // ═══════════════════════════════════════════════════
  Widget _buildInviteContent() {
    return Theme(
      data: ProfileTheme.themeFor(widget.theme),
      child: Builder(
        builder: (context) {
          final cs = Theme.of(context).colorScheme;
          final loading = _generating || _shownCode.isEmpty;
          return SingleChildScrollView(
            controller: _invitationScroll,
            physics: const BouncingScrollPhysics(),
            padding: EdgeInsets.fromLTRB(
              20,
              10,
              20,
              MediaQuery.of(context).padding.bottom + 100,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (pair.awaitingApproval) ...[
                  _waitingApprovalCard(cs),
                  const SizedBox(height: 14),
                ],
                _heroCode(cs, loading),
                const SizedBox(height: 14),
                _actionsRow(),
                const SizedBox(height: 14),
                _enterCodeCard(cs),
                const SizedBox(height: 14),
                _connectTiles(cs),
                const SizedBox(height: 14),
                _chatTile(cs, locked: true),
                const SizedBox(height: 14),
                // Он в армии, на вахте, в экспедиции — приложение ему поставить
                // некуда. Пара заводится на одного, второе место ждёт.
                _buildWaitingEntry(),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _heroCode(ColorScheme cs, bool loading) {
    final s = LocaleService.current;
    return Material(
      color: cs.surfaceContainerHighest,
      borderRadius: BorderRadius.circular(24),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(18, 18, 18, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              s.yourInviteCode,
              textAlign: TextAlign.center,
              style: AppFonts.onest(
                size: 15,
                weight: 600,
                color: cs.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 12),
            if (_sessionLost)
              _sessionLostNotice(cs)
            else if (_generating)
              const Center(child: CircularProgressIndicator())
            else if (loading)
              PendingInvitation(
                key: ObjectKey(pair.manager.activeConnection),
                pair: pair,
                onChanged: () {
                  if (mounted) setState(() {});
                },
              )
            else
              InviteCodeText(code: _shownCode),
            const SizedBox(height: 6),
            Align(
              child: TextButton.icon(
                key: const ValueKey('connection-relationship'),
                onPressed: _editRelationship,
                icon: Icon(
                  relIconForType(
                    pair.relationshipType,
                    customEmoji: pair.relationshipEmoji,
                  ),
                  size: 18,
                ),
                label: Text(
                  pair.relationshipLabel,
                  textAlign: TextAlign.center,
                  style: AppFonts.onest(size: 15, weight: 650),
                ),
                style: TextButton.styleFrom(
                  minimumSize: const Size(48, 48),
                  foregroundColor: cs.primary,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// Вместо кода, когда сессии нет: код из памяти мог умереть на сервере, а
  /// проверить его или выпустить новый без входа нельзя.
  Widget _sessionLostNotice(ColorScheme cs) {
    final s = LocaleService.current;
    return Column(
      children: [
        Text(
          s.inviteSessionLost,
          textAlign: TextAlign.center,
          style: TextStyle(
            fontFamily: 'Onest',
            fontSize: 16,
            fontWeight: FontWeight.w600,
            fontVariations: const [FontVariation('wght', 600)],
            height: 1.35,
            color: cs.onPrimaryContainer,
          ),
        ),
        if (widget.userData != null) ...[
          const SizedBox(height: 14),
          FilledButton(
            onPressed: _signInAgain,
            child: Text(s.inviteSignInAgain),
          ),
        ],
      ],
    );
  }

  Widget _actionsRow() {
    final s = LocaleService.current;
    final hasCode = _shownCode.isNotEmpty && !_generating;
    final share = FilledButton.icon(
      style: FilledButton.styleFrom(
        minimumSize: const Size(48, 54),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 12),
      ),
      onPressed: hasCode ? _handleShare : null,
      label: Text(s.share, textAlign: TextAlign.center),
      icon: const Icon(Icons.ios_share_rounded, size: 20),
    );
    final more = [
      IconButton.filledTonal(
        tooltip: s.copy,
        onPressed: hasCode ? _handleCopy : null,
        icon: Icon(_copied ? Icons.check_rounded : Icons.copy_rounded),
      ),
      const SizedBox(width: 4),
      IconButton.filledTonal(
        tooltip: s.regenerate,
        onPressed: hasCode ? _handleRegenerate : null,
        icon: const Icon(Icons.refresh_rounded),
      ),
    ];
    return LayoutBuilder(
      builder: (context, box) {
        final label = TextPainter(
          text: TextSpan(
            text: s.share,
            style: Theme.of(context).textTheme.labelLarge,
          ),
          textDirection: Directionality.of(context),
          textScaler: MediaQuery.textScalerOf(context),
        )..layout();
        final wrap = label.width + 172 > box.maxWidth;
        label.dispose();
        if (wrap) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              share,
              const SizedBox(height: 6),
              Row(mainAxisAlignment: MainAxisAlignment.center, children: more),
            ],
          );
        }
        return Row(
          children: [
            Expanded(child: share),
            const SizedBox(width: 8),
            ...more,
          ],
        );
      },
    );
  }

  Widget _chatTile(ColorScheme cs, {bool locked = false}) {
    if (locked) {
      return _chatTileBody(cs, locked: true, onTap: _explainChatNeedsPartner);
    }
    final groupId = pair.pairId;
    final uid = pair.partners.firstOrNull?.uid ?? '';
    return UnfoldSource(
      fill: cs.primary,
      radius: 22,
      builder: (_, tile) => StableStreamBuilder<bool>(
        create: () => widget.signals.unread(groupId),
        keys: [groupId, widget.signals],
        builder: (context, snap) => _chatTileBody(
          cs,
          locked: false,
          unread: snap.data == true,
          onTap: () {
            if (_isCurrent(groupId, uid)) _openChat(from: tile);
          },
        ),
      ),
    );
  }

  Widget _chatTileBody(
    ColorScheme cs, {
    required bool locked,
    required VoidCallback onTap,
    bool unread = false,
  }) {
    final s = LocaleService.current;
    final color = locked ? cs.onSurfaceVariant : cs.onPrimary;
    return Material(
      color: locked ? cs.surfaceContainerHigh : cs.primary,
      borderRadius: BorderRadius.circular(22),
      child: InkWell(
        borderRadius: BorderRadius.circular(22),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 18),
          child: Row(
            children: [
              Icon(
                locked
                    ? Icons.chat_bubble_outline_rounded
                    : Icons.chat_bubble_rounded,
                color: color,
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      s.chatTitle,
                      style: AppFonts.unbounded(
                        size: 17,
                        weight: 700,
                        color: color,
                      ),
                    ),
                    if (locked || unread) ...[
                      const SizedBox(height: 3),
                      Text(
                        locked
                            ? s.chatWaitsForPartner
                            : ruEn('Новые сообщения', 'New messages'),
                        style: AppFonts.onest(
                          size: 14,
                          weight: 500,
                          height: 1.3,
                          color: color,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Icon(
                locked
                    ? Icons.lock_outline_rounded
                    : Icons.arrow_forward_rounded,
                color: color,
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Тап по закрытой плитке: короткое объяснение, а не пустой чат.
  void _explainChatNeedsPartner() {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(LocaleService.current.chatWaitsForPartner),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  Widget _connectTiles(ColorScheme cs) {
    final s = LocaleService.current;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        OutlinedButton.icon(
          icon: const Icon(Icons.qr_code_scanner_rounded),
          label: Text(s.scanQr, textAlign: TextAlign.center),
          style: OutlinedButton.styleFrom(minimumSize: const Size(48, 52)),
          onPressed: _openQRScanner,
        ),
        const SizedBox(height: 6),
        TextButton.icon(
          icon: const Icon(Icons.qr_code_rounded),
          label: Text(s.showQr, textAlign: TextAlign.center),
          style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
          onPressed: _shownCode.isEmpty || _generating ? null : _showQRDialog,
        ),
      ],
    );
  }

  Widget _enterCodeCard(ColorScheme cs) {
    final open = _showCodeInput;
    return AnimatedContainer(
      duration: MediaQuery.disableAnimationsOf(context)
          ? Duration.zero
          : Motion.block,
      curve: Motion.standard,
      decoration: BoxDecoration(
        color: cs.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(open ? 28 : 999),
      ),
      padding: EdgeInsets.all(open ? 18 : 12),
      child: Column(
        children: [
          Semantics(
            button: true,
            expanded: open,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => setState(() => _showCodeInput = !_showCodeInput),
              child: Row(
                children: [
                  Container(
                    width: 52,
                    height: 52,
                    decoration: BoxDecoration(
                      color: cs.tertiaryContainer,
                      borderRadius: BorderRadius.circular(18),
                    ),
                    child: Icon(
                      Icons.keyboard_rounded,
                      color: cs.onTertiaryContainer,
                      size: 24,
                    ),
                  ),
                  const SizedBox(width: 16),
                  Expanded(
                    child: Text(
                      LocaleService.current.haveACode,
                      style: TextStyle(
                        fontFamily: 'Onest',
                        fontWeight: FontWeight.w700,
                        fontVariations: const [FontVariation('wght', 700)],
                        fontSize: 15.5,
                        color: cs.onSurface,
                      ),
                    ),
                  ),
                  AnimatedRotation(
                    turns: open ? 0.5 : 0,
                    duration: MediaQuery.disableAnimationsOf(context)
                        ? Duration.zero
                        : Motion.block,
                    child: Icon(
                      Icons.expand_more_rounded,
                      color: cs.onSurfaceVariant,
                      size: 26,
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (open) ...[
            const SizedBox(height: 16),
            _buildCodeInput(),
            const SizedBox(height: 14),
            SizedBox(
              width: double.infinity,
              child: FilledButton(
                onPressed: _submitting ? null : _submitCode,
                style: FilledButton.styleFrom(minimumSize: const Size(48, 48)),
                child: Text(
                  _submitting
                      ? LocaleService.current.loading
                      : LocaleService.current.connectPartnerBtn,
                  textAlign: TextAlign.center,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  void _showBadgeInfo(ProfileIcon icon) {
    final cs = ProfileTheme.themeFor(widget.theme).colorScheme;
    showAppSheet<void>(
      context,
      builder: (ctx) => SheetScaffold(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(24, 0, 24, 0),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  BadgeImage(icon.id, side: 40),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      icon.name,
                      style: TextStyle(
                        fontFamily: 'Unbounded',
                        fontSize: 19,
                        fontWeight: FontWeight.w700,
                        fontVariations: const [FontVariation('wght', 700)],
                        letterSpacing: -0.3,
                        color: cs.onSurface,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Text(
                icon.description,
                style: TextStyle(
                  fontFamily: 'Onest',
                  fontSize: 15,
                  height: 1.4,
                  color: cs.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 22),
              SizedBox(
                width: double.infinity,
                child: FilledButton(
                  onPressed: () => Navigator.of(ctx).pop(),
                  style: FilledButton.styleFrom(
                    backgroundColor: cs.primary,
                    foregroundColor: cs.onPrimary,
                    shape: const StadiumBorder(),
                    padding: const EdgeInsets.symmetric(vertical: 16),
                  ),
                  child: Text(
                    LocaleService.current.ok,
                    style: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _showInviteMoreSheet() async {
    final code = _shownCode;
    final groupId = pair.pairId;
    final s = LocaleService.current;
    if (code.isEmpty) {
      _showSnack(s.inviteCodeNotReady);
      return;
    }
    final copy = await showAppSheet<bool>(
      context,
      builder: (ctx) => SheetScaffold(
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(horizontal: 24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                s.inviteMoreMembers,
                style: AppFonts.unbounded(size: 18, weight: 700),
              ),
              Text(s.membersOfMax(pair.members.length, pair.maxMembers)),
              const SizedBox(height: 20),
              Text(
                code,
                textAlign: TextAlign.center,
                style: AppFonts.unbounded(size: 24, letterSpacing: 3),
              ),
              const SizedBox(height: 20),
              FilledButton.icon(
                onPressed: () => Navigator.pop(ctx, true),
                icon: const Icon(Icons.copy_rounded),
                label: Text(s.copy),
              ),
              TextButton.icon(
                onPressed: () => Navigator.pop(ctx, false),
                icon: const Icon(Icons.share_rounded),
                label: Text(s.share),
              ),
            ],
          ),
        ),
      ),
    );
    if (copy == null ||
        !mounted ||
        groupId != pair.pairId ||
        code != _shownCode) {
      return;
    }
    if (copy) {
      _handleCopy();
      return;
    }
    if (pair.inviteLink.isEmpty) {
      _showSnack(s.inviteCodeNotReady);
      return;
    }
    await _shareInvite(
      s.shareGroupInviteText(code, pair.inviteLink),
      subject: s.groupInvitation,
      sharePositionOrigin: shareOriginFromContext(context),
    );
  }

  String _getConnectedSuccessMessage() {
    final s = LocaleService.current;
    switch (pair.relationshipType) {
      case RelationshipType.couple:
        return s.connectedWithCouple(pair.partnerName);
      case RelationshipType.married:
        return s.marriedTo(pair.partnerName);
      case RelationshipType.friends:
        return s.friendsWith(pair.partnerName);
      case RelationshipType.buddies:
        return s.buddiesWith(pair.partnerName);
      case RelationshipType.custom:
        return s.customRelWith(pair.relationshipLabel, pair.partnerName);
    }
  }

  // ═══════════════════════════════════════════════════
  void _openChat({UnfoldSourceState? from}) {
    // Пары ещё нет — чат пуст и сообщение из него не уходит: `ChatService.send`
    // выходит на пустом `groupId`, и человек получает «Не удалось отправить»
    // вместо объяснения.
    if (pair.pairId.isEmpty) return;
    Navigator.push(
      context,
      unfoldFrom<void>(
        from,
        (_) => ChatScreen(
          pairData: widget.pairData,
          theme: widget.theme,
          userData: widget.userData,
          myDisplayName:
              widget.userData?.displayName ??
              (PbAuthService().currentProfile()?['displayName'] as String?) ??
              'Me',
          timerStart: widget.timerService?.systemTimer?.startDate,
        ),
      ),
    ).then((_) {
      if (mounted) setState(() {});
    });
  }

  Widget _buildCodeInput() {
    return TextField(
      controller: _codeController,
      textCapitalization: TextCapitalization.characters,
      autocorrect: false,
      enableSuggestions: false,
      textInputAction: TextInputAction.done,
      inputFormatters: [_formatter],
      onSubmitted: (_) => _submitCode(),
      enabled: !_submitting,
      textAlign: TextAlign.center,
      style: TextStyle(
        fontSize: 22,
        fontWeight: FontWeight.w800,
        letterSpacing: 2,
        color: primary,
      ),
      decoration: InputDecoration(
        counterText: '',
        hintText: '------',
        errorText: _codeError,
        errorMaxLines: 5,
        hintStyle: TextStyle(
          fontSize: 22,
          fontWeight: FontWeight.w800,
          letterSpacing: 2,
          color: widget.theme.textMuted,
        ),
        filled: true,
        fillColor: primary.withValues(alpha: 0.04),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide(
            color: _codeError != null
                ? Colors.red.shade300
                : primary.withValues(alpha: 0.12),
          ),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide(
            color: _codeError != null
                ? Colors.red.shade300
                : primary.withValues(alpha: 0.12),
          ),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide(color: primary, width: 2),
        ),
        contentPadding: const EdgeInsets.symmetric(
          vertical: 14,
          horizontal: 20,
        ),
      ),
      onChanged: (_) {
        if (_codeError != null) setState(() => _codeError = null);
      },
    );
  }

  Future<void> _submitCode() async {
    // Один код — один запрос. Diplink присылает его дважды (поток
    // DeepLinkService плюс буфер, забираемый после первого кадра), а кнопку
    // успевают нажать второй раз, пока идёт первый запрос. В журнале сервера это
    // видно как три-пять одинаковых приёмов в пределах полусекунды: первый
    // собирал пару, остальные натыкались на уже использованный код, и их ошибка
    // ложилась поверх успеха — человек читал «Код не найден» при собранной паре.
    if (_submitting) return;
    setState(() {
      _submitting = true;
      _codeError = null;
    });
    try {
      await _submitCodeOnce();
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  Future<void> _submitCodeOnce() async {
    final code = normalizeInviteCode(_codeController.text);
    final s = LocaleService.current;
    if (!isInviteCode(code)) {
      _reportCodeError(s.invalidCodeTryAgain);
      return;
    }
    if (pair.isSelfCode(code)) {
      _reportCodeError(s.cantInviteSelf);
      return;
    }
    final source = pair;
    final connection = source.manager.activeConnection;
    ForkE2E.rememberFragment(code, _formatter.fragmentFor(code));
    final bool ok;
    try {
      ok = await source.acceptCode(code);
    } catch (_) {
      if (mounted &&
          pair == source &&
          pair.manager.activeConnection == connection) {
        _reportCodeError(
          ruEn(
            'Не удалось подключиться. Проверьте соединение и повторите.',
            'Could not connect. Check your connection and try again.',
          ),
        );
      }
      return;
    }
    if (!mounted || source != pair) return;
    if (ok) {
      setState(_resetCodeInput);
      _showSnack(_getConnectedSuccessMessage());
      return;
    }
    if (pair.manager.activeConnection != connection) return;
    // Второе место — заявка, успешная отправка ещё не создаёт пару.
    if (pair.awaitingApproval && pair.manager.lastAcceptWaitingCode == code) {
      setState(_resetCodeInput);
      if (_invitationScroll.hasClients) _invitationScroll.jumpTo(0);
      if (pair.isPaired) _showSnack(s.waitingPendingTitle);
      return;
    }
    final msg = pair.lastAcceptMessage;
    _reportCodeError(msg != null && msg.isNotEmpty ? msg : s.codeNotFound);
  }

  void _reportCodeError(String message) {
    setState(() => _codeError = message);
    if (!_showCodeInput || pair.isPaired) _showSnack(message);
  }

  void _showSnack(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(msg),
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        margin: const EdgeInsets.fromLTRB(24, 0, 24, 100),
        backgroundColor: Colors.grey.shade800,
        duration: const Duration(seconds: 2),
      ),
    );
  }

  // ═══════════════════════════════════════════════════
  //  DIALOGS
  // ═══════════════════════════════════════════════════

  void _showQRDialog() {
    // Без кода показывать нечего: QR кодирует ссылку, а она без кода ведёт в
    // 404 (жалоба «партнёр не может перейти», 20.08.2026). Код выдаёт сервер,
    // и до ответа поле пустое — тогда просто ждём.
    final shownCode = _shownCode;
    if (shownCode.trim().isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            _sessionLost
                ? LocaleService.current.inviteSessionLost
                : LocaleService.current.inviteCodeNotReady,
          ),
        ),
      );
      return;
    }
    // Прямую ссылку с фрагментом E2E сканер разбирает локально.
    final qrData = pair.inviteDeepLink;
    final conn = pair.manager.activeConnection;
    final groupId = pair.pairId;
    bool valid() =>
        mounted &&
        conn == pair.manager.activeConnection &&
        groupId == pair.pairId &&
        shownCode == _shownCode &&
        !_generating;
    showAppSheet<void>(
      context,
      builder: (sheetCtx) => InvitationQr(
        pair: pair,
        code: shownCode,
        data: qrData,
        isCurrent: valid,
        onShare: () async {
          if (!valid()) return;
          final link = pair.inviteLink;
          final s = LocaleService.current;
          if (link.isEmpty) {
            _showSnack(s.inviteCodeNotReady);
            return;
          }
          await _shareInvite(
            s.joinMeLinkText(link),
            subject: s.loveAppInvitation,
            sharePositionOrigin: shareOriginFromContext(sheetCtx),
          );
        },
      ),
    );
  }

  void _openQRScanner() async {
    final code = await Navigator.push<String>(
      context,
      MaterialPageRoute(
        builder: (_) => const QRScannerScreen(),
        settings: const RouteSettings(name: '/qr_scanner'),
      ),
    );

    if (code != null && mounted) {
      _formatter.clear();
      _codeController.text = code;
      _showCodeInput = true;
      setState(() {});
      _submitCode();
    }
  }

  void _showAddGroupDialog() {
    final allCustomTypes = <String, Map<String, String>>{};
    for (final conn in pair.manager.connections) {
      for (final ct in conn.customRelationshipTypes) {
        final id = ct['id'] ?? '';
        if (id.isNotEmpty && !allCustomTypes.containsKey(id)) {
          allCustomTypes[id] = ct;
        }
      }
    }
    final cs = ProfileTheme.themeFor(widget.theme).colorScheme;
    final s = LocaleService.current;
    showModalSheet(
      context: context,
      isScrollControlled: true,
      showDragHandle: false,
      backgroundColor: cs.surfaceContainerLow,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(36)),
      ),
      builder: (sheetCtx) {
        Future<void> create(
          RelationshipType type, {
          String customLabel = '',
          String customEmoji = '',
        }) async {
          if (_creatingConnection) return;
          _creatingConnection = true;
          Navigator.of(sheetCtx).pop();
          _resetCodeInput();
          try {
            await pair.manager.addNewConnection(
              type: type,
              customLabel: customLabel,
              customEmoji: customEmoji,
            );
            if (!mounted) return;
            setState(() {});
            _showSnack(s.newConnectionAdded);
          } finally {
            _creatingConnection = false;
          }
        }

        return SafeArea(
          top: false,
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.of(sheetCtx).size.height * 0.85,
            ),
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(20, 14, 20, 20),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  sheetHandle(cs),
                  sheetHeader(
                    cs,
                    s.addNewConnection,
                    s.chooseTypeForConnection,
                  ),
                  typeSheetOption(
                    cs: cs,
                    icon: Icons.favorite_rounded,
                    title: s.inLoveStatus,
                    subtitle: s.perfectForCouples,
                    onTap: () => create(RelationshipType.couple),
                  ),
                  typeSheetOption(
                    cs: cs,
                    icon: Icons.diamond_rounded,
                    title: s.married,
                    subtitle: s.forMarriedPartners,
                    onTap: () => create(RelationshipType.married),
                  ),
                  typeSheetOption(
                    cs: cs,
                    icon: Icons.handshake_rounded,
                    title: s.friends,
                    subtitle: s.connectWithBestFriend,
                    onTap: () => create(RelationshipType.friends),
                  ),
                  typeSheetOption(
                    cs: cs,
                    icon: Icons.groups_rounded,
                    title: s.bestBuddies,
                    subtitle: s.forInseparableCompanions,
                    onTap: () => create(RelationshipType.buddies),
                  ),
                  ...allCustomTypes.values.map(
                    (ct) => typeSheetOption(
                      cs: cs,
                      icon: relIconForEmoji(ct['emoji'] ?? ''),
                      title: ct['label'] ?? s.custom,
                      subtitle: s.yourCustomType,
                      onTap: () => create(
                        RelationshipType.custom,
                        customLabel: ct['label'] ?? '',
                        customEmoji: ct['emoji'] ?? '',
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  /// Открыть подпись по идентификатору — плитка имени знает только его.
  Future<void> _renamePartnerByUid(String uid) async {
    final member = pair.partners.where((m) => m.uid == uid).firstOrNull;
    if (member == null) return;
    await _showRenameDialog(member);
  }

  Future<void> _showRenameDialog(GroupMember member) async {
    final current = NicknameService.instance.get(member.uid);
    final groupId = pair.pairId;
    final name = await AppDialog.prompt(
      context,
      title: LocaleService.current.renamePartner,
      label: LocaleService.current.renamePartnerHint,
      hint: member.name,
      initial: current,
      resetLabel: ruEn('Вернуть имя партнёра', 'Restore original name'),
      confirmLabel: LocaleService.current.save,
      maxLength: 30,
    );
    if (name == null || !_isCurrent(groupId, member.uid)) return;
    if (name.isEmpty) {
      await pair.clearNickname(member.uid);
    } else {
      await pair.setNickname(member.uid, name);
    }
    if (mounted) setState(() {});
  }

  Future<void> _showConnectionActions() async {
    if (_disconnecting) return;
    final conn = pair.manager.activeConnection;
    if (conn == null || conn.isSolo) return;
    final groupId = pair.pairId;
    final partner = pair.partners.firstOrNull;
    final uid = partner?.uid ?? '';
    final name = partner == null
        ? connectionName(conn)
        : pair.displayNameOf(partner);
    final connected = pair.isPaired && !pair.waitingMode;
    final action = await chooseConnectionAction(
      context,
      name: name,
      connected: connected,
      canRename: connected && uid.isNotEmpty,
      canInvite: pair.canInviteMore,
      canRemove: pair.manager.connections.length > 1,
    );
    if (!mounted ||
        action == null ||
        pair.manager.activeConnection != conn ||
        pair.pairId != groupId ||
        (pair.partners.firstOrNull?.uid ?? '') != uid ||
        (pair.isPaired && !pair.waitingMode) != connected) {
      return;
    }
    switch (action) {
      case ConnectionAction.rename:
        await _renamePartnerByUid(uid);
      case ConnectionAction.relationship:
        _editRelationship();
      case ConnectionAction.qr:
        _showQRDialog();
      case ConnectionAction.invite:
        if (pair.canInviteMore) await _showInviteMoreSheet();
      case ConnectionAction.disconnect:
        await _showUnpairDialog();
      case ConnectionAction.remove:
        await _confirmDeleteConnection(conn.id, name: name);
    }
  }

  Future<void> _confirmDeleteConnection(
    String connectionId, {
    String name = '',
  }) async {
    final s = LocaleService.current;
    final conn = pair.manager.activeConnection;
    if (conn == null || conn.isSolo || conn.id != connectionId) return;
    final groupId = pair.pairId;
    final waiting = pair.waitingMode;
    final confirmed = await AppDialog.confirm(
      context,
      title: name.isEmpty
          ? s.deleteConnection
          : s.deleteConnectionWith.replaceAll('{name}', name),
      message: waiting
          ? s.waitingCancelHint
          : ruEn(
              'Код приглашения для этой связи больше не будет доступен на устройстве.',
              'This invitation code will no longer be available on this device.',
            ),
      confirmLabel: s.delete,
      destructive: true,
    );
    // Someone may have just accepted the invitation while this sheet was open.
    if (!confirmed ||
        !mounted ||
        conn != pair.manager.activeConnection ||
        groupId != pair.pairId ||
        waiting != pair.waitingMode ||
        (pair.isPaired && !waiting)) {
      return;
    }
    final ok = await pair.manager.removeConnection(connectionId);
    if (!mounted) return;
    if (!ok) {
      _showSnack(_unpairFailed);
      return;
    }
    setState(_resetCodeInput);
    _showSnack(s.connectionRemoved);
  }

  Future<void> _showUnpairDialog() async {
    if (_disconnecting) return;
    final groupId = pair.pairId;
    final partner = pair.partners.firstOrNull;
    final uid = partner?.uid ?? '';
    final name = partner == null
        ? pair.partnerName
        : pair.displayNameOf(partner);
    final ok = await AppDialog.confirm(
      context,
      title: LocaleService.current.disconnectQuestion,
      // fork (UX A12): говорим и про историю пары — она в новую пару не
      // переедет, а вернуть распавшуюся пару нельзя.
      message:
          '$name\n\n${LocaleService.current.disconnectDesc}\n\n${ruEn('Переписка, воспоминания и рисунки этой пары перестанут открываться в приложении — у вас и у партнёра. С новой парой всё начнётся заново.', 'Chat, memories and drawings of this pair will no longer open in the app — for you and your partner. A new pair starts from scratch.')}',
      confirmLabel: LocaleService.current.disconnect,
      destructive: true,
    );
    if (!mounted || !ok || _disconnecting || !_isCurrent(groupId, uid)) return;
    setState(() => _disconnecting = true);
    try {
      final done = await pair.unpair(); // fork (UX A12)
      if (!_isCurrent(groupId, uid)) return;
      if (!done) _showSnack(_unpairFailed);
    } catch (_) {
      if (_isCurrent(groupId, uid)) _showSnack(_unpairFailed);
    } finally {
      if (mounted) setState(() => _disconnecting = false);
    }
  }

  /// fork (UX A12): пара не распалась — и это видно, а не «свободен» молча.
  String get _unpairFailed => ruEn(
    'Не получилось отключиться: сервер не ответил. Пара осталась как была — попробуйте ещё раз.',
    'Couldn’t disconnect: the server didn’t respond. The pair is unchanged — try again.',
  );
}

// ═══════════════════════════════════════════════════
// QR Scanner Screen
// ═══════════════════════════════════════════════════
class QRScannerScreen extends StatefulWidget {
  const QRScannerScreen({super.key});

  @override
  State<QRScannerScreen> createState() => _QRScannerScreenState();
}

class _QRScannerScreenState extends State<QRScannerScreen> {
  bool _codeDetected = false;

  /// Сканер отдаёт короткий код или ссылку с фрагментом E2E.
  void _onScanned(String raw) {
    if (_codeDetected) return;
    final invite = Invitation.parse(raw);
    if (invite == null) return;
    final code = invite.code;
    ForkE2E.rememberFragment(code, invite.fragment);
    _codeDetected = true;
    Navigator.pop(context, code.toUpperCase());
  }

  @override
  Widget build(BuildContext context) {
    // Сканер чёрный: окно перехода под ним тоже должно быть чёрным.
    UnfoldTint.claim(context, Colors.black);
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        leading: IconButton(
          tooltip: ruEn('Закрыть', 'Close'),
          icon: const Icon(Icons.close, color: Colors.white),
          onPressed: () => Navigator.pop(context),
        ),
        title: Text(
          LocaleService.current.scanPartnersQr,
          style: const TextStyle(color: Colors.white),
        ),
      ),
      body: _scanner(),
    );
  }

  Widget _unavailable() {
    final s = LocaleService.current;
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(
              Icons.qr_code_scanner_rounded,
              size: 56,
              color: Colors.white54,
            ),
            const SizedBox(height: 18),
            Text(
              s.qrScannerUnavailable,
              textAlign: TextAlign.center,
              style: const TextStyle(
                fontFamily: 'Unbounded',
                fontSize: 17,
                fontWeight: FontWeight.w700,
                color: Colors.white,
              ),
            ),
            const SizedBox(height: 10),
            Text(
              s.qrScannerUnavailableHint,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontFamily: 'Onest',
                fontSize: 13.5,
                height: 1.4,
                color: Colors.white.withValues(alpha: 0.72),
              ),
            ),
            const SizedBox(height: 22),
            FilledButton(
              onPressed: () => Navigator.pop(context),
              style: FilledButton.styleFrom(
                backgroundColor: Colors.white,
                foregroundColor: Colors.black,
                shape: const StadiumBorder(),
                padding: const EdgeInsets.symmetric(
                  horizontal: 26,
                  vertical: 14,
                ),
              ),
              child: Text(
                s.qrEnterCodeManually,
                style: const TextStyle(
                  fontSize: 14.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _scanner() {
    return LayoutBuilder(
      builder: (context, constraints) {
        final size = constraints.biggest;
        final side = size.shortestSide * kQrWindowFraction;
        return MobileScanner(
          overlayBuilder: (_, _) => const QrViewfinder(),
          scanWindow: Rect.fromCenter(
            center: Offset(size.width / 2, size.height / 2),
            width: side,
            height: side,
          ),
          // Камера может отказать и при готовой модели: нет разрешения, занята
          // другой программой. Показываем то же понятное окно, а не голый
          // текст ошибки от плагина.
          errorBuilder: (context, error) => _unavailable(),
          onDetect: (capture) {
            for (final barcode in capture.barcodes) {
              final raw = barcode.rawValue;
              if (raw != null) _onScanned(raw);
            }
          },
        );
      },
    );
  }
}
