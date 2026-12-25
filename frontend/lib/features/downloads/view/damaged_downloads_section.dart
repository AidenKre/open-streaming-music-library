import 'package:flutter/widgets.dart';
import 'package:frontend/features/downloads/downloads_viewmodel.dart';
import 'package:frontend/features/downloads/view/downloads_measures.dart';
import 'package:frontend/features/downloads/view/text_beside_button.dart';
import 'package:frontend/models/count_text.dart';
import 'package:frontend/ui/common/cover.dart';
import 'package:frontend/ui/common/job_row.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/pulled_up.dart';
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
    sliver: SliverMainAxisGroup(
      slivers: [
        SliverToBoxAdapter(
          child: PulledUp(
            by: measures.raisedHead,
            child: const Section('Damaged'),
          ),
        ),
        SliverToBoxAdapter(child: _aboutAll(context)),
        SliverList.builder(
          itemCount: state.damaged.length,
          itemBuilder: (_, index) => _rowOf(state.damaged[index]),
        ),
      ],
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
    return state.isOffline
        ? '$what. $they $are skipped while offline. '
              'Re-download $them when you are back online.'
        : '$what. $they $stream until you re-download $them.';
  }

  JobRow _rowOf(DamagedDownloadRow row) => JobRow(
    key: ValueKey(row.id),
    cover: Cover(row.coverArtId),
    title: row.title,
    details: [
      if (row.isRedownloading) 'Re-downloading…',
      ?row.artist,
      ?row.album,
    ],
    buttons: [
      if (!row.isRedownloading)
        Button(
          label: 'Re-download',
          size: .low,
          enabled: row.offersRedownload,
          onTap: () => commands.pressRedownloadDamaged(row.id),
        ),
      Button(
        label: 'Delete file',
        size: .low,
        onTap: () => commands.pressDeleteDamaged(row.id),
      ),
    ],
  );
}
