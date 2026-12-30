import 'package:frontend/models/app/navigation.dart';
import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/playback_availability.dart';
import 'package:frontend/models/ui/album_summary.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/playback/codec_support.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/services/browse/paged_window.dart';
import 'package:frontend/services/download_providers.dart';
import 'package:frontend/services/library_sync_status.dart';
import 'package:frontend/services/track_marks.dart';
import 'package:riverpod/riverpod.dart';

/// What the app knows now of an album and of what its page shows beside it.
typedef AlbumReading = ({
  String tabName,
  SyncLine syncLine,
  bool isOffline,

  AsyncValue<AlbumSummary?> summary,

  /// Whether the album was looked up and the library does not have it.
  bool isGone,

  /// Whether the album can play. Its `offline` is true too while the server
  /// gives this device nothing.
  PlaybackAvailability availability,

  /// What this device can play.
  CodecSupport codecs,
  PagedRows<TrackUI> tracks,

  /// Those of [tracks], by their uuid.
  Map<String, TrackMarks> marks,
});

/// The one provider the view model of an album watches, so that no change
/// reaches it while its page is not drawn (see `keepWhileOpen`).
final albumReadingProvider = Provider.autoDispose
    .family<AlbumReading, AlbumScope>((ref, album) {
      final tracks = ref.watch(albumTracksProvider(album)).rows;
      final summary = ref.watch(albumSummaryProvider(album));
      return (
        tabName: ref.watch(
          navigationProvider.select((navigation) => navigation.tab.label),
        ),
        syncLine: ref.watch(syncLineProvider),
        isOffline: ref.watch(offlineModeProvider),
        summary: summary,
        isGone: summary.isGone,
        availability: ref.watch(playbackAvailabilityProvider(album)),
        codecs: ref.watch(codecSupportProvider),
        tracks: tracks,
        marks: watchTrackMarks(ref, tracks.items),
      );
    });

/// The album's tracks in its order, read page by page and live.
final albumTracksProvider = Provider.autoDispose
    .family<PagedWindow<TrackUI>, AlbumScope>((ref, album) {
      final library = ref.watch(browseRepositoryProvider);
      return startPagedWindow(
        ref,
        ({required limit}) => library.watchTracks(album: album, limit: limit),
      );
    });

/// All tracks of the album, live, however many of them its page has read.
final albumMembersProvider = StreamProvider.autoDispose
    .family<List<TrackUI>, AlbumScope>(
      (ref, album) =>
          ref.watch(browseRepositoryProvider).watchTracks(album: album),
    );
