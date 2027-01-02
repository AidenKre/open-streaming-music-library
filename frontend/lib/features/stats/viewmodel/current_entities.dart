import 'package:frontend/models/listening_stats.dart';
import 'package:frontend/models/ui/album_ui.dart';
import 'package:frontend/models/ui/artist_ui.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/repositories/listening_stats_repository.dart';

/// The tracks, artists and albums among [entities] as the library has them,
/// again each time it changes.
Stream<CurrentStatsEntities> watchCurrentOf(
  ListeningStatsRepository repository,
  Iterable<Object> entities,
) => repository.watchCurrent(
  trackUuids: [for (final it in entities.whereType<TrackUI>()) it.uuidId],
  artistIds: [for (final it in entities.whereType<ArtistUI>()) it.id],
  albumIds: [for (final it in entities.whereType<AlbumUI>()) it.id],
);

/// [ranked] as the library has it in [current]; null once it has left. Until
/// the library has been asked, it is [ranked] itself.
T? currentOrRanked<T extends Object>(CurrentStatsEntities? current, T ranked) =>
    current == null ? ranked : current.currentOf(ranked) as T?;
