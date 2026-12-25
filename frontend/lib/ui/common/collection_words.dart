import 'package:frontend/models/ui/collection_download.dart';

import 'cover.dart' show CoverShape;
import 'row_words.dart';

/// What a row or a card stands for.
enum ItemKind {
  track('Track', CoverShape.square),
  album('Album', CoverShape.square),
  artist('Artist', CoverShape.round);

  const ItemKind(this.spoken, this.coverShape);

  /// What a screen reader calls it.
  final String spoken;
  final CoverShape coverShape;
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
