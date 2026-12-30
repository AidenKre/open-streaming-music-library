import 'package:frontend/models/ui/library_row.dart';

extension LibraryRowName on LibraryRow {
  /// What the row is called.
  String get name => switch (this) {
    LibraryArtistRow(:final name) => name,
    LibraryAlbumRow(:final title) || LibraryTrackRow(:final title) => title,
  };
}
