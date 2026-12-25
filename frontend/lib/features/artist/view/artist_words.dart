import 'package:frontend/features/artist/artist_viewmodel.dart';

/// What the page says of an artist. A fact that is not known is left out.
extension ArtistWords on ArtistHeader {
  /// '5 albums', '7 singles', '56 tracks', '202 min'.
  List<String> get totals => throw UnimplementedError();

  /// What stands under the title of the full [list], with its order at the end.
  String? lineOf(ArtistFullList list, {required bool isWide}) =>
      throw UnimplementedError();
}
