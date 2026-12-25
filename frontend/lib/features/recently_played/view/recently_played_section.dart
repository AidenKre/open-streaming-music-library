import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/features/recently_played/recently_played_viewmodel.dart';
import 'package:frontend/features/recently_played/view/played_items.dart';
import 'package:frontend/features/recently_played/view/played_line.dart';
import 'package:frontend/features/recently_played/view/played_list_status.dart';
import 'package:frontend/features/recently_played/view/recently_played_page.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/ui/common/card_face.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/pulled_up.dart';
import 'package:frontend/ui/design/section.dart';

/// 'Recently played' on a page of another feature: the heading with 'See all >'
/// and one line of the albums played last, as many as have room.
///
/// It is as wide as the room it is given and has no margins. A cover has no
/// play button; a press on it opens the album. On a layout that is not compact
/// a hovered album has Play next, + Queue and '...'.
///
/// On a wide layout a cover is 118 pixels wide and the next one begins 164
/// pixels after it, under a search 100 and 144 pixels. On a narrower one the
/// covers fill the room: two, or as many more as leave each 150 pixels.
///
/// While there is no album, a line under the heading says that they load, that
/// there are none, or that they could not be read, there with 'Try again'.
/// 'See all >' is only there with albums. When the albums could not be renewed,
/// that line stands above the covers, which stay.
///
/// The page around it hands over its Downloaded filter with
/// `RecentlyPlayedCommands.setDownloadedOnly`, and shows the line of the sync.
/// The key of a cover is that of `RecentlyPlayedPage.rowKey`.
class RecentlyPlayedSection extends ConsumerWidget {
  const RecentlyPlayedSection({super.key, required this.place});

  final RecentlyPlayedSectionPlace place;

  /// The first cover begins so far from the left edge.
  static const _left = 4.0;
  static const _leftOnWide = 2.0;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(recentlyPlayedStateProvider(place));
    final commands = ref.watch(recentlyPlayedCommandsProvider(place));
    final list = state.lists.single;
    final hasRows = list.status is ReadyStatus;
    final hasFailedUpdate = hasRows && list.moreStatus is ErrorStatus;
    return Column(
      mainAxisSize: .min,
      crossAxisAlignment: .stretch,
      children: [
        Section(
          'Recently played',
          heading: .display,
          seeAll: hasRows
              ? (
                  spokenLabel: 'See all recently played',
                  onTap: () => commands.pressSeeAll(list.kind),
                )
              : null,
          ruled: false,
        ),
        if (!hasRows || hasFailedUpdate)
          PlayedListStatus(
            hasFailedUpdate ? list.moreStatus : list.status,
            onTryAgain: commands.retry,
          ),
        if (hasRows)
          _covers(list, state, commands, isBelowHeading: !hasFailedUpdate),
      ],
    );
  }

  Widget _covers(
    PlayedList list,
    RecentlyPlayedState state,
    RecentlyPlayedCommands commands, {
    required bool isBelowHeading,
  }) => OsmlLayoutBuilder(
    builder: (_, layout) => LayoutBuilder(
      builder: (_, room) {
        final isWide = layout.atLeast(.wide);
        final inset = CardFace.besideSquareCover(
          isWide: layout.atLeast(.medium),
        );
        final line = isWide
            ? _lineOnWide(room.maxWidth)
            : CoverLine.filling(
                room.maxWidth - 2 * _left,
                least: 150,
                // Two cards side by side do not overlap.
                gap: math.max(14, 2 * inset),
                fewest: 2,
              );
        return PulledUp(
          // The heading has empty room below it, as a card has above its cover.
          by: switch (isBelowHeading) {
            true => isWide ? 3 : 10,
            false => 0,
          },
          child: state.playedCovers(
            list,
            commands,
            line: line,
            inset: inset,
            left: isWide ? _leftOnWide : _left,
            keyOf: RecentlyPlayedPage.rowKey,
          ),
        );
      },
    ),
  );

  CoverLine _lineOnWide(double width) {
    final (:cover, :step) = switch (place) {
      RecentlyPlayedOnHome() => (cover: 118.0, step: 164.0),
      RecentlyPlayedUnderSearch() => (cover: 100.0, step: 144.0),
    };
    return CoverLine.fixed(width - _leftOnWide, cover: cover, step: step);
  }
}
