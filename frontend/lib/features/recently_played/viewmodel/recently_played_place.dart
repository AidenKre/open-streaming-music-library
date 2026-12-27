import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/destination_payloads.dart';
import 'package:frontend/models/app/value_equal.dart';
import 'package:frontend/models/media_kind.dart';

/// Where lists of what was played stand. Each place has its own snapshots,
/// rows and filter.
sealed class RecentlyPlayedPlace extends ValueEqual {
  const RecentlyPlayedPlace();

  /// The kinds it lists, from the top.
  List<MediaKind> get kinds;
}

/// A section on a page of something else, which hands it the filter. It lists
/// albums.
sealed class RecentlyPlayedSectionPlace extends RecentlyPlayedPlace {
  const RecentlyPlayedSectionPlace();

  @override
  List<MediaKind> get kinds => const [MediaKind.albums];

  @override
  List<Object?> get fields => const [];
}

/// The section of Home. Its lists live as long as the session.
final class RecentlyPlayedOnHome extends RecentlyPlayedSectionPlace {
  const RecentlyPlayedOnHome();
}

/// The section under a search without a result. Its lists live as long as it
/// is shown.
final class RecentlyPlayedUnderSearch extends RecentlyPlayedSectionPlace {
  const RecentlyPlayedUnderSearch();
}

/// A page of its own, with its own filter. Its lists live as long as it is
/// open on some tab.
sealed class RecentlyPlayedPagePlace extends RecentlyPlayedPlace {
  const RecentlyPlayedPagePlace({required this.downloadedOnly});

  /// Where its Downloaded filter starts.
  final bool downloadedOnly;

  /// What opens it.
  Destination get destination;
}

/// The page with a short section of every kind.
final class RecentlyPlayedOverview extends RecentlyPlayedPagePlace {
  const RecentlyPlayedOverview({super.downloadedOnly = false});

  /// How many rows the section of [kind] has at most.
  static int sectionLength(MediaKind kind) => switch (kind) {
    MediaKind.artists || MediaKind.albums || MediaKind.singles => 5,
    MediaKind.tracks => 8,
  };

  @override
  List<MediaKind> get kinds => MediaKind.values;

  @override
  OpenRecentlyPlayed get destination =>
      OpenRecentlyPlayed(downloadedOnly: downloadedOnly);

  @override
  List<Object?> get fields => [downloadedOnly];
}

/// The page with everything played of one [kind].
final class RecentlyPlayedFullList extends RecentlyPlayedPagePlace {
  const RecentlyPlayedFullList(this.kind, {super.downloadedOnly = false});

  final MediaKind kind;

  @override
  List<MediaKind> get kinds => [kind];

  @override
  OpenSeeAll get destination =>
      OpenSeeAll(RecentlyPlayedSeeAll(kind), downloadedOnly: downloadedOnly);

  @override
  List<Object?> get fields => [kind, downloadedOnly];
}
