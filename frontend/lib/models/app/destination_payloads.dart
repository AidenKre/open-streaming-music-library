import 'package:flutter/foundation.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/track_selection.dart';

// Every type here is value-equal: it is part of a destination's identity.

/// The Library tabs.
enum LibraryTab { artists, albums, singles, tracks }

/// What Library's pick mode is picking for.
enum PickPurpose { download, convert }

/// A kind of library item a section lists.
enum MediaKind { artists, albums, singles, tracks }

/// Which statistics ranking a "See all" page shows.
enum RankingKind { tracks, artists, albums }

/// The full list behind one section's "See all".
@immutable
sealed class SeeAllKind {
  const SeeAllKind(this.media);

  final MediaKind media;
}

final class RecentlyPlayedSeeAll extends SeeAllKind {
  const RecentlyPlayedSeeAll(super.media);

  @override
  bool operator ==(Object other) =>
      other is RecentlyPlayedSeeAll && other.media == media;

  @override
  int get hashCode => Object.hash(RecentlyPlayedSeeAll, media);
}

final class RecentlyAddedSeeAll extends SeeAllKind {
  const RecentlyAddedSeeAll(super.media);

  @override
  bool operator ==(Object other) =>
      other is RecentlyAddedSeeAll && other.media == media;

  @override
  int get hashCode => Object.hash(RecentlyAddedSeeAll, media);
}

final class SearchSeeAll extends SeeAllKind {
  const SearchSeeAll(super.media, {required this.query});

  final String query;

  @override
  bool operator ==(Object other) =>
      other is SearchSeeAll && other.media == media && other.query == query;

  @override
  int get hashCode => Object.hash(SearchSeeAll, media, query);
}

/// What the item menu was opened on.
@immutable
sealed class ItemMenuSubject {
  const ItemMenuSubject();

  LibraryScope get scope;
}

/// A track, album or artist row.
final class LibraryItemSubject extends ItemMenuSubject {
  const LibraryItemSubject(this.scope);

  @override
  final LibraryScope scope;

  @override
  bool operator ==(Object other) =>
      other is LibraryItemSubject && other.scope == scope;

  @override
  int get hashCode => Object.hash(LibraryItemSubject, scope);
}

/// A queue row. A track can be queued twice, so the entry id is part of it.
final class QueueEntrySubject extends ItemMenuSubject {
  const QueueEntrySubject({required this.entryId, required this.scope});

  final int entryId;

  @override
  final TrackScope scope;

  @override
  bool operator ==(Object other) =>
      other is QueueEntrySubject &&
      other.entryId == entryId &&
      other.scope == scope;

  @override
  int get hashCode => Object.hash(QueueEntrySubject, entryId, scope);
}

/// The tracks a deletion review is asked about, in selection order.
@immutable
final class DeletionRequest {
  DeletionRequest(
    List<SelectedTrack> tracks, {
    Map<String, List<String>> details = const {},
  }) : tracks = List.unmodifiable(tracks),
       details = Map.unmodifiable({
         for (final entry in details.entries)
           entry.key: List<String>.unmodifiable(entry.value),
       });

  final List<SelectedTrack> tracks;

  /// Extra lines that name a track, by uuid.
  final Map<String, List<String>> details;

  @override
  bool operator ==(Object other) =>
      other is DeletionRequest &&
      listEquals(other.tracks, tracks) &&
      other.details.length == details.length &&
      details.entries.every(
        (entry) =>
            other.details.containsKey(entry.key) &&
            listEquals(other.details[entry.key], entry.value),
      );

  @override
  int get hashCode => Object.hash(
    DeletionRequest,
    Object.hashAll(tracks),
    Object.hashAllUnordered([
      for (final entry in details.entries)
        Object.hash(entry.key, Object.hashAll(entry.value)),
    ]),
  );
}
