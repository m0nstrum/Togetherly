import 'package:flutter/material.dart';

import '../../dict_strings.dart' show ruEn;
import '../../models/connection.dart';
import '../../services/locale_service.dart';
import '../../services/nickname_service.dart';
import '../../theme/fonts.dart';
import '../../widgets/app_sheet.dart';

String connectionName(Connection connection) {
  final s = LocaleService.current;
  if (connection.isSolo) return s.solo;
  final partner = connection.partners.firstOrNull;
  if (partner != null) {
    final name = NicknameService.instance.resolve(partner.uid, partner.name);
    if (name.trim().isNotEmpty) return name;
  }
  if (connection.waitingMode && connection.placeholderName.isNotEmpty) {
    return connection.placeholderName;
  }
  return connection.partnerName.trim().isEmpty
      ? s.waiting
      : connection.partnerName;
}

/// Tap for a named list. Swiping is a shortcut between non-solo connections.
/// A long press can only open the same menu as the visible settings button.
class ConnectionBar extends StatelessWidget {
  const ConnectionBar({
    super.key,
    required this.connections,
    required this.active,
    required this.onSelect,
    required this.onAdd,
    required this.onManage,
  });

  final List<Connection> connections;
  final Connection? active;
  final ValueChanged<Connection> onSelect;
  final VoidCallback onAdd;
  final VoidCallback? onManage;

  Future<void> _pick(BuildContext context) async {
    final s = LocaleService.current;
    final options = connections.toList(growable: false);
    final choice = await showAppSheet<Connection>(
      context,
      builder: (ctx) => SheetScaffold(
        title: ruEn('Мои связи', 'Connections'),
        action: CloseButton(),
        child: ListView.builder(
          shrinkWrap: true,
          itemCount: options.length,
          itemBuilder: (context, index) {
            final item = options[index];
            final selected = item == active;
            return ListTile(
              key: ValueKey('connection-${item.id}'),
              selected: selected,
              leading: Icon(
                item.isSolo
                    ? Icons.person_outline_rounded
                    : Icons.people_outline_rounded,
              ),
              title: Text(
                connectionName(item),
                style: AppFonts.onest(size: 17, weight: 600),
              ),
              subtitle: item.isSolo
                  ? null
                  : Text(
                      item.waitingMode
                          ? s.waitingBadge
                          : item.relationshipLabel,
                    ),
              trailing: selected ? const Icon(Icons.check_rounded) : null,
              onTap: () => Navigator.pop(ctx, item),
            );
          },
        ),
      ),
    );
    if (choice != null && context.mounted && choice != active) onSelect(choice);
  }

  @override
  Widget build(BuildContext context) {
    final s = LocaleService.current;
    final cs = Theme.of(context).colorScheme;
    final groups = connections.where((item) => !item.isSolo).toList();
    final index = active == null ? -1 : groups.indexOf(active!);
    final canPick = connections.length > 1;
    final current = active == null ? s.waiting : connectionName(active!);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: Row(
        children: [
          Expanded(
            child: GestureDetector(
              onHorizontalDragEnd: groups.length < 2 || index < 0
                  ? null
                  : (details) {
                      final v = details.primaryVelocity ?? 0;
                      if (v.abs() < 150) return;
                      final next =
                          (v < 0) ==
                          (Directionality.of(context) == TextDirection.ltr);
                      onSelect(
                        groups[(index + (next ? 1 : -1)) % groups.length],
                      );
                    },
              child: Material(
                type: MaterialType.transparency,
                child: InkWell(
                  key: const ValueKey('connection-picker'),
                  borderRadius: BorderRadius.circular(14),
                  onTap: canPick ? () => _pick(context) : null,
                  onLongPress: onManage,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(minHeight: 48),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      child: Row(
                        children: [
                          Flexible(
                            child: Text(
                              active?.isSolo == true ? s.solo : s.connect,
                              semanticsLabel: canPick
                                  ? ruEn(
                                      'Выбрать связь, сейчас $current',
                                      'Switch connection, currently $current',
                                    )
                                  : null,
                              style: AppFonts.unbounded(
                                size: 20,
                                weight: 700,
                                color: cs.onSurface,
                              ),
                            ),
                          ),
                          if (canPick)
                            Icon(
                              Icons.expand_more_rounded,
                              color: cs.onSurfaceVariant,
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
          IconButton(
            tooltip: s.addNewConnection,
            onPressed: onAdd,
            icon: const Icon(Icons.person_add_alt_1_rounded),
          ),
          if (onManage != null)
            IconButton(
              key: const ValueKey('connection-settings'),
              tooltip: manageConnectionLabel,
              onPressed: onManage,
              icon: const Icon(Icons.tune_rounded),
            ),
        ],
      ),
    );
  }
}

String get manageConnectionLabel =>
    ruEn('Управление связью', 'Manage connection');

enum ConnectionAction { rename, relationship, qr, invite, disconnect, remove }

/// Keep the entire sheet scrollable, including a long partner name on a small
/// phone. The caller checks that the choice still refers to the same group.
Future<ConnectionAction?> chooseConnectionAction(
  BuildContext context, {
  required String name,
  required bool canRename,
  required bool connected,
  required bool canInvite,
  required bool canRemove,
}) {
  final s = LocaleService.current;
  return showAppSheet<ConnectionAction>(
    context,
    builder: (ctx) {
      final cs = Theme.of(ctx).colorScheme;
      Widget option(
        ConnectionAction action,
        IconData icon,
        String label, {
        bool destructive = false,
      }) {
        final color = destructive ? cs.error : cs.onSurface;
        return ListTile(
          key: ValueKey(action),
          leading: Icon(icon, color: color),
          title: Text(
            label,
            style: AppFonts.onest(size: 16, weight: 600, color: color),
          ),
          onTap: () => Navigator.pop(ctx, action),
        );
      }

      return SheetScaffold(
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsetsDirectional.only(start: 16),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        name,
                        style: AppFonts.unbounded(
                          size: 18,
                          weight: 700,
                          color: cs.onSurface,
                        ),
                      ),
                    ),
                    const CloseButton(),
                  ],
                ),
              ),
              if (canRename)
                option(
                  ConnectionAction.rename,
                  Icons.edit_outlined,
                  s.renamePartner,
                ),
              if (connected) ...[
                option(
                  ConnectionAction.relationship,
                  Icons.favorite_border_rounded,
                  s.relationshipType,
                ),
                option(ConnectionAction.qr, Icons.qr_code_rounded, s.showQr),
                if (canInvite)
                  option(
                    ConnectionAction.invite,
                    Icons.person_add_alt_rounded,
                    s.inviteMore,
                  ),
              ],
              if (connected || canRemove)
                const Divider(indent: 16, endIndent: 16),
              if (connected)
                option(
                  ConnectionAction.disconnect,
                  Icons.link_off_rounded,
                  s.disconnect,
                  destructive: true,
                )
              else if (canRemove)
                option(
                  ConnectionAction.remove,
                  Icons.delete_outline_rounded,
                  s.deleteConnectionAction,
                  destructive: true,
                ),
            ],
          ),
        ),
      );
    },
  );
}
