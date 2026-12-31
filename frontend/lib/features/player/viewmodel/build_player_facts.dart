import 'package:frontend/models/ui/album_summary.dart';
import 'package:frontend/models/ui/track_ui.dart';

/// The format in which [track] is heard from [address], a file or a stream;
/// null while nothing of it is known.
String? heardFormat(TrackUI track, Uri? address) => throw UnimplementedError();

/// 'Track 2 of 11', by the number that [track] has on its album. Null while one
/// of the two numbers is not known, and where they do not belong together.
String? placeInAlbum(TrackUI track, AlbumSummary? summary) =>
    throw UnimplementedError();

/// The artist, the year, the number of tracks and the length of an album, those
/// that are known.
List<String> factsOfAlbum(AlbumSummary? summary) => throw UnimplementedError();
