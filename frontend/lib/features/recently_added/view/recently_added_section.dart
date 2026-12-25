import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/features/recently_added/recently_added_viewmodel.dart';
import 'package:frontend/features/recently_added/view/recently_added_items.dart';
import 'package:frontend/features/recently_added/view/recently_added_page.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/models/ui/library_row.dart';
import 'package:frontend/ui/common/status_line.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/section.dart';
import 'package:frontend/ui/design/shimmer.dart';

/// The last tracks that were added, as a section of Home, for a narrow column:
/// four at most, each with its artist and how long ago it came. A later read
/// that failed is said below them. With no music in the library it takes no
/// room.
class RecentlyAddedSection extends ConsumerWidget {
  const RecentlyAddedSection({super.key, required this.onSeeAll});

  final VoidCallback onSeeAll;

  static const _most = 4;

  /// From the start of one row to the next.
  static const _rowHeight = 52.0;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(recentlyAddedSectionStateProvider);
    final commands = ref.watch(recentlyAddedSectionCommandsProvider);
    final rows = switch (state.status) {
      ReadyStatus() => _tracks(state, commands),
      LoadingStatus() => [
        for (var seed = 0; seed < _most; seed++)
          SizedBox(
            height: _rowHeight,
            child: RowShimmer(seed: seed),
          ),
      ],
      final ErrorStatus failure => [_failed(failure, commands)],
      EmptyStatus(:final message?) => [
        Text(
          message,
          style: context.osml
              .type(.body)
              .copyWith(color: context.osml.color(.textMuted)),
        ),
      ],
      EmptyStatus() => null,
    };
    if (rows == null) return const SizedBox.shrink();
    return Column(
      mainAxisSize: .min,
      crossAxisAlignment: .stretch,
      children: [
        Section(
          'Recently added',
          seeAll: (spokenLabel: 'See all recently added', onTap: onSeeAll),
        ),
        ...rows,
      ],
    );
  }

  StatusLine _failed(ErrorStatus failure, RecentlyAddedCommands commands) =>
      StatusLine.failed(
        failure.message,
        action: failure.canRetry
            ? (label: 'Try again', onTap: commands.retry)
            : null,
      );

  List<Widget> _tracks(
    RecentlyAddedState state,
    RecentlyAddedCommands commands,
  ) {
    final RecentlyAddedList(:rows) = state.content as RecentlyAddedList;
    final items = RecentlyAddedItems(state, commands, isWide: false);
    return [
      for (final added in rows.take(_most))
        if (added.row case final LibraryTrackRow track)
          KeyedSubtree(
            key: RecentlyAddedPage.rowKey(MediaKind.tracks, track.id),
            child: items.trackRow(
              MediaKind.tracks,
              RecentlyAddedRow(track, when: added.when),
              isRuled: false,
              hasMore: false,
            ),
          ),
      if (state.moreStatus case final ErrorStatus failure)
        _failed(failure, commands),
    ];
  }
}
