import 'package:flutter/material.dart';
import 'package:home_widget/home_widget.dart';

import '../../dict_strings.dart' show trKey;
import '../../services/locale_service.dart';
import '../../services/widget_service.dart';
import '../../theme/fonts.dart';
import '../../theme/profile_theme.dart';
import 'controls.dart';
import 'installed_widgets.dart';

/// Одна прокрутка на вкладку. Каталог с дорогими превью собирается только
/// при переходе в него. Редакторы используют те же данные, что и каталог.
class WidgetHub extends StatefulWidget {
  const WidgetHub({
    super.key,
    required this.cs,
    required this.service,
    required this.paired,
    required this.catalog,
    required this.onPostcard,
    required this.editors,
    required this.actions,
    required this.supported,
  });

  final ColorScheme cs;
  final WidgetService service;
  final bool paired;
  final Widget Function() catalog;
  final VoidCallback onPostcard;
  final Map<InstalledKind, Widget Function()> editors;
  final Map<InstalledKind, VoidCallback> actions;
  final bool supported;

  @override
  State<WidgetHub> createState() => WidgetHubState();
}

class WidgetHubState extends State<WidgetHub> {
  bool _catalog = false;
  InstalledKind? _expanded;
  Future<Map<InstalledKind, int>>? _installed;
  ColorScheme get _cs => widget.cs;
  AppStrings get _s => LocaleService.current;

  @override
  void initState() {
    super.initState();
    if (widget.supported) _installed = _load();
  }

  Future<Map<InstalledKind, int>> _load() async {
    final widgets = await HomeWidget.getInstalledWidgets().timeout(
      const Duration(seconds: 8),
    );
    return countInstalled(widgets);
  }

  void refresh() {
    if (widget.supported && !_catalog) {
      setState(() {
        _installed = _load();
      });
    }
  }

  void showCatalog() => setState(() => _catalog = true);

  void _showMine() {
    if (!_catalog) return;
    setState(() {
      _catalog = false;
      if (widget.supported) _installed = _load();
    });
  }

  @override
  Widget build(BuildContext context) {
    return Theme(
      data: ProfileTheme.data(_cs),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 10, 20, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Semantics(
                  header: true,
                  child: Text(
                    _s.widgetsTitle,
                    style: AppFonts.unbounded(
                      size: 24,
                      letterSpacing: -0.8,
                      color: _cs.onSurface,
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                Material(
                  color: _cs.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(20),
                  clipBehavior: Clip.antiAlias,
                  child: Padding(
                    padding: const EdgeInsets.all(4),
                    child: IntrinsicHeight(
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          _tab(trKey('widgetMine'), !_catalog, _showMine),
                          _tab(_s.add, _catalog, showCatalog),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            child: SingleChildScrollView(
              key: PageStorageKey(_catalog ? 'widget-catalog' : 'widget-mine'),
              padding: EdgeInsets.fromLTRB(
                20,
                6,
                20,
                120 + MediaQuery.paddingOf(context).bottom,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  IosWidgetsUnavailable(cs: _cs),
                  if (_catalog)
                    widget.catalog()
                  else ...[
                    if (widget.supported)
                      FutureBuilder<Map<InstalledKind, int>>(
                        future: _installed,
                        builder: _buildInstalled,
                      ),
                    if (widget.paired) ...[
                      _heading(trKey('widgetAutosave')),
                      _AutosaveSettings(service: widget.service),
                    ],
                    const SizedBox(height: 16),
                    TextButton.icon(
                      onPressed: widget.onPostcard,
                      style: TextButton.styleFrom(
                        minimumSize: const Size(0, 48),
                      ),
                      icon: const Icon(Icons.mail_outline_rounded),
                      label: Text(
                        _s.createPostcardTitle,
                        textAlign: TextAlign.center,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _tab(String label, bool active, VoidCallback onTap) {
    return Expanded(
      child: Semantics(
        selected: active,
        button: true,
        child: Material(
          color: active ? _cs.primary : Colors.transparent,
          borderRadius: BorderRadius.circular(16),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onTap,
            child: Container(
              constraints: const BoxConstraints(minHeight: 48),
              alignment: Alignment.center,
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
              child: Text(
                label,
                textAlign: TextAlign.center,
                style: AppFonts.onest(
                  size: 14,
                  weight: 700,
                  color: active ? _cs.onPrimary : _cs.onSurface,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _heading(String text) => Padding(
    padding: const EdgeInsets.fromLTRB(4, 8, 4, 10),
    child: Semantics(
      header: true,
      child: Text(
        text,
        style: AppFonts.onest(size: 18, weight: 700, color: _cs.onSurface),
      ),
    ),
  );

  Widget _buildInstalled(
    BuildContext context,
    AsyncSnapshot<Map<InstalledKind, int>> snapshot,
  ) {
    final counts = snapshot.data;
    if (counts == null || counts.isEmpty) {
      final failed =
          snapshot.hasError && snapshot.connectionState == ConnectionState.done;
      final loading = !failed && counts == null;
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 24),
        child: Column(
          children: [
            if (loading)
              CircularProgressIndicator(semanticsLabel: _s.loading)
            else ...[
              Icon(
                failed ? Icons.sync_problem_rounded : Icons.widgets_outlined,
                size: 36,
                color: _cs.primary,
              ),
              const SizedBox(height: 12),
              Semantics(
                liveRegion: true,
                child: Text(
                  trKey(failed ? 'widgetUnavailable' : 'widgetEmpty'),
                  textAlign: TextAlign.center,
                  style: AppFonts.onest(size: 16, color: _cs.onSurface),
                ),
              ),
              const SizedBox(height: 16),
              FilledButton(
                style: FilledButton.styleFrom(minimumSize: const Size(0, 48)),
                onPressed: failed ? refresh : showCatalog,
                child: Text(
                  failed ? _s.retry : trKey('widgetBrowse'),
                  textAlign: TextAlign.center,
                ),
              ),
            ],
          ],
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _heading(trKey('widgetInstalled')),
        _Group(
          children: [
            for (final kind in InstalledKind.values)
              if (counts.containsKey(kind)) _row(kind, counts[kind]!),
          ],
        ),
        const SizedBox(height: 16),
      ],
    );
  }

  Widget _row(InstalledKind kind, int count) {
    final (label, icon) = kind.label(_s);
    final editor = widget.editors[kind];
    final action = widget.actions[kind];
    final open = editor != null && kind == _expanded;
    return Column(
      key: ValueKey(kind),
      children: [
        Semantics(
          expanded: editor == null ? null : open,
          child: ListTile(
            leading: Icon(icon, color: _cs.primary),
            minLeadingWidth: 24,
            subtitle: kind.onLockScreen
                ? Text(trKey('widgetLockScreen'))
                : null,
            title: Text(
              count > 1 ? '$label ×\u00a0$count' : label,
              style: AppFonts.onest(
                size: 16,
                weight: 600,
                color: _cs.onSurface,
              ),
            ),
            trailing: editor != null
                ? Icon(
                    open
                        ? Icons.expand_less_rounded
                        : Icons.expand_more_rounded,
                  )
                : action != null
                ? const Icon(Icons.chevron_right_rounded)
                : null,
            onTap: editor == null
                ? action
                : () => setState(() => _expanded = open ? null : kind),
          ),
        ),
        if (open)
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 16),
            child: editor(),
          ),
      ],
    );
  }
}

class _Group extends StatelessWidget {
  const _Group({required this.children});
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Material(
      color: cs.surfaceContainerHigh,
      borderRadius: BorderRadius.circular(24),
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          for (var i = 0; i < children.length; i++) ...[
            if (i > 0)
              Divider(
                height: 1,
                indent: 16,
                endIndent: 16,
                color: cs.outlineVariant,
              ),
            children[i],
          ],
        ],
      ),
    );
  }
}

class _AutosaveSettings extends StatelessWidget {
  const _AutosaveSettings({required this.service});
  final WidgetService service;

  @override
  Widget build(BuildContext context) {
    final s = LocaleService.current;
    final cs = Theme.of(context).colorScheme;
    Widget toggle(String title, bool value, ValueChanged<bool> change) =>
        SwitchListTile.adaptive(
          title: Text(
            title,
            style: AppFonts.onest(size: 15, weight: 500, color: cs.onSurface),
          ),
          contentPadding: EdgeInsets.symmetric(
            horizontal: MediaQuery.sizeOf(context).width < 360 ? 8 : 16,
            vertical: 4,
          ),
          value: value,
          onChanged: change,
        );

    return ListenableBuilder(
      listenable: service,
      builder: (context, _) => _Group(
        children: [
          toggle(
            s.photoToMemoryLane,
            service.autoSendPhotoToMemory,
            service.setAutoSendPhotoToMemory,
          ),
          toggle(
            s.messagestoMemoryLane,
            service.autoSendMessageToMemory,
            service.setAutoSendMessageToMemory,
          ),
          toggle(
            s.musicToMemoryLane,
            service.autoSendMusicToMemory,
            service.setAutoSendMusicToMemory,
          ),
          toggle(
            s.moodToCalendar,
            service.autoSendMoodToCalendar,
            service.setAutoSendMoodToCalendar,
          ),
        ],
      ),
    );
  }
}
