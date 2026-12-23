import 'package:frontend/models/ui/album_ui.dart';
import 'package:frontend/models/ui/artist_ui.dart';
import 'package:frontend/models/ui/track_ui.dart';

/// The library that the approved drawings of the app show, so that a picture of
/// a page can be laid beside its drawing.
final sampleLibrary = SampleLibrary._();

/// Every name, year, length and number is as drawn, and the same each time. The
/// ids are made up.
///
/// The tracks are FLAC files of 16 bit and 44.1 kHz. Some are on the device, in
/// AAC at 192 kbps, so that most albums are there in part.
final class SampleLibrary {
  SampleLibrary._();

  /// The Last.fm account of the listener.
  static const lastfmAccount = 'mira_listens';

  /// The 6 artists, in the order of the drawing.
  List<ArtistUI> get artists => throw UnimplementedError();

  /// The 23 albums, in the order of the drawing. The singles are in none.
  List<AlbumUI> get albums => throw UnimplementedError();

  /// The tracks of [album], one of [albums], in its order.
  List<TrackUI> tracksOf(AlbumUI album) => throw UnimplementedError();

  /// The 7 singles, all by the first artist, the oldest first. Each has a year
  /// and no [TrackUI.album]; none is on the device.
  List<TrackUI> get singles => throw UnimplementedError();

  /// All 219 tracks: the 212 of [albums], one album after the other, and then
  /// [singles].
  List<TrackUI> get tracks => throw UnimplementedError();

  /// The track that plays: 'Night Drive', of the album 'Salt and Signal', which
  /// was started shuffled.
  TrackUI get playing => throw UnimplementedError();

  /// The 7 tracks that follow [playing]: 5 that the listener added, then 2 of
  /// the album.
  List<TrackUI> get queue => throw UnimplementedError();
}
