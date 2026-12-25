import 'package:frontend/features/library/library_viewmodel.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/models/ui/artist_facts.dart';

/// What the page calls the lists of the library.
extension LibraryTabWords on MediaKind {
  /// 'Artists', on its tab.
  String get tabLabel => throw UnimplementedError();

  /// 'Search artists', in the search field.
  String get searchHint => throw UnimplementedError();

  /// '1,204 artists', '1 artist'.
  String countLine(int count) => throw UnimplementedError();
}

extension LibraryCountWords on LibraryState {
  /// '6 artists · 23 albums · 7 singles · 219 tracks', in the order of the
  /// tabs. A number that is not known is left out; null when none is known.
  String? get allCountsLine => throw UnimplementedError();

  /// '6 artists', of the shown tab. Null when it is not known.
  String? get shownCountLine => throw UnimplementedError();
}

/// What the page says of an artist, each line with at least one fact.
///
/// The length is rounded to the nearest minute, '202 min', and one below a
/// minute is 'Under 1 min'; it is left out when it is not known. An artist
/// without albums, or without singles, has no word of them.
extension ArtistFactWords on ArtistFacts {
  /// For a row: '5 albums · 7 singles' and '56 tracks · 202 min'.
  List<String> get rowLines => throw UnimplementedError();

  /// For a card: '5 albums · 7 singles · 56 tracks' and '202 min'.
  List<String> get cardLines => throw UnimplementedError();
}
