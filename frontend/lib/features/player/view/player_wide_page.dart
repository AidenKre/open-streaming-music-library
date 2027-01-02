import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:frontend/features/player/player_viewmodel.dart';
import 'package:frontend/features/player/view/player_wide_columns.dart';
import 'package:frontend/ui/design/page_spec.dart';
import 'package:frontend/ui/design/page_template.dart';
import 'package:frontend/ui/design/text_scale_cap.dart';

/// The page of the player on a wide layout, as high as its room: the cover and
/// the facts of the track at the left, the rest at the right. In a room that is
/// too low for the left column the page scrolls.
class PlayerWidePage extends StatelessWidget {
  const PlayerWidePage({
    super.key,
    required this.track,
    required this.isLoading,
    required this.hint,
  });

  final PlayerTrack? track;
  final bool isLoading;
  final NothingPlayingHint? hint;

  static const _coverSize = 380.0;

  /// What stands above and below the cover, with plain text.
  static const _besideCover = 280.0;

  static const _left = 72.0;
  static const _between = 80.0;
  static const _right = 48.0;

  /// Without a cover and the texts beside it as wide as they are drawn.
  static const _fixedWidth = 224.0;
  static const _coverPart = 0.36;

  @override
  Widget build(BuildContext context) => OsmlTextScaleCap(
    child: LayoutBuilder(
      builder: (context, room) {
        final leftWidth = math.min(
          _coverSize,
          math.max(0.0, (room.maxWidth - _fixedWidth) * _coverPart),
        );
        final height = math.max(
          room.maxHeight - MediaQuery.paddingOf(context).vertical,
          _coverSize + _besideCover * textScaleOf(context),
        );
        return PageTemplate(
          PageSpec(
            exit: .close,
            showsBell: false,
            headerEndIsBesideExit: true,
            headerEnd: SizedBox(
              height: height,
              child: Padding(
                padding: const EdgeInsets.only(left: _left, right: _right),
                child: Row(
                  crossAxisAlignment: .stretch,
                  children: [
                    SizedBox(
                      width: leftWidth,
                      child: PlayerCoverColumn(track, size: leftWidth),
                    ),
                    const SizedBox(width: _between),
                    Expanded(
                      child: PlayerControlsColumn(
                        track: track,
                        isLoading: isLoading,
                        hint: hint,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            body: const [],
          ),
        );
      },
    ),
  );
}
