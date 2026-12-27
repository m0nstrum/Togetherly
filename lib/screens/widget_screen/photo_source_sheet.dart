import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';

import '../../dict_strings.dart';
import '../../services/locale_service.dart';
import '../../widgets/app_sheet.dart';

const String kPickLiveVideo = 'live-video';
const String kDropLiveVideo = 'live-video-off';

/// Grid cells accept only stills. The pair widget can also play a short,
/// encrypted animation.
class PhotoSourceSheet extends StatelessWidget {
  const PhotoSourceSheet({
    super.key,
    this.allowLive = false,
    this.liveActive = false,
  });

  final bool allowLive;
  final bool liveActive;

  @override
  Widget build(BuildContext context) {
    final s = LocaleService.current;
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    Widget option(
      IconData icon,
      String label,
      Object value, {
      String? detail,
      bool removal = false,
    }) {
      return ListTile(
        leading: Icon(icon, color: removal ? cs.error : cs.primary),
        title: Text(
          label,
          style: theme.textTheme.titleMedium?.copyWith(
            color: removal ? cs.error : cs.onSurface,
          ),
        ),
        subtitle: detail == null ? null : Text(detail),
        minTileHeight: 56,
        onTap: () => Navigator.of(context).pop(value),
      );
    }

    return SheetScaffold(
      child: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 6),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsetsDirectional.only(start: 16, bottom: 6),
              child: Row(
                children: [
                  Expanded(
                    child: Semantics(
                      header: true,
                      child: Text(
                        s.chooseSource,
                        style: theme.textTheme.titleLarge?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: s.close,
                    onPressed: () => Navigator.of(context).pop(),
                    icon: const Icon(Icons.close_rounded),
                  ),
                ],
              ),
            ),
            option(Icons.camera_alt_outlined, s.camera, ImageSource.camera),
            option(
              Icons.photo_library_outlined,
              s.gallery,
              ImageSource.gallery,
            ),
            if (allowLive)
              option(
                Icons.motion_photos_on_rounded,
                trKey('livePhotoLabel'),
                kPickLiveVideo,
                detail: trKey('livePickFormat'),
              ),
            if (allowLive && liveActive)
              option(
                Icons.motion_photos_off_rounded,
                trKey('liveRemove'),
                kDropLiveVideo,
                removal: true,
              ),
          ],
        ),
      ),
    );
  }
}
