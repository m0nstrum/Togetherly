import 'package:flutter/material.dart';

import '../../../dict_strings.dart' show trKey;
import '../../../services/locale_service.dart';
import '../../../theme/app_theme.dart';
import '../../../theme/fonts.dart';

/// Одна прокрутка для заголовка, подборки и настроек. При малой высоте
/// или большом шрифте кнопка тоже прокручивается, не закрывая фотографии.
class PhotoSelectionSheet extends StatelessWidget {
  const PhotoSelectionSheet({
    super.key,
    required this.theme,
    required this.title,
    required this.hint,
    required this.slivers,
    required this.action,
    required this.onPressed,
    this.busy = false,
    this.destructive = false,
    this.details,
    this.error,
    this.errorKey,
  });

  final AppTheme theme;
  final String title;
  final String hint;
  final List<Widget> slivers;
  final String action;
  final VoidCallback? onPressed;
  final bool busy;
  final bool destructive;
  final String? details;
  final String? error;
  final Key? errorKey;

  @override
  Widget build(BuildContext context) {
    final t = theme;
    final large = MediaQuery.textScalerOf(context).scale(15) > 20;
    final short = MediaQuery.sizeOf(context).height < 470;
    final colors = Theme.of(context).colorScheme;
    final fill = destructive ? colors.error : t.fillColor;
    final ink = AppThemes.onColor(fill);
    final footer = SafeArea(
      top: false,
      minimum: const EdgeInsets.fromLTRB(20, 10, 20, 16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (error != null)
            Semantics(
              key: errorKey,
              liveRegion: true,
              child: Container(
                margin: const EdgeInsets.only(bottom: 10),
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: colors.errorContainer,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Text(
                  error!,
                  style: AppFonts.onest(
                    size: 14,
                    color: colors.onErrorContainer,
                  ),
                ),
              ),
            ),
          if (details != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Text(
                details!,
                textAlign: TextAlign.center,
                style: AppFonts.onest(size: 14, color: t.textPrimary),
              ),
            ),
          FilledButton(
            onPressed: busy ? null : onPressed,
            style: FilledButton.styleFrom(
              backgroundColor: fill,
              foregroundColor: ink,
              disabledBackgroundColor: busy ? fill : t.surfaceMuted,
              disabledForegroundColor: busy ? ink : t.textSecondary,
              minimumSize: const Size(0, 52),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(16),
              ),
            ),
            child: busy
                ? SizedBox.square(
                    dimension: 22,
                    child: CircularProgressIndicator(
                      semanticsLabel: action,
                      strokeWidth: 2,
                      color: ink,
                    ),
                  )
                : Text(
                    action,
                    textAlign: TextAlign.center,
                    style: AppFonts.onest(size: 16, weight: 700),
                  ),
          ),
        ],
      ),
    );
    return DraggableScrollableSheet(
      initialChildSize: short || large ? 0.94 : 0.82,
      minChildSize: short ? 0.65 : 0.46,
      maxChildSize: 0.96,
      expand: false,
      builder: (context, scrollController) => Material(
        color: t.cardSurface,
        clipBehavior: Clip.antiAlias,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final inline =
                large ||
                constraints.maxHeight <
                    (error == null ? 260 : 405) + (details == null ? 0 : 100);
            return Column(
              children: [
                Expanded(
                  child: CustomScrollView(
                    controller: scrollController,
                    slivers: [
                      SliverToBoxAdapter(
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(20, 10, 12, 16),
                          child: Column(
                            children: [
                              Container(
                                width: 40,
                                height: 4,
                                decoration: BoxDecoration(
                                  color: t.divider,
                                  borderRadius: BorderRadius.circular(2),
                                ),
                              ),
                              const SizedBox(height: 8),
                              Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Expanded(
                                    child: Padding(
                                      padding: const EdgeInsets.only(top: 10),
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Semantics(
                                            header: true,
                                            child: Text(
                                              title,
                                              style: AppFonts.onest(
                                                size: 20,
                                                weight: 700,
                                                color: t.textPrimary,
                                              ),
                                            ),
                                          ),
                                          const SizedBox(height: 4),
                                          Text(
                                            hint,
                                            style: AppFonts.onest(
                                              size: 14,
                                              color: t.textSecondary,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                  IconButton(
                                    tooltip: LocaleService.current.close,
                                    onPressed: busy
                                        ? null
                                        : () => Navigator.pop(context),
                                    icon: const Icon(Icons.close_rounded),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      ),
                      ...slivers,
                      if (inline) SliverToBoxAdapter(child: footer),
                    ],
                  ),
                ),
                if (!inline) ...[Divider(height: 1, color: t.divider), footer],
              ],
            );
          },
        ),
      ),
    );
  }
}

/// Старый лист не должен показывать содержимое другой пары даже на время
/// возврата из системной галереи или при открытом вложенном выборе из ленты.
class PhotoEditorScope extends StatelessWidget {
  const PhotoEditorScope({
    super.key,
    required this.changes,
    required this.active,
    required this.child,
  });

  final Listenable changes;
  final bool Function() active;
  final Widget child;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: changes,
    child: child,
    builder: (context, child) {
      if (active()) return child!;
      return Material(
        child: SafeArea(
          top: false,
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Semantics(
                  liveRegion: true,
                  child: Text(trKey('widgetPhotosPairChanged')),
                ),
                const SizedBox(height: 16),
                FilledButton(
                  onPressed: () => Navigator.pop(context),
                  child: Text(LocaleService.current.close),
                ),
              ],
            ),
          ),
        ),
      );
    },
  );
}
