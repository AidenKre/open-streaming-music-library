import 'package:frontend/models/app/value_equal.dart';
import 'package:frontend/models/condition_texts.dart';
import 'package:frontend/models/queue_repeat_mode.dart';
import 'package:frontend/models/seekable_length.dart';
import 'package:frontend/models/ui/queue_origin.dart';

/// The player as every view of it draws it, but for the position.
final class PlayerState extends ValueEqual {
  const PlayerState({
    required this.track,
    required this.source,
    required this.addedByHand,
    required this.next,
    required this.nothingPlayingHint,
    required this.playing,
    required this.loading,
    required this.shuffleOn,
    required this.repeatMode,
    required this.volume,
    required this.visualizerRuns,
  });

  /// Null while nothing plays.
  final PlayerTrack? track;

  /// Where the current track comes from; null while it is not known, for one
  /// that is [addedByHand], and while nothing plays.
  final QueueOrigin? source;

  /// Whether the user added the current track to the queue; false while it is
  /// not known.
  final bool addedByHand;

  /// What Next plays; null when nothing follows, while it is not known and
  /// while nothing plays.
  final NextTrack? next;

  /// What to say under [nothingPlayingTitle]; null while a track plays or when
  /// there is nothing to say.
  final NothingPlayingHint? nothingPlayingHint;

  /// Whether the user wants sound, also while it still loads: what the play
  /// button shows.
  final bool playing;

  /// Whether the engine loads or buffers.
  final bool loading;

  final bool shuffleOn;
  final QueueRepeatMode repeatMode;

  /// Between 0 and 1.
  final double volume;

  final bool visualizerRuns;

  @override
  List<Object?> get fields => [
    track,
    source,
    addedByHand,
    next,
    nothingPlayingHint,
    playing,
    loading,
    shuffleOn,
    repeatMode,
    volume,
    visualizerRuns,
  ];
}

/// The track after the current one, named as [PlayerTrack] is.
typedef NextTrack = ({String title, String? artist});

/// The current track. What is not known of it is null.
final class PlayerTrack extends ValueEqual {
  const PlayerTrack({
    required this.title,
    required this.artist,
    required this.album,
    required this.coverArtId,
    required this.length,
    required this.unsupportedCodec,
    required this.canGoToAlbum,
    required this.canGoToArtist,
  });

  /// As a person reads it: a track without a title has its stand-in here.
  final String title;
  final String? artist;
  final String? album;

  /// Null when it has no cover.
  final int? coverArtId;
  final Duration? length;

  /// The sentence that says this device cannot decode the track; null when it
  /// can.
  final String? unsupportedCodec;

  /// Whether the library knows its album, and its artist, to open them.
  final bool canGoToAlbum;
  final bool canGoToArtist;

  /// False while the length is unknown or zero.
  bool get canSeek => isSeekableLength(length);

  @override
  List<Object?> get fields => [
    title,
    artist,
    album,
    coverArtId,
    length,
    unsupportedCodec,
    canGoToAlbum,
    canGoToArtist,
  ];
}

/// What the page of the player says of the current track besides [PlayerTrack].
/// What is not known is null, or left out.
final class PlayerFacts extends ValueEqual {
  const PlayerFacts({
    required this.format,
    required this.place,
    required this.album,
  });

  /// How it is heard: 'FLAC · 44.1 kHz', 'Downloaded copy · 192 kbps'.
  final String? format;

  /// 'Track 2 of 11'.
  final String? place;

  /// Its album's artist, year, number of tracks and length, each by itself.
  /// Empty while the album is not known.
  final List<String> album;

  @override
  List<Object?> get fields => [format, place, album];
}

/// What stands in the place of the title while nothing plays.
const nothingPlayingTitle = 'Nothing playing';

/// Why nothing plays, or what still can. The first that holds is shown.
enum NothingPlayingHint {
  /// Offline, with downloaded tracks.
  downloadsPlayOffline(
    'Offline: your downloaded music still plays',
    short: 'Downloaded music plays offline',
  ),

  /// No complete sync is done, and this device has no tracks.
  libraryNotSynced(
    libraryNotSyncedMessage,
    short: 'Your library has not synced yet',
  ),

  /// The library has no tracks, as far as a finished sync can tell.
  libraryEmpty(
    'The library is empty: upload music first',
    short: 'The library is empty',
  );

  const NothingPlayingHint(this.sentence, {required this.short});

  final String sentence;

  /// The sentence for a compact window.
  final String short;
}

/// Says that this device cannot decode [codec], named as the user reads it.
String unsupportedCodecSentence(String codec) =>
    'Unsupported codec: this device can\u2019t play $codec, '
    'so a transcoded copy plays';
