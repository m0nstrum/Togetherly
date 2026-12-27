import 'package:flutter/material.dart';

import '../../dict_strings.dart' show ruEn;
import '../../models/pair_data.dart';
import '../../models/profile_icon.dart';
import '../../services/chat_service.dart';
import '../../services/locale_service.dart';
import '../../services/pb_data_service.dart';
import '../../services/presence_service.dart';
import '../../theme/fonts.dart';
import '../../utils/couple_days.dart';
import '../../widgets/common/badge_image.dart';
import '../../widgets/common/stable_stream_builder.dart';
import '../home/widgets/relationship_type_dialog.dart';
import 'connection_bar.dart';

/// Each stream belongs to one identity. Keep it across rebuilds, but never
/// reuse its last snapshot when switching to another partner.
class ConnectionSignals {
  const ConnectionSignals();

  Stream<bool> online(String uid) => PresenceService().watchOnline(uid);
  Stream<bool> unread(String groupId) =>
      ChatService.instance.watchHasUnread(groupId);
  Stream<String?> badge(String uid) async* {
    final profile = await PbDataService().loadPartnerCard(uid);
    final id = profile?['badge'];
    if (id is String && id.isNotEmpty) yield id;
  }
}

int daysUntilAnniversary(DateTime date, DateTime now) {
  final today = DateUtils.dateOnly(now);
  var next = DateTime(today.year, date.month, date.day);
  if (next.isBefore(today)) {
    next = DateTime(today.year + 1, date.month, date.day);
  }
  return calendarDaysBetween(today, next);
}

class ConnectedView extends StatelessWidget {
  const ConnectedView({
    super.key,
    required this.pair,
    required this.name,
    required this.uid,
    required this.avatar,
    required this.days,
    required this.chat,
    this.pendingApproval,
    required this.signals,
    required this.onRename,
    required this.onRelationship,
    required this.onBadge,
    required this.onManage,
    required this.onMissYou,
    required this.onTouch,
    required this.onWishes,
  });

  final PairData pair;
  final String name, uid;
  final Widget avatar, chat;
  final Widget? pendingApproval;
  final int days;
  final ConnectionSignals signals;
  final VoidCallback onRelationship, onManage;
  final VoidCallback? onRename, onMissYou, onTouch, onWishes;
  final ValueChanged<ProfileIcon> onBadge;

  @override
  Widget build(BuildContext context) {
    final s = LocaleService.current;
    final cs = Theme.of(context).colorScheme;
    final anniversary = pair.anniversaryDate;
    final until = anniversary == null
        ? null
        : daysUntilAnniversary(anniversary, DateTime.now());
    final ready = pair.pairId.isNotEmpty && uid.isNotEmpty;
    return SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(
        20,
        20,
        20,
        MediaQuery.paddingOf(context).bottom + 112,
      ),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (pendingApproval != null) ...[
                pendingApproval!,
                const SizedBox(height: 16),
              ],
              _identity(context),
              const SizedBox(height: 18),
              chat,
              const SizedBox(height: 16),
              Material(
                color: cs.surfaceContainerLow,
                borderRadius: BorderRadius.circular(22),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 14,
                  ),
                  child: Row(
                    children: [
                      Icon(
                        Icons.calendar_today_rounded,
                        size: 23,
                        color: cs.primary,
                      ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '$days ${s.tgDaysTogetherCaption(days)}',
                              style: AppFonts.onest(
                                size: 19,
                                weight: 750,
                                color: cs.onSurface,
                              ),
                            ),
                            if (until != null)
                              Text(
                                switch (until) {
                                  0 => s.anniversaryTodayTitle,
                                  1 => s.anniversaryTomorrowTitle,
                                  _ =>
                                    '${s.anniversaryDate} ${s.tgInDays(until)}',
                                },
                                style: AppFonts.onest(
                                  size: 14,
                                  height: 1.35,
                                  color: cs.onSurfaceVariant,
                                ),
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),

              if (ready &&
                  (onMissYou != null ||
                      onTouch != null ||
                      onWishes != null)) ...[
                const SizedBox(height: 16),
                if (onMissYou != null)
                  _Action(
                    icon: Icons.favorite_outline_rounded,
                    title: s.missYouTitle,
                    subtitle: ruEn(
                      'Выбрать знак внимания',
                      'Choose a little gesture',
                    ),
                    onTap: onMissYou!,
                  ),
                if (onTouch != null)
                  _Action(
                    icon: Icons.touch_app_outlined,
                    title: ruEn('Прикосновение', 'Touch'),
                    subtitle: ruEn(
                      'Коснуться экрана вдвоём',
                      'Touch the screen together',
                    ),
                    onTap: onTouch!,
                  ),
                if (onWishes != null)
                  _Action(
                    icon: Icons.bookmark_border_rounded,
                    title: ruEn('Хочу с тобой', 'Wishes'),
                    subtitle: ruEn(
                      'Общий список желаний',
                      'Your shared wish list',
                    ),
                    onTap: onWishes!,
                  ),
              ],
              const SizedBox(height: 12),
              const Divider(height: 1),
              _Action(
                icon: Icons.tune_rounded,
                title: manageConnectionLabel,
                onTap: onManage,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _identity(BuildContext context) {
    final s = LocaleService.current;
    final cs = Theme.of(context).colorScheme;
    Widget title({required bool compact}) => Row(
      children: [
        Expanded(
          child: Semantics(
            header: true,
            child: Text(
              name,
              style: compact
                  ? AppFonts.onest(
                      size: 21,
                      weight: 800,
                      height: 1.15,
                      color: cs.onSurface,
                    )
                  : AppFonts.unbounded(
                      size: 23,
                      weight: 700,
                      height: 1.23,
                      color: cs.onSurface,
                    ),
            ),
          ),
        ),
        if (onRename != null)
          IconButton(
            tooltip: s.renamePartner,
            icon: const Icon(Icons.edit_outlined, size: 20),
            onPressed: onRename,
          ),
      ],
    );
    final details = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (uid.isNotEmpty)
          StableStreamBuilder<bool>(
            create: () => signals.online(uid),
            keys: [signals, uid],
            builder: (ctx, snap) {
              if (!snap.hasData) {
                return Text(
                  ruEn('Статус неизвестен', 'Status unavailable'),
                  style: AppFonts.onest(size: 14, color: cs.onSurfaceVariant),
                );
              }
              final online = snap.data!;
              return Row(
                children: [
                  Icon(
                    Icons.circle,
                    size: 9,
                    color: online
                        ? (cs.brightness == Brightness.dark
                              ? const Color(0xff70deac)
                              : const Color(0xff167451))
                        : cs.outline,
                  ),
                  const SizedBox(width: 7),
                  Expanded(
                    child: Text(
                      online ? s.online : s.offline,
                      style: AppFonts.onest(
                        size: 15,
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                  ),
                ],
              );
            },
          ),
        Row(
          children: [
            Flexible(
              child: TextButton.icon(
                onPressed: onRelationship,
                key: const ValueKey('connection-relationship'),
                style: TextButton.styleFrom(
                  foregroundColor: cs.primary,
                  minimumSize: const Size(48, 48),
                  padding: const EdgeInsetsDirectional.only(end: 4),
                  alignment: AlignmentDirectional.centerStart,
                ),
                icon: Icon(
                  relIconForType(
                    pair.relationshipType,
                    customEmoji: pair.relationshipEmoji,
                  ),
                  size: 18,
                ),
                label: Text(
                  pair.relationshipLabel,
                  style: AppFonts.onest(size: 15, weight: 650),
                ),
              ),
            ),
            if (uid.isNotEmpty)
              StableStreamBuilder<String?>(
                create: () => signals.badge(uid),
                keys: [signals, uid],
                builder: (context, snap) {
                  final id = snap.data;
                  if (id == null || id.isEmpty) return const SizedBox.shrink();
                  final badge = ProfileIcon.byId(id);
                  return IconButton(
                    tooltip: badge?.name ?? id,
                    onPressed: badge == null ? null : () => onBadge(badge),
                    icon: BadgeImage(id, side: 32),
                  );
                },
              ),
          ],
        ),
      ],
    );
    return LayoutBuilder(
      builder: (context, box) {
        final scaled = MediaQuery.textScalerOf(context).scale(23);
        if (box.maxWidth < 10 * scaled + 76 || name.characters.length > 12) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              title(compact: true),
              const SizedBox(height: 12),
              Row(
                children: [
                  avatar,
                  const SizedBox(width: 16),
                  Expanded(child: details),
                ],
              ),
            ],
          );
        }
        return Row(
          children: [
            avatar,
            const SizedBox(width: 18),
            Expanded(child: Column(children: [title(compact: false), details])),
          ],
        );
      },
    );
  }
}

class _Action extends StatelessWidget {
  const _Action({
    required this.icon,
    required this.title,
    this.subtitle,
    required this.onTap,
  });
  final IconData icon;
  final String title;
  final String? subtitle;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Material(
      type: MaterialType.transparency,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(16),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 15),
          child: Row(
            children: [
              Icon(icon, size: 25, color: cs.primary),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: AppFonts.onest(
                        size: 17,
                        weight: 700,
                        color: cs.onSurface,
                      ),
                    ),
                    if (subtitle != null)
                      Text(
                        subtitle!,
                        style: AppFonts.onest(
                          size: 14,
                          height: 1.35,
                          color: cs.onSurfaceVariant,
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Icon(Icons.chevron_right_rounded, color: cs.onSurfaceVariant),
            ],
          ),
        ),
      ),
    );
  }
}
