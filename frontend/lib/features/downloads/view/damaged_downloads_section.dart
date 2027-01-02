import 'package:flutter/widgets.dart';
import 'package:frontend/features/downloads/downloads_viewmodel.dart';
import 'package:frontend/features/downloads/view/downloads_measures.dart';
import 'package:frontend/features/downloads/view/redownload_row.dart';
import 'package:frontend/features/downloads/view/text_beside_button.dart';
import 'package:frontend/models/count_text.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/keeps_focus_within.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/pulled_up.dart';
import 'package:frontend/ui/design/rows_with_kept_focus.dart';
import 'package:frontend/ui/design/section.dart';

/// The downloads whose file does not play, each with Re-download and Delete
/// file, below what happens to their tracks meanwhile and Re-download all. It
/// is one sliver.
class DamagedDownloadsSection extends StatelessWidget {
  const DamagedDownloadsSection(
    this.state,
    this.commands, {
    super.key,
    required this.measures,
  });

  /// With at least one damaged download.
  final DownloadsState state;
  final DownloadsCommands commands;
  final DownloadsMeasures measures;

  @override
  Widget build(BuildContext context) => SliverPadding(
    padding: EdgeInsets.only(left: measures.left, right: measures.right),
    sliver: KeepsFocusWithin(
      child: SliverMainAxisGroup(
        slivers: [
          SliverToBoxAdapter(
            child: PulledUp(
              by: measures.raisedHead,
              child: const Section('Damaged'),
            ),
          ),
          SliverToBoxAdapter(child: _aboutAll(context)),
          rowsWithKeptFocus(
            state.damaged,
            keyOf: (row) => ValueKey(row.id),
            rowOf: _rowOf,
          ),
        ],
      ),
    ),
  );

  Widget _aboutAll(BuildContext context) {
    final osml = context.osml;
    return Padding(
      padding: EdgeInsets.symmetric(
        vertical: osml.space(.xs),
        horizontal: measures.besideNotice,
      ),
      child: TextBesideButton(
        text: Text(
          _sentence,
          style: osml.type(.detail).copyWith(color: osml.color(.textMuted)),
        ),
        button: Button(
          label: 'Re-download all',
          size: .low,
          enabled: state.offersRedownloadAllDamaged,
          onTap: commands.pressRedownloadAllDamaged,
        ),
      ),
    );
  }

  String get _sentence {
    final count = state.damaged.length;
    final (what, they, stream, are, them) = count == 1
        ? (
            '1 download couldn’t be played (the file looks damaged)',
            'It',
            'streams',
            'is',
            'it',
          )
        : (
            '${formatCount(count)} downloads couldn’t be played '
                '(the files look damaged)',
            'They',
            'stream',
            'are',
            'them',
          );
    if (state.isOffline) {
      return '$what. $they $are skipped while offline. '
          'Re-download $them when you are back online.';
    }
    return state.isWaitingForServer
        ? '$what. $they $are skipped until the server answers. '
              'Re-download $them then.'
        : '$what. $they $stream until you re-download $them.';
  }

  Widget _rowOf(DamagedDownloadRow row) => redownloadRow(
    row,
    isRedownloading: row.isRedownloading,
    offersRedownload: row.offersRedownload,
    details: [?row.artist, ?row.album],
    onRedownload: () => commands.pressRedownloadDamaged(row.id),
    other: Button(
      label: 'Delete file',
      spokenLabel: 'Delete file ${row.title}',
      size: .low,
      onTap: () => commands.pressDeleteDamaged(row.id),
    ),
  );
}
