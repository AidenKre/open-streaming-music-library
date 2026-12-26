import 'package:frontend/models/list_query.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/repositories/browse_repository.dart';

/// The rows of the list of [query], of any kind: artist and album ids, or
/// track uuids.
Stream<List<Object>> watchRowKeys(
  BrowseRepository repo,
  ListQuery query, {
  int? limit,
  int offset = 0,
}) => switch (query.kind) {
  MediaKind.artists =>
    repo
        .watchArtistRows(query, limit: limit, offset: offset)
        .map((rows) => [for (final artist in rows) artist.id]),
  MediaKind.albums =>
    repo
        .watchAlbumRows(query, limit: limit, offset: offset)
        .map((rows) => [for (final album in rows) album.id]),
  MediaKind.singles || MediaKind.tracks =>
    repo
        .watchTrackRows(query, limit: limit, offset: offset)
        .map((rows) => [for (final track in rows) track.uuidId]),
};
