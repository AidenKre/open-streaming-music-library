import 'package:frontend/models/item_kind.dart';
import 'package:frontend/models/ui/collection_download.dart';
import 'package:frontend/models/ui/row_download.dart';

import 'cover.dart' show CoverShape;
import 'row_words.dart';

/// How a row or a card stands for its kind of item.
extension ItemKindLook on ItemKind {
  /// What a screen reader calls it.
  String get spoken => switch (this) {
    ItemKind.track => 'Track',
    ItemKind.album => 'Album',
    ItemKind.artist => 'Artist',
  };

  CoverShape get coverShape => switch (this) {
    ItemKind.track || ItemKind.album => CoverShape.square,
    ItemKind.artist => CoverShape.round,
  };
}

extension TrackDownloadOnCard on RowDownload {
  /// The download of a single track as a card shows it: no more than that it is
  /// under way.
  CollectionDownload get onCard => switch (this) {
    NotDownloaded() || DownloadDamaged() => const CollectionNotDownloaded(),
    DownloadWaiting() ||
    DownloadRunning() => const CollectionDownloading(counts: null),
    DownloadSaved() => const CollectionDownloaded(),
  };
}

/// How the download of an album or an artist, or of a single track on a card,
/// is typed and spoken. Such a track is downloading with unknown counts.
extension CollectionDownloadWords on CollectionDownload {
  /// Null where there is nothing to say.
  RowWord? stateOn({required bool isWide}) => switch (this) {
    CollectionNotDownloaded() => null,
    CollectionDownloading(counts: null) => const RowWord.state('Downloading'),
    CollectionDownloading(counts: (:final saved, :final total)) =>
      RowWord.state('$saved/$total'),
    CollectionDownloaded() => RowWord.state(isWide ? 'Downloaded' : 'Saved'),
  };

  String? get _spoken => switch (this) {
    CollectionNotDownloaded() => null,
    CollectionDownloading(counts: null) => 'Downloading',
    CollectionDownloading(counts: (:final saved, :final total)) =>
      'Downloading, $saved of $total',
    CollectionDownloaded() => 'Downloaded',
  };
}

/// All that is known of a track, an album or an artist, for a screen reader:
/// 'Album, White Room, Mira Velde'.
String spokenCollection({
  required ItemKind kind,
  required String name,
  required List<String> facts,
  required bool isPlaying,
  required CollectionDownload download,
  required bool canPlay,
}) => [
  kind.spoken,
  name,
  ...facts,
  if (isPlaying) RowWord.playing.text,
  ?download._spoken,
  if (!canPlay) spokenCannotPlay,
].join(', ');
