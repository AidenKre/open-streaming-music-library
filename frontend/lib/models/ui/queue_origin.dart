import 'package:frontend/models/app/value_equal.dart';
import 'package:frontend/models/ui/album_ui.dart';
import 'package:frontend/models/ui/artist_ui.dart';

/// The order that a queue plays its source in, as a person reads it after the
/// name of a [QueueOrigin].
String queueOrderName({required bool isShuffled}) =>
    isShuffled ? 'shuffled' : 'in order';

/// Where the tracks of a queue come from, as the library names it now.
sealed class QueueOrigin extends ValueEqual {
  const QueueOrigin();

  /// As a person reads it after "From".
  String get name;
}

final class AlbumOrigin extends QueueOrigin {
  const AlbumOrigin(this.album);

  final AlbumUI album;

  @override
  String get name => albumDetailTitle(album);

  @override
  List<Object?> get fields => [album];
}

final class ArtistOrigin extends QueueOrigin {
  const ArtistOrigin(this.artist);

  final ArtistUI artist;

  @override
  String get name => artist.name;

  @override
  List<Object?> get fields => [artist.id, artist.name];
}

/// Neither an album nor an artist, or one that has left the library.
final class LibraryOrigin extends QueueOrigin {
  const LibraryOrigin();

  @override
  String get name => 'your library';

  @override
  List<Object?> get fields => const [];
}
