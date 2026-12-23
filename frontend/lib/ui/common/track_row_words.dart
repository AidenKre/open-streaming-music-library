import 'package:frontend/models/condition_texts.dart';
import 'package:frontend/models/duration_text.dart';
import 'package:frontend/models/facts_text.dart';
import 'package:frontend/models/ui/row_download.dart';
import 'package:frontend/ui/design/sign.dart';

import 'row_words.dart';
import 'track_row.dart';

/// What a [TrackRow] says of its track. What is not known is left out.
extension TrackRowWords on TrackRow {
  String? get lengthText => switch (length) {
    null => null,
    final length => formatTrackDuration(
      length.inMilliseconds / Duration.millisecondsPerSecond,
    ),
  };

  /// How the track stands. [isBrief] leaves out the quality of a saved one, and
  /// [hasTick] sets a tick before 'Saved'.
  List<RowWord> states({bool isBrief = false, bool hasTick = false}) => [
    if (isNext && !isPlaying)
      const RowWord.state('Next', ink: .firstInk, isInCapitals: true),
    ?_downloadState(isBrief: isBrief, hasTick: hasTick),
    if (isConverting) const RowWord.state('Converting'),
    if (unsupportedCodec != null)
      const RowWord.state(unsupportedCodecLabel, ink: .error),
  ];

  RowWord? _downloadState({required bool isBrief, required bool hasTick}) =>
      switch (download) {
        NotDownloaded() => null,
        DownloadWaiting() => const RowWord.state('Waiting'),
        DownloadRunning(:final progress) => RowWord.state(
          progress == null
              ? 'Downloading'
              : 'Downloading ${(progress * 100).round()}%',
        ),
        DownloadSaved(:final quality) => RowWord.state(
          joinKnownFacts([
            hasTick ? '${OsmlSign.ticked.characters} Saved' : 'Saved',
            if (!isBrief) quality,
          ])!,
        ),
        DownloadDamaged() => const RowWord.state('Damaged', ink: .error),
      };

  /// What pressing Download does, as it is typed and spoken.
  String get downloadLabel => switch (download) {
    DownloadDamaged() => 'Download again',
    NotDownloaded() ||
    DownloadWaiting() ||
    DownloadRunning() ||
    DownloadSaved() => 'Download',
  };

  /// Whether Download is offered. While the track plays, only for a damaged
  /// download, which stays damaged until it is replaced.
  bool get offersDownload =>
      onDownload != null &&
      tickBox == null &&
      download.canBeDownloaded &&
      (!isPlaying || download is DownloadDamaged);

  bool get hasActions => actions.isNotEmpty && tickBox == null;

  String? get codecExplanation => switch (unsupportedCodec) {
    null => null,
    final codec => unsupportedCodecExplanation(codec),
  };

  /// All of it, for a screen reader.
  String get spokenText => [
    ?number,
    title,
    ?artist,
    ?album,
    ?detail,
    ?lengthText,
    if (isPlaying) 'Playing',
    for (final state in states()) state.text,
    ?codecExplanation,
    if (!canPlay) 'Can’t play now',
  ].join(', ');
}
