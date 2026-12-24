import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/features/top_bar/top_bar_viewmodel.dart';
import 'package:frontend/models/count_text.dart';
import 'package:frontend/ui/common/row_words.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/sign.dart';
import 'package:frontend/ui/design/text_scale_cap.dart';
import 'package:frontend/ui/design/tokens.dart';

/// Says in one line whether the server is reached: 'online', with the number of
/// tracks after it where that is known, '219 tracks', or 'offline'. Each has
/// its sign before it.
class ConnectionText extends ConsumerWidget {
  const ConnectionText({super.key});

  /// How far the line stands below the middle of the bar.
  static const _drop = Offset(0, 1.5);

  /// How far each sign stands from the middle of its room in the line. The star
  /// is drawn in the upper half of its box.
  static const _starShift = Offset(-0.5, 2.25);
  static const _crossShift = Offset(-2.5, -0.75);

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final (isOffline, trackCount) = ref.watch(
      topBarStateProvider.select((bar) => (bar.isOffline, bar.trackCount)),
    );
    final connection = isOffline ? 'offline' : 'online';
    final OsmlColor ink = isOffline ? .error : .success;
    final count = trackCount == null
        ? null
        : countText(trackCount, '1 track', 'tracks');
    return OsmlTextScaleCap(
      child: Semantics(
        label: [connection, ?count].join(', '),
        excludeSemantics: true,
        child: Builder(
          builder: (context) => Transform.translate(
            offset: _drop * textScaleOf(context),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Transform.translate(
                  offset:
                      (isOffline ? _crossShift : _starShift) *
                      textScaleOf(context),
                  child: Sign(
                    isOffline ? .close : .done,
                    label: connection,
                    ink: ink,
                  ),
                ),
                const SizedBox(width: 5),
                RowWords([
                  RowWord(
                    connection,
                    weight: isOffline ? const FontWeight(520) : null,
                  ),
                ], ink: ink),
                if (count != null) ...[
                  SizedBox(width: context.osml.space(.md)),
                  RowWords([RowWord(count)]),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
