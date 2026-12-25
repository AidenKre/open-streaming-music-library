import 'package:frontend/models/condition_texts.dart';
import 'package:frontend/models/duration_text.dart';
import 'package:frontend/models/facts_text.dart';
import 'package:frontend/models/ui/row_download.dart';
import 'package:frontend/ui/design/percent_text.dart';
import 'package:frontend/ui/design/sign.dart';

import 'row_words.dart';
import 'track_row.dart';

/// What a [TrackRow] says of its track. What is not known is left out.
extension TrackRowWords on TrackRow {
  /// Whether it is drawn as a row of a queue: the number in a narrow lane, a
  /// smaller cover, and the length beside both lines.
  bool get isInQueue => onRemove != null || (number != null && cover != null);

  String? get lengthText => switch (length) {
    null => null,
    final length => formatTrackTime(length),
  };

  /// The detail and the length, in the ink of 'Playing' while it plays, and in
  /// its weight too where they are [strongInPlay].
  List<RowWord> facts({required bool strongInPlay}) {
    const playing = RowWord.playing;
    return [
      for (final fact in [?detail, ?lengthText])
        isPlaying
            ? RowWord(
                fact,
                ink: playing.ink,
                weight: strongInPlay ? playing.weight : null,
              )
            : RowWord(fact),
    ];
  }

  /// How the track stands, as it is typed. A saved one is called [savedWord],
  /// with a tick before it where it [hasTick], and with its quality unless
  /// [isBrief]. Without [hasDownload] nothing is said of the download.
  List<RowWord> states({
    bool isBrief = false,
    bool hasTick = false,
    String savedWord = 'Saved',
    bool hasDownload = true,
  }) => _states(
    hasNext: !isInQueue,
    // 'Playing' stands in place of the mark of a saved track.
    hasDownload: hasDownload && !(isPlaying && download is DownloadSaved),
    isBrief: isBrief,
    savedWord: hasTick ? '${OsmlSign.ticked.characters} $savedWord' : savedWord,
  );

  List<RowWord> _states({
    bool hasNext = true,
    bool hasDownload = true,
    bool isBrief = false,
    String savedWord = 'Saved',
  }) => [
    if (hasNext && isNext && !isPlaying)
      const RowWord.state('Next', ink: .firstInk, isInCapitals: true),
    if (hasDownload) ?_downloadState(isBrief: isBrief, savedWord: savedWord),
    if (isConverting) const RowWord.state('Converting'),
    if (unsupportedCodec != null)
      const RowWord.state(unsupportedCodecLabel, ink: .error),
  ];

  RowWord? _downloadState({required bool isBrief, required String savedWord}) =>
      switch (download) {
        NotDownloaded() => null,
        DownloadWaiting() => const RowWord.state('Waiting'),
        DownloadRunning(:final progress) => RowWord.state(
          progress == null
              ? 'Downloading'
              : 'Downloading ${percentText(progress)}',
        ),
        DownloadSaved(:final quality) => RowWord.state(
          joinKnownFacts([savedWord, if (!isBrief) quality])!,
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
    if (isPlaying) RowWord.playing.text,
    for (final state in _states()) state.text,
    ?codecExplanation,
    if (!canPlay) spokenCannotPlay,
  ].join(', ');
}
