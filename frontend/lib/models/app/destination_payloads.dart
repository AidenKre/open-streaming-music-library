import 'package:frontend/models/app/value_equal.dart';
import 'package:frontend/models/lastfm_authorization_url.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/models/track_selection.dart';

/// What Library's pick mode is picking for.
enum PickPurpose { download, convert }

/// Which statistics ranking a "See all" page shows.
enum RankingKind { tracks, artists, albums }

/// The full list behind one section's "See all".
sealed class SeeAllKind extends ValueEqual {
  const SeeAllKind(this.media);

  final MediaKind media;

  @override
  List<Object?> get fields => [media];
}

final class RecentlyPlayedSeeAll extends SeeAllKind {
  const RecentlyPlayedSeeAll(super.media);
}

final class RecentlyAddedSeeAll extends SeeAllKind {
  const RecentlyAddedSeeAll(super.media);
}

final class SearchSeeAll extends SeeAllKind {
  const SearchSeeAll(super.media, {required this.query});

  final String query;

  @override
  List<Object?> get fields => [media, query];
}

/// What the item menu was opened on.
sealed class ItemMenuSubject extends ValueEqual {
  const ItemMenuSubject();

  LibraryScope get scope;

  /// The answer to a [TracksScope], which the item menu does not take.
  Never refusePickedList() =>
      throw ArgumentError.value(this, 'subject', 'a picked list has no menu');
}

/// A track, album or artist row.
final class LibraryItemSubject extends ItemMenuSubject {
  const LibraryItemSubject(this.scope);

  @override
  final LibraryScope scope;

  @override
  List<Object?> get fields => [scope];
}

/// A queue row. A track can be queued twice, so the entry id is part of it.
final class QueueEntrySubject extends ItemMenuSubject {
  const QueueEntrySubject({required this.entryId, required this.scope});

  final int entryId;

  @override
  final TrackScope scope;

  @override
  List<Object?> get fields => [entryId, scope];
}

/// The tracks a deletion review is asked about, in selection order.
final class DeletionRequest extends ValueEqual {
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
  List<Object?> get fields => [tracks, details];
}

/// A page of Last.fm, by what it is; the service that opens it knows the
/// address.
sealed class LastfmLink extends ValueEqual {
  const LastfmLink();

  @override
  List<Object?> get fields => const [];
}

/// Where "Scrobbling powered by Last.fm" leads.
final class LastfmCreditLink extends LastfmLink {
  const LastfmCreditLink();
}

final class LastfmTermsLink extends LastfmLink {
  const LastfmTermsLink();
}

final class LastfmPrivacyLink extends LastfmLink {
  const LastfmPrivacyLink();
}

/// One user's public profile.
final class LastfmProfileLink extends LastfmLink {
  const LastfmProfileLink(this.accountName);

  final String accountName;

  @override
  List<Object?> get fields => [accountName];
}

/// Where the user allows this app to scrobble for them.
final class LastfmAuthorizationLink extends LastfmLink {
  const LastfmAuthorizationLink(this.url);

  final LastfmAuthorizationUrl url;

  @override
  List<Object?> get fields => [url.uri];
}
