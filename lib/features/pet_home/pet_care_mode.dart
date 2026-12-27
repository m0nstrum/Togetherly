import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'pet_care_progress.dart';
import 'pet_care_scene.dart';
import 'pet_home_model.dart';

/// The room stays under the finger. Only the instructions scroll, so a
/// vertical stroke can never scroll the room out from under the pointer.
class PetCareMode extends StatelessWidget {
  const PetCareMode({
    super.key,
    required this.home,
    required this.pet,
    required this.progress,
    required this.english,
    required this.saving,
    required this.error,
    required this.submit,
  });
  final PetHome home;
  final Widget pet;
  final PetCareProgress progress;
  final bool english, saving;
  final String? error;
  final VoidCallback submit;

  String t(String ru, String en) => english ? en : ru;

  String get _hint => switch (progress.care) {
    PetCare.wash =>
      progress.drying
          ? t('Вытри питомца полотенцем', 'Dry your pet with the towel')
          : t('Проведи губкой по питомцу', 'Rub the sponge over your pet'),
    PetCare.pet => t(
      'Погладь питомца пальцем',
      'Stroke your pet with a finger',
    ),
    PetCare.feed =>
      progress.treat == PetTreat.berry
          ? t('Поднеси ягодку к питомцу', 'Drag the berry to your pet')
          : t(
              'Переноси угощение из миски к питомцу',
              'Drag treats from the bowl to your pet',
            ),
    PetCare.play => t(
      'Смахни мяч в любую сторону',
      'Flick the ball in any direction',
    ),
  };
  String get _step => switch (progress.care) {
    PetCare.wash =>
      progress.drying ? t('Вытереть', 'Dry') : t('Намылить', 'Lather'),
    PetCare.pet => t('Погладить', 'Stroke'),
    PetCare.feed => t('Дать кусочек', 'Give a bite'),
    PetCare.play => t('Бросить мяч', 'Throw the ball'),
  };

  String get _what => switch (progress.care) {
    PetCare.wash =>
      progress.drying ? t('Полотенце', 'Towel') : t('Пена', 'Foam'),
    PetCare.pet => t('Ласка', 'Petting'),
    PetCare.feed =>
      progress.treat == PetTreat.berry
          ? t('Ягодка', 'Berry')
          : t('Хрустяшки', 'Crunchies'),
    PetCare.play => t('Броски', 'Throws'),
  };

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, box) {
        final sideBySide = box.maxWidth >= 530 && box.maxWidth > box.maxHeight;
        final large = MediaQuery.textScalerOf(context).scale(16) >= 23;
        final side = sideBySide
            ? math.min(box.maxHeight, box.maxWidth * .49)
            : math.min(
                540.0,
                math.min(box.maxWidth, box.maxHeight * (large ? .51 : .61)),
              );

        final scene = SizedBox.square(
          dimension: side,
          child: PetCareScene(
            key: ValueKey((progress, side)),
            progress: progress,
            home: home,
            pet: pet,
            enabled: !saving && !progress.complete,
            stepName: () => _step,
            submit: submit,
          ),
        );
        final controls = Expanded(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 510),
              child: LayoutBuilder(
                builder: (context, space) {
                  final pinned =
                      !saving &&
                      space.maxHeight >= 150 &&
                      (large || space.maxHeight < 250);
                  final info = SingleChildScrollView(
                    padding: EdgeInsets.fromLTRB(22, 16, 22, pinned ? 8 : 18),
                    child: ListenableBuilder(
                      listenable: progress,
                      builder: (context, _) => _panel(context, pinned),
                    ),
                  );
                  if (!pinned) return info;
                  return Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Flexible(child: info),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(20, 6, 20, 12),
                        child: _submitButton(),
                      ),
                    ],
                  );
                },
              ),
            ),
          ),
        );
        if (sideBySide) {
          return Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [scene, controls],
          );
        }
        return Column(children: [scene, controls]);
      },
    );
  }

  Widget _submitButton() => FilledButton(
    onPressed: submit,
    style: FilledButton.styleFrom(
      minimumSize: const Size(48, 52),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
    ),
    child: Text(
      error == null
          ? t('Сделать сразу', 'Finish now')
          : t('Повторить', 'Try again'),
      textAlign: TextAlign.center,
    ),
  );

  Widget _panel(BuildContext context, bool pinned) {
    final cs = Theme.of(context).colorScheme;
    final value = '${progress.count} ${t("из", "of")} ${progress.total}';
    final message = error;
    final title = saving ? t('Сохраняем…', 'Saving…') : message ?? _hint;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          liveRegion: saving || message != null,
          child: Text(
            title,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: MediaQuery.textScalerOf(context).scale(16) >= 23
                  ? 17
                  : 20,
              fontWeight: FontWeight.w700,
              height: 1.2,
              color: cs.onSurface,
            ),
          ),
        ),
        const SizedBox(height: 14),
        if (saving)
          LinearProgressIndicator(semanticsLabel: title)
        else ...[
          if (message == null) ...[
            Semantics(
              container: true,
              liveRegion: true,
              label: _what,
              value: value,
              excludeSemantics: true,
              child: Column(
                children: [
                  Row(
                    children: [
                      for (var i = 0; i < progress.total; i++)
                        Expanded(
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 3),
                            child: LinearProgressIndicator(
                              value: (progress.fraction * progress.total - i)
                                  .clamp(0, 1)
                                  .toDouble(),
                              minHeight: 7,
                              color: cs.primary,
                              backgroundColor: cs.onSurface.withValues(
                                alpha: .13,
                              ),
                              borderRadius: BorderRadius.circular(4),
                              stopIndicatorRadius: 0,
                              trackGap: 0,
                            ),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Text(
                    '$_what · $value',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 15,
                      color: cs.onSurface,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 16),
          ],
          if (!pinned) _submitButton(),
          if (message == null) ...[
            const SizedBox(height: 10),
            Text(
              t(
                'Удерживай палец на питомце для одного шага',
                'Hold your pet to take one step',
              ),
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 13,
                height: 1.28,
                color: cs.onSurfaceVariant,
              ),
            ),
          ],
        ],
      ],
    );
  }
}
