import 'package:flutter/widgets.dart';
import 'package:frontend/features/downloads/downloads_viewmodel.dart';
import 'package:frontend/models/byte_text.dart';
import 'package:frontend/models/count_text.dart';
import 'package:frontend/ui/common/cover.dart';
import 'package:frontend/ui/common/job_row.dart';
import 'package:frontend/ui/design/button.dart';

JobRow activeDownloadRow(
  ActiveDownloadRow row,
  DownloadsCommands commands, {
  required bool isCompact,
}) => JobRow(
  key: ValueKey(row.id),
  cover: Cover(row.coverArtId),
  title: row.title,
  details: _details(row, [
    ?_sizeSoFar(row),
    ?_forcedQuality(row),
  ], isCompact: isCompact),
  progress: (part: row.progress),
  buttons: [_cancel(() => commands.pressCancel(row.id))],
);

JobRow queuedDownloadRow(
  QueuedDownloadRow row,
  DownloadsCommands commands, {
  required bool isCompact,
}) => switch (row) {
  QueuedTrackRow() => JobRow(
    key: ValueKey(row.id),
    cover: Cover(row.coverArtId),
    title: row.title,
    details: _details(row, [
      ?_size(row.expectedBytes),
      ?_forcedQuality(row),
    ], isCompact: isCompact),
    buttons: [_cancel(() => commands.pressCancel(row.id))],
  ),
  QueuedAlbumRow(:final albumId, :final queuedCount, :final trackCount) =>
    JobRow(
      key: ValueKey(albumId),
      cover: Cover(row.coverArtId),
      title: row.title,
      details: [
        'Album',
        if (trackCount == null)
          countText(queuedCount, '1 track', 'tracks')
        else
          '${formatCount(queuedCount)} of '
              '${countText(trackCount, '1 track', 'tracks')}',
        ?_size(row.expectedBytes),
      ],
      buttons: [_cancel(() => commands.pressCancelAlbum(albumId))],
    ),
};

JobRow finishedDownloadRow(
  FinishedDownloadRow row,
  DownloadsCommands commands, {
  required bool isCompact,
}) => switch (row) {
  SavedDownloadRow(:final bytes) => JobRow(
    key: ValueKey(row.id),
    cover: Cover(row.coverArtId),
    title: row.title,
    details: _details(row, [
      formatBytesBriefly(bytes),
      _forcedQuality(row) ?? row.quality,
    ], isCompact: isCompact),
    status: .done,
  ),
  FailedDownloadRow(:final message, :final offersTryAgain) => JobRow(
    key: ValueKey(row.id),
    cover: Cover(row.coverArtId),
    title: row.title,
    details: [message],
    status: .failed,
    buttons: [
      if (offersTryAgain)
        Button(
          label: 'Try again',
          kind: .primary,
          size: .low,
          onTap: () => commands.pressTryAgain(row.id),
        ),
    ],
  ),
};

Button _cancel(VoidCallback onTap) =>
    Button(label: 'Cancel', size: .low, onTap: onTap);

/// The artist and the [facts] of the file. A compact row has the artist last,
/// where it goes on in the next line.
List<String> _details(
  DownloadJobRow row,
  List<String> facts, {
  required bool isCompact,
}) => isCompact ? [...facts, ?row.artist] : [?row.artist, ...facts];

String? _size(int? bytes) => bytes == null ? null : formatBytesBriefly(bytes);

/// '3.4 MB of 5.6 MB', or the whole alone until some of it has come.
String? _sizeSoFar(ActiveDownloadRow row) {
  final ActiveDownloadRow(:progress, :expectedBytes) = row;
  if (progress == null || expectedBytes == null) return _size(expectedBytes);
  final come = formatBytesBriefly((expectedBytes * progress).round());
  return '$come of ${formatBytesBriefly(expectedBytes)}';
}

/// The quality with the reason why it is not the original; null where the
/// original plays here or was not asked for.
String? _forcedQuality(DownloadJobRow row) => switch (row.unplayableCodec) {
  null => null,
  final codec => '${row.quality} (this device can’t play $codec)',
};
