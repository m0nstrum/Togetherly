import '../../services/pocketbase_service.dart';
import '../../widgets/avatar_widget.dart';
import '../../widgets/mood_image.dart';
import '../../widgets/storage_image.dart';
import '../../widgets/widget_content_view.dart';
import 'package:flutter/material.dart';
import '../../utils/safe_text.dart';
import '../../models/pair_data.dart';
import '../../theme/app_theme.dart';
import '../../widgets/common/animations.dart';
import '../miss_you_button.dart';
import 'widgets/relationship_type_dialog.dart';
import '../gifts/partner_profile_screen.dart';
import '../../dict_strings.dart' show ruEn;

/// Высота всех блоков шапки.
///
/// Аватары, пилюля типа связи, счёт «скучаю» и круглая кнопка стоят на одной
/// линии и имеют одинаковый рост. До этого их было четыре разных (48, 30, 34 и
/// 28), и строка выглядела собранной из чужих деталей.
///
/// Тридцать четыре, а не сорок: на 360 dp в ряд должны поместиться два
/// аватара, слово «Встречаемся» целиком, оба счёта и сердце. На сорока это не
/// сходится — слово начинает резаться, а резать его нельзя.
const double kHeaderControlHeight = 38;

/// Высота строки. Больше самих блоков: разница уходит в область нажатия,
/// чтобы пилюли ростом 34 всё равно ловили палец по-человечески.
const double kHeaderRowHeight = 50;

/// Насколько соседний аватар наезжает на предыдущий.
const double _avatarStep = 24;

/// Шапка главного экрана: аватары, тип связи, счёт «скучаю».
class HomeHeader extends StatelessWidget {
  final AppTheme theme;
  final bool isPaired;
  final String myAvatarUrl;
  final String myDisplayName;
  final List<GroupMember> partners;
  final MemberMood myMood;
  final MemberMood Function(String uid) moodOf;
  final String statusBadgeText;
  final String statusBadgeEmoji;
  final VoidCallback? onRelationshipTap;
  final String pairId;

  /// Ключ счётчика «Скучаю» — за него держится подсказка про новый экран.
  final GlobalKey? missKey;

  /// Нажали «Скучаю» в шапке.
  final VoidCallback? onMissYou;

  /// fork (N5, N13): перейти на вкладку главной по номеру (3 — профиль,
  /// 2 — «Связь»). Не задан — тап по своему аватару открывает фото, а пилюля
  /// «Не в паре» остаётся неактивной.
  final ValueChanged<int>? onOpenTab;

  const HomeHeader({
    super.key,
    required this.theme,
    required this.isPaired,
    required this.myAvatarUrl,
    required this.myDisplayName,
    required this.partners,
    required this.myMood,
    required this.moodOf,
    required this.statusBadgeText,
    required this.statusBadgeEmoji,
    this.onRelationshipTap,
    required this.pairId,
    this.missKey,
    this.onMissYou,
    this.onOpenTab,
  });

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.textScalerOf(context).scale(13);
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 2, 14, 2),
      child: LayoutBuilder(
        builder: (context, box) => Row(
          children: [
            Expanded(child: LayoutBuilder(builder: _identity)),
            if (isPaired) ...[
              const SizedBox(width: 6),
              // Два длинных счёта могут занять всю шапку. Оставляем
              // аватарам и статусу как минимум половину доступного ряда.
              ConstrainedBox(
                constraints: BoxConstraints(maxWidth: (box.maxWidth - 6) / 2),
                child: MissYouButton(
                  key: missKey,
                  theme: theme,
                  groupId: pairId,
                  senderName: myDisplayName,
                  enabled: isPaired,
                  myAvatarUrl: myAvatarUrl,
                  partnerUid: partners.isEmpty ? '' : partners.first.uid,
                  partnerName: partners.isEmpty ? '' : partners.first.name,
                  partnerAvatarUrl: partners.isEmpty
                      ? null
                      : partners.first.avatar,
                  height: (size + 16).clamp(
                    kHeaderControlHeight,
                    double.infinity,
                  ),
                  onSent: onMissYou,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  static const _statusStyle = TextStyle(
    fontFamily: 'Onest',
    fontSize: 13,
    fontWeight: FontWeight.w600,
  );
  double get _avatarWidth =>
      kHeaderControlHeight +
      (isPaired ? partners.take(4).length * _avatarStep : 0);

  Widget _identity(BuildContext context, BoxConstraints box) {
    final scaler = MediaQuery.textScalerOf(context);
    final textWidth = TextPainter.computeWidth(
      text: TextSpan(
        text: statusBadgeText,
        style: DefaultTextStyle.of(context).style.merge(_statusStyle),
      ),
      textDirection: Directionality.of(context),
      textScaler: scaler,
    );
    // Учитываем реальную ширину оставшегося места после счётчика.
    const gap = 8.0;
    const chrome = 2 * 11 + 16; // внутренние поля и стрелка
    const decoration = 16 + 6; // значок и отступ
    final available = box.maxWidth - _avatarWidth - gap - chrome;
    if (available < 0 || (scaler.scale(13) > 13 && textWidth > available)) {
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _avatars(context),
          const SizedBox(height: 4),
          _statusPill(
            context,
            showIcon: textWidth + chrome + decoration <= box.maxWidth,
          ),
        ],
      );
    }
    return SizedBox(
      height: (scaler.scale(13) + 30).clamp(kHeaderRowHeight, double.infinity),
      child: Row(
        children: [
          _avatars(context),
          const SizedBox(width: gap),
          Expanded(
            child: _statusPill(
              context,
              showIcon: textWidth + decoration <= available,
            ),
          ),
        ],
      ),
    );
  }

  // ── Аватары ────────────────────────────────────────────────────────────────

  Widget _avatars(BuildContext context) {
    if (!isPaired) {
      return _avatarWithMood(
        context,
        myAvatarUrl,
        uid: PocketBaseService().userId ?? '',
        name: myDisplayName,
        mood: myMood,
        moodPosition: MoodBadgePosition.bottomRight,
      );
    }
    final shown = partners.take(4).toList();
    return SizedBox(
      width: _avatarWidth,
      height: kHeaderControlHeight,
      child: Stack(
        // Рамки аватарок выступают за кружки — не обрезаем их по шапке.
        clipBehavior: Clip.none,
        children: [
          Positioned(
            left: 0,
            child: _avatarWithMood(
              context,
              myAvatarUrl,
              uid: PocketBaseService().userId ?? '',
              name: myDisplayName,
              mood: myMood,
              moodPosition: MoodBadgePosition.topLeft,
            ),
          ),
          for (var i = 0; i < shown.length; i++)
            Positioned(
              left: (i + 1) * _avatarStep,
              child: _avatarWithMood(
                context,
                shown[i].avatar,
                uid: shown[i].uid,
                name: shown[i].name,
                mood: moodOf(shown[i].uid),
                moodPosition: MoodBadgePosition.bottomRight,
              ),
            ),
        ],
      ),
    );
  }

  /// Аватар с кольцом цветом фона.
  ///
  /// Кольцо разделяет наехавшие друг на друга кружки. Раньше эту роль играли
  /// белая обводка и тень — на тёмных темах обводка светилась чужим белым, а
  /// тень нарушала правило «глубину даёт тон, а не размытие».
  Widget _avatarWithMood(
    BuildContext context,
    String url, {
    required String uid,
    String? name,
    required MemberMood mood,
    required MoodBadgePosition moodPosition,
  }) {
    const badge = 18.0;
    // fork (N5): тап — профиль (партнёра или свой), долгое нажатие — фото
    // целиком; у заглушки с буквой тап тоже работает.
    final isMe = uid == (PocketBaseService().userId ?? '');
    final onTap = _avatarTap(context, uid, url, name, isMe);
    return Semantics(
      button: true,
      label: isMe
          ? ruEn('Мой профиль', 'My profile')
          : ruEn('Профиль: ${name ?? ''}', 'Profile: ${name ?? ''}'),
      child: GestureDetector(
        onTap: onTap,
        onLongPress: url.isEmpty
            ? null
            : () =>
                  openWidgetPhotoView(context, imageUrl: url, authorName: name),
        child: _avatarStack(uid, url, name, mood, moodPosition, badge),
      ),
    );
  }

  /// fork (N5): что делает тап по аватару.
  VoidCallback? _avatarTap(
    BuildContext context,
    String uid,
    String url,
    String? name,
    bool isMe,
  ) {
    if (isMe) {
      if (onOpenTab != null) return () => onOpenTab!(3);
      return url.isEmpty
          ? null
          : () => openWidgetPhotoView(context, imageUrl: url, authorName: name);
    }
    if (!isPaired || pairId.isEmpty) return null;
    return () => Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => PartnerProfileScreen(
          theme: theme,
          groupId: pairId,
          partnerUid: uid,
          partnerName: name ?? '',
          partnerAvatarUrl: url.isEmpty ? null : url,
        ),
        settings: const RouteSettings(name: '/partner'),
      ),
    );
  }

  Widget _avatarStack(
    String uid,
    String url,
    String? name,
    MemberMood mood,
    MoodBadgePosition moodPosition,
    double badge,
  ) {
    return SizedBox(
      width: kHeaderControlHeight,
      height: kHeaderControlHeight,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          FramedAvatar(
            uid: uid,
            size: kHeaderControlHeight,
            child: Container(
              width: kHeaderControlHeight,
              height: kHeaderControlHeight,
              padding: const EdgeInsets.all(2),
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: theme.bgGradient.first,
              ),
              child: ClipOval(
                child: url.isNotEmpty
                    ? StorageImage(
                        imageUrl: url,
                        fit: BoxFit.cover,
                        memCacheWidth: 120,
                        errorWidget: (context, url, error) =>
                            _avatarPlaceholder(name),
                      )
                    : _avatarPlaceholder(name),
              ),
            ),
          ),
          if (mood.isNotEmpty && mood.imagePath.isNotEmpty)
            Positioned(
              top: moodPosition == MoodBadgePosition.topLeft ? 0 : null,
              left: moodPosition == MoodBadgePosition.topLeft ? 0 : null,
              bottom: moodPosition == MoodBadgePosition.bottomRight ? 0 : null,
              right: moodPosition == MoodBadgePosition.bottomRight ? 0 : null,
              child: Container(
                padding: const EdgeInsets.all(1.5),
                decoration: BoxDecoration(
                  color: theme.bgGradient.first,
                  shape: BoxShape.circle,
                ),
                child: ClipOval(
                  child: MoodImage(
                    mood.imagePath,
                    width: badge,
                    height: badge,
                    fit: BoxFit.cover,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _avatarPlaceholder(String? name) {
    return Container(
      color: theme.primaryLight,
      child: Center(
        child: Text(
          (name ?? '').firstGraphemeUpper('?'),
          style: TextStyle(
            fontFamily: 'Unbounded',
            fontSize: 15,
            fontWeight: FontWeight.w700,
            color: theme.primary,
          ),
        ),
      ),
    );
  }

  // ── Тип связи ──────────────────────────────────────────────────────────────

  Widget _statusPill(BuildContext context, {required bool showIcon}) {
    final active = isPaired;
    // Подложка — поверхность карточки, а не `primaryLight`. У светлых ручных
    // палитр тот почти совпадает с фоном страницы (у вишнёвой `#FBEAEF` на
    // `#FCF0F3`), и пилюля выглядела вовсе без фона.
    final bg = active ? theme.cardSurface : theme.surfaceMuted;
    final fg = active ? theme.primary : theme.textMuted;
    // fork (N13): без пары пилюля ведёт на «Связь», где приглашают.
    final inviteTap = !active && onOpenTab != null ? () => onOpenTab!(2) : null;
    final tap = active ? onRelationshipTap : inviteTap;
    return Semantics(
      label: ruEn(
        'Тип связи: $statusBadgeText',
        'Relationship type: $statusBadgeText',
      ),
      button: tap != null,
      onTap: tap,
      excludeSemantics: true,
      child: GestureDetector(
        onTap: tap,
        behavior: HitTestBehavior.opaque,
        child: Container(
          height: (MediaQuery.textScalerOf(context).scale(13) + 16).clamp(
            kHeaderControlHeight,
            double.infinity,
          ),
          padding: const EdgeInsets.symmetric(horizontal: 11),
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(kHeaderControlHeight / 2),
          ),
          // Строка во всю ширину пилюли: значок слева, название занимает всё
          // свободное место, стрелка прижата к правому краю. При `min` она
          // липла к слову, и справа оставалась пустая половина пилюли.
          child: Row(
            children: [
              if (showIcon) ...[
                Icon(
                  statusBadgeEmoji.isNotEmpty
                      ? relIconForEmoji(statusBadgeEmoji)
                      : Icons.favorite_border_rounded,
                  color: fg,
                  size: 16,
                ),
                const SizedBox(width: 6),
              ],
              Expanded(
                child: Text(
                  statusBadgeText,
                  style: _statusStyle.copyWith(color: fg),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              if (active) Icon(Icons.expand_more_rounded, size: 16, color: fg),
              if (inviteTap != null)
                Icon(
                  Icons.person_add_alt_1_rounded,
                  size: 16,
                  color: theme.primary,
                ),
            ],
          ),
        ),
      ),
    );
  }
}
