import 'package:flutter/widgets.dart';
import 'package:frontend/features/downloads/downloads_viewmodel.dart';
import 'package:frontend/models/byte_text.dart';
import 'package:frontend/models/count_text.dart';
import 'package:frontend/ui/common/cover.dart';
import 'package:frontend/ui/common/job_row.dart';
import 'package:frontend/ui/design/button.dart';

/// Names the quality only where it is not the [usualQuality], which the page
/// has under its title.
JobRow activeDownloadRow(
  ActiveDownloadRow row,
  DownloadsCommands commands, {
  required String usualQuality,
  required bool isCompact,
}) => JobRow(
  key: ValueKey(row.id),
  cover: Cover(row.coverArtId),
  title: row.title,
  details: _details(row, [
    ?_sizeSoFar(row),
    ?_unusualQuality(row.quality, row.unplayableCodec, usualQuality),
  ], isCompact: isCompact),
  progress: (part: row.progress),
  buttons: [_cancel(() => commands.pressCancel(row.id))],
);

/// Names the quality as [activeDownloadRow] does.
JobRow queuedDownloadRow(
  QueuedDownloadRow row,
  DownloadsCommands commands, {
  required String usualQuality,
  required bool isCompact,
}) => switch (row) {
  QueuedTrackRow() => JobRow(
    key: ValueKey(row.id),
    cover: Cover(row.coverArtId),
    title: row.title,
    details: _details(row, [
      ?_size(row.expectedBytes),
      ?_unusualQuality(row.quality, row.unplayableCodec, usualQuality),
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
        ?_unusualQuality(row.quality, row.unplayableCodec, usualQuality),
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
      _qualityWithReason(row.quality, row.unplayableCodec)!,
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

/// Null for the [usual] quality, unless a [codec] that does not play here is
/// the reason for it.
String? _unusualQuality(String? quality, String? codec, String usual) =>
    codec == null && quality == usual
    ? null
    : _qualityWithReason(quality, codec);

/// The [quality], if there is one to name, with the [codec] that is the reason
/// why it is not the original.
String? _qualityWithReason(String? quality, String? codec) {
  if (codec == null) return quality;
  final reason = 'this device can’t play $codec';
  return quality == null ? reason : '$quality ($reason)';
}
