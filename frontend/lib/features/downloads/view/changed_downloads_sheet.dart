import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/features/downloads/downloads_viewmodel.dart';
import 'package:frontend/features/downloads/view/redownload_row.dart';
import 'package:frontend/models/byte_text.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/keeps_focus_within.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/rows_with_kept_focus.dart';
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
    return KeepsFocusWithin(
      child: state.changed.isEmpty
          ? _emptySheet(context)
          : _sheetOf(state, commands),
    );
  }

  static Widget _emptySheet(BuildContext context) {
    final osml = context.osml;
    return Sheet(
      name: _name,
      width: .wide,
      child: Text(
        'Nothing to review',
        style: osml.type(.body).copyWith(color: osml.color(.textMuted)),
      ),
    );
  }

  static Widget _sheetOf(DownloadsState state, DownloadsCommands commands) =>
      OsmlLayoutBuilder(
        builder: (_, layout) => Sheet.sliver(
          name: _name,
          width: .wide,
          buttons: [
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
          aboveButtons: layout.responsive(compact: 48, medium: 31),
          sliver: _list(state.changed, commands, layout),
        ),
      );

  /// 'on the server' stays on one line.
  static const _name = 'Downloads changed on\u00A0the\u00A0server';

  static Widget _list(
    List<ChangedDownloadRow> rows,
    DownloadsCommands commands,
    OsmlLayout layout,
  ) => SliverPadding(
    padding: EdgeInsets.only(top: layout.responsive(compact: 10, medium: 0)),
    sliver: rowsWithKeptFocus(
      rows,
      keyOf: (row) => ValueKey(row.id),
      // On a phone the covers begin at the edge of the heading, and a row has
      // 2 pixels beside its cover.
      rowOf: (row) => Transform.translate(
        offset: layout.responsive(
          compact: const Offset(-2, 0),
          medium: Offset.zero,
        ),
        child: _rowOf(row, commands, isWide: layout.atLeast(.wide)),
      ),
    ),
  );

  static Widget _rowOf(
    ChangedDownloadRow row,
    DownloadsCommands commands, {
    required bool isWide,
  }) => redownloadRow(
    row,
    isRedownloading: row.isRedownloading,
    offersRedownload: row.offersRedownload,
    details: [_sentenceOf(row, isWide: isWide)],
    onRedownload: () => commands.pressRedownloadChanged(row.id),
    other: Button(
      label: 'Dismiss',
      spokenLabel: 'Dismiss ${row.title}',
      size: .low,
      onTap: () => commands.pressDismissChanged(row.id),
    ),
  );
}

/// 'The server changed the audio. Yours: AAC, 192 kbps, 5.2 MB. Now: FLAC, 960
/// kbps', without what is not known.
String _sentenceOf(ChangedDownloadRow row, {required bool isWide}) {
  final whatChanged = switch ((row.change, isWide)) {
    (UnknownChange(), _) => 'The track changed on the server',
    (TagsOrArtworkChange(), true) => 'Tags or artwork changed',
    (TagsOrArtworkChange(), false) => 'The server changed the tags or artwork',
    (AudioChange(), true) => 'Server changed the audio',
    (AudioChange(), false) => 'The server changed the audio',
  };
  final (yours, onServer) = switch (row.change) {
    AudioChange(
      :final downloadedCodec,
      :final downloadedKbps,
      :final downloadedBytes,
      :final serverCodec,
      :final serverKbps,
    ) =>
      (
        [
          downloadedCodec,
          if (downloadedKbps != null) '$downloadedKbps kbps',
          if (downloadedBytes != null) formatBytesBriefly(downloadedBytes),
        ].join(', '),
        [serverCodec, if (serverKbps != null) '$serverKbps kbps'].join(', '),
      ),
    UnknownChange() || TagsOrArtworkChange() => (row.quality, null),
  };
  final facts = [
    if (yours != null) 'Yours: $yours',
    if (onServer != null) 'Now: $onServer',
  ];
  return facts.isEmpty ? '$whatChanged.' : [whatChanged, ...facts].join('. ');
}
