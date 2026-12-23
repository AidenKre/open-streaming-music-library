import 'package:frontend/models/ui/collection_download.dart';

import 'row_words.dart';

/// How the download of an album or an artist is typed and spoken.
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

/// All that is known of an album or an artist, for a screen reader. [kind] is
/// what it is: 'Album'.
String spokenCollection({
  required String kind,
  required String name,
  required List<String> facts,
  required bool isPlaying,
  required CollectionDownload download,
  required bool canPlay,
}) => [
  kind,
  name,
  ...facts,
  if (isPlaying) RowWord.playing.text,
  ?download._spoken,
  if (!canPlay) spokenCannotPlay,
].join(', ');
