import 'package:frontend/models/app/value_equal.dart';
import 'package:frontend/models/library_scope.dart';

/// An album that a merge gives another name, because the other artist has an
/// album of the same name.
final class RenamedAlbum extends ValueEqual {
  const RenamedAlbum({
    required this.albumId,
    required this.oldName,
    required this.newName,
  });

  final int albumId;
  final String oldName;
  final String newName;

  @override
  List<Object?> get fields => [albumId, oldName, newName];
}

/// What happens when an artist gets the name of another one, as this device's
/// library has it. The server decides on its own library, which can be newer.
final class ArtistMergePreview extends ValueEqual {
  ArtistMergePreview({
    required this.into,
    required this.intoName,
    required this.changedTracks,
    required this.movedAlbums,
    required this.movedSingles,
    required this.tracksAfterwards,
    required List<RenamedAlbum> renamedAlbums,
  }) : renamedAlbums = List.unmodifiable(renamedAlbums);

  /// The artist who has the name already, and that name as it is spelled.
  final ArtistScope into;
  final String intoName;

  /// The tracks with the old name as Artist or Album artist, also those listed
  /// under a third artist.
  final int changedTracks;

  /// The albums and singles of the renamed artist.
  final int movedAlbums;
  final int movedSingles;

  /// How many tracks are listed under [into] after the merge.
  final int tracksAfterwards;

  /// In the order of their ids.
  final List<RenamedAlbum> renamedAlbums;

  @override
  List<Object?> get fields => [
    into,
    intoName,
    changedTracks,
    movedAlbums,
    movedSingles,
    tracksAfterwards,
    renamedAlbums,
  ];
}
