import 'package:frontend/models/ui/album_ui.dart';
import 'package:frontend/models/ui/artist_ui.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/repositories/recently_played_repository.dart';

/// `type:id` of each hydrated entity, read from the entity itself.
String keyOf(ResolvedRecent r) => switch (r.entity) {
  TrackUI(:final uuidId) => 'track:$uuidId',
  AlbumUI(:final id) => 'album:$id',
  ArtistUI(:final id) => 'artist:$id',
  _ => 'unexpected:${r.entity.runtimeType}',
};
