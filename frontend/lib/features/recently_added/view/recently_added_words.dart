import 'package:frontend/features/recently_added/recently_added_viewmodel.dart';
import 'package:frontend/models/facts_text.dart';
import 'package:frontend/models/library_sort.dart';
import 'package:frontend/models/media_kind.dart';

/// What the page says of the shown list.
extension RecentlyAddedWords on RecentlyAddedState {
  /// Null on All.
  MediaKind? get tab => switch (content) {
    RecentlyAddedOverview() => null,
    RecentlyAddedList(:final kind) => kind,
  };

  /// '23 albums · newest first', below the title. A number that is not known is
  /// left out.
  String get line {
    final kind = tab ?? MediaKind.albums;
    return joinKnownFacts([
      if (count case final count?) kind.countLine(count),
      switch (content) {
        RecentlyAddedOverview() => _orderText(.dateAdded, kind),
        RecentlyAddedList(:final sort) => _orderText(sort, kind),
      },
    ])!;
  }
}

String? _orderText(LibrarySort sort, MediaKind kind) => switch (sort) {
  .dateAdded => 'newest first',
  .title => kind == MediaKind.artists ? 'by name' : 'by title',
  .artist => 'by artist',
  .year => 'oldest first',
  // No tab offers these.
  .recentlyPlayed || .album || .bestMatch => null,
};
