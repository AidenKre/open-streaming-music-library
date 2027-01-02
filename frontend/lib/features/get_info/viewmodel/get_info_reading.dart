import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/app/navigation.dart';
import 'package:frontend/models/app_info.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/track_names.dart';
import 'package:frontend/models/ui/collection_info.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/providers/conversion_available_provider.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/repositories/collection_info_repository.dart';
import 'package:frontend/services/app_info_service.dart';
import 'package:frontend/services/edit_outbox.dart';
import 'package:riverpod/riverpod.dart';

/// What the app knows now of a track and of what can be done with it.
typedef GetInfoReading = ({
  /// Ready once the library and the server were asked, also when one could not
  /// be read.
  LoadStatus status,
  String tabName,

  /// As the library holds it, or as the page was opened with where that is not
  /// known, and once it is gone.
  TrackUI track,

  /// The album of the track; null for a single, and until it is read.
  AlbumInfo? album,

  /// The tags that can be edited; none until the track is read, and once it is
  /// gone. A single has no track and disc number.
  List<FieldDescriptor> tags,
  bool offersConvert,

  /// Whether an edit that waits is to rewrite the file on the server.
  bool isFileWriteQueued,
});

/// The view model of the page watches this and its suggestions only, so that no
/// change reaches it while the page is not drawn (see `keepWhileOpen`).
final getInfoReadingProvider = Provider.autoDispose
    .family<GetInfoReading, TrackScope>((ref, opened) {
      final uuid = opened.track.uuidId;
      final read = ref.watch(libraryTrackProvider(uuid));
      final track = read.value ?? opened.track;
      final info = ref.watch(appInfoProvider);
      final onAlbum = namesAlbum(track.album) ? TrackScope(track).album : null;
      final album = onAlbum == null
          ? null
          : ref.watch(collectionInfoProvider(onAlbum)).value;
      final isKnown = _isAnswered(read) && _isAnswered(info);
      return (
        status: read.isGone
            ? const EmptyStatus(message: trackGoneMessage)
            : isKnown
            ? const ReadyStatus()
            : const LoadingStatus(),
        tabName: ref.watch(
          navigationProvider.select((navigation) => navigation.tab.label),
        ),
        track: track,
        album: album is AlbumInfo ? album : null,
        tags: switch (info.value) {
          final info? when read.value != null => [
            for (final tag in editableFieldsFor(info, 'track'))
              if (namesAlbum(track.album) || !_placeOnAlbum.contains(tag.key))
                tag,
          ],
          _ => const [],
        },
        offersConvert:
            !read.isGone && ref.watch(conversionAvailableProvider(track.codec)),
        isFileWriteQueued:
            ref.watch(_fileWriteQueuedProvider(uuid)).value ?? false,
      );
    });

const _placeOnAlbum = {'track_number', 'disc_number'};

bool _isAnswered(AsyncValue<Object?> read) => read.hasValue || read.hasError;

final _fileWriteQueuedProvider = StreamProvider.autoDispose
    .family<bool, String>(
      (ref, uuid) =>
          ref.watch(editOutboxProvider).watchPendingMasterWrite(uuid),
    );
