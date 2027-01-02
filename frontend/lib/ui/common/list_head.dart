import 'package:flutter/widgets.dart';
import 'package:frontend/ui/common/play_shuffle_row.dart';
import 'package:frontend/ui/common/sync_line.dart';
import 'package:frontend/ui/design/head_above_list.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/osml_theme.dart';

/// What stands above the rows of a page as a sliver: Play and Shuffle for all
/// of them, the line of the sync, and a [notice] below that.
///
/// The rows stay where they are when it changes while it is scrolled out of
/// sight.
class ListHead extends StatelessWidget {
  const ListHead({
    super.key,
    required this.playRow,
    required this.syncLine,
    this.notice,
  });

  /// Null while there is nothing it could stand for.
  final PlayShuffleRow? playRow;
  final SyncLineView syncLine;

  /// What else is to be said of the rows. Null for nothing.
  final Widget? notice;

  static const _side = 16.0;
  static const _sideOnWide = 40.0;

  /// Below Play and Shuffle.
  static const _belowPlay = 14.0;
  static const _belowPlayOnWide = 22.0;

  @override
  Widget build(BuildContext context) => HeadAboveList(
    child: OsmlLayoutBuilder(
      builder: (context, layout) => Padding(
        padding: EdgeInsets.symmetric(
          horizontal: layout.responsive(compact: _side, wide: _sideOnWide),
        ),
        child: Column(
          crossAxisAlignment: .stretch,
          children: [
            if (playRow case final playRow?)
              Padding(
                padding: EdgeInsets.only(
                  top: context.osml.space(.sm),
                  bottom: layout.responsive(
                    compact: _belowPlay,
                    wide: _belowPlayOnWide,
                  ),
                ),
                child: playRow,
              ),
            syncLine,
            ?notice,
          ],
        ),
      ),
    ),
  );
}
