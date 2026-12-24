import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/library_scope.dart';

/// The page of album [id]. Not const: a canonical instance would equal itself
/// by identity.
OpenAlbum albumDestination(int id) =>
    OpenAlbum(AlbumScope(artistId: 1, albumId: id));
