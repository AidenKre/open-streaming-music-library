import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/features/downloads/downloads_viewmodel.dart';
import 'package:frontend/models/byte_text.dart';
import 'package:frontend/ui/common/cover.dart';
import 'package:frontend/ui/common/job_row.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/sheet.dart';

/// The downloads whose track has changed on the server since, each with what
/// changed, Re-download and Dismiss, and both for all of them at the foot. It
/// follows the state while it is open, also down to the last one.
class ChangedDownloadsSheet extends ConsumerWidget {
  const ChangedDownloadsSheet({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(downloadsStateProvider);
    final commands = ref.watch(downloadsCommandsProvider);
    final osml = context.osml;
    return Sheet(
      name: 'Downloads changed on the server',
      width: .wide,
      buttons: [
        if (state.changed.isNotEmpty) ...[
          ConstrainedBox(
            constraints: const BoxConstraints(minWidth: 147),
            child: Button(
              label: 'Dismiss all',
              onTap: commands.pressDismissAllChanged,
            ),
          ),
          ConstrainedBox(
            constraints: const BoxConstraints(minWidth: 185),
            child: Button(
              label: 'Re-download all',
              kind: .primary,
              enabled: state.offersRedownloadAllChanged,
              onTap: commands.pressRedownloadAllChanged,
            ),
          ),
        ],
      ],
      child: state.changed.isEmpty
          ? Text(
              'Nothing to review',
              style: osml.type(.body).copyWith(color: osml.color(.textMuted)),
            )
          : OsmlLayoutBuilder(
              // On a phone the covers begin at the edge of the heading, and a
              // row has 2 pixels beside its cover.
              builder: (_, layout) => Transform.translate(
                offset: layout.responsive(
                  compact: const Offset(-2, 0),
                  medium: Offset.zero,
                ),
                child: Padding(
                  padding: EdgeInsets.only(
                    top: layout.responsive(compact: 10, medium: 0),
                    bottom: layout.responsive(compact: 48, medium: 31),
                  ),
                  child: Column(
                    crossAxisAlignment: .stretch,
                    children: [
                      for (final row in state.changed)
                        _rowOf(row, commands, isWide: layout.atLeast(.wide)),
                    ],
                  ),
                ),
              ),
            ),
    );
  }

  static JobRow _rowOf(
    ChangedDownloadRow row,
    DownloadsCommands commands, {
    required bool isWide,
  }) => JobRow(
    key: ValueKey(row.id),
    cover: Cover(row.coverArtId),
    title: row.title,
    details: [
      if (row.isRedownloading) 'Re-downloading…',
      _sentenceOf(row, isWide: isWide),
    ],
    buttons: [
      if (!row.isRedownloading)
        Button(
          label: 'Re-download',
          size: .low,
          enabled: row.offersRedownload,
          onTap: () => commands.pressRedownloadChanged(row.id),
        ),
      Button(
        label: 'Dismiss',
        size: .low,
        onTap: () => commands.pressDismissChanged(row.id),
      ),
    ],
  );
}

/// 'The server changed the audio. Yours: AAC, 192 kbps, 5.2 MB. Now: FLAC, 960
/// kbps', without what is not known.
String _sentenceOf(ChangedDownloadRow row, {required bool isWide}) {
  final change = row.audioChange;
  final whatChanged = switch ((change, isWide)) {
    (null, true) => 'Tags or artwork changed',
    (null, false) => 'The server changed the tags or artwork',
    (_, true) => 'Server changed the audio',
    (_, false) => 'The server changed the audio',
  };
  final here = [
    ?change?.downloadedCodec,
    if (change?.downloadedKbps case final kbps?) '$kbps kbps',
    if (change?.downloadedBytes case final bytes?) formatBytesBriefly(bytes),
  ];
  final onServer = [
    ?change?.serverCodec,
    if (change?.serverKbps case final kbps?) '$kbps kbps',
  ];
  final yours = here.isEmpty ? row.quality : here.join(', ');
  final facts = [
    if (yours != null) 'Yours: $yours',
    if (onServer.isNotEmpty) 'Now: ${onServer.join(', ')}',
  ];
  return facts.isEmpty ? '$whatChanged.' : [whatChanged, ...facts].join('. ');
}
