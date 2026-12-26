import 'package:collection/collection.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/app/navigation.dart';
import 'package:frontend/models/app_info.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/track_names.dart';
import 'package:frontend/models/ui/collection_info.dart';
import 'package:frontend/playback/codec_support.dart';
import 'package:frontend/providers/conversion_available_provider.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/repositories/collection_info_repository.dart';
import 'package:frontend/services/app_info_service.dart';
import 'package:frontend/services/batch_edit_follower.dart';
import 'package:frontend/services/edit_outbox.dart';
import 'package:riverpod/riverpod.dart';

/// What the app knows now of an album or an artist and of what can be done with
/// it.
typedef GetInfoCollectionReading = ({
  LoadStatus status,
  String tabName,

  /// Null until it is read, and once it is gone.
  CollectionInfo? info,

  /// The tags that can be edited; none while [info] is null.
  List<FieldDescriptor> tags,
  bool offersConvert,

  /// An edit of it that the server saves in the background; null for none. Its
  /// progress is null until the server has said.
  ({double? progress})? serverSave,
});

/// The view model of the page watches this and its suggestions only, so that no
/// change reaches it while the page is not drawn (see `keepWhileOpen`).
final getInfoCollectionReadingProvider = Provider.autoDispose
    .family<GetInfoCollectionReading, CollectionScope>((ref, opened) {
      final read = ref.watch(collectionInfoProvider(opened));
      final appInfo = ref.watch(appInfoProvider);
      final info = read.value;
      return (
        status: read.isGone
            ? EmptyStatus(message: _goneMessage(opened))
            : read.hasOnlyFailed
            ? const ErrorStatus(
                message: "Couldn't load the info.",
                canRetry: false,
              )
            : info != null && (appInfo.hasValue || appInfo.hasError)
            ? const ReadyStatus()
            : const LoadingStatus(),
        tabName: ref.watch(
          navigationProvider.select((navigation) => navigation.tab.label),
        ),
        info: info,
        tags: info == null || !appInfo.hasValue
            ? const []
            : _tagsOf(opened, editableFieldsFor(appInfo.value!, 'track')),
        offersConvert:
            info != null && ref.watch(conversionAvailableProvider(null)),
        serverSave: _watchServerSave(ref, {opened, ?info?.scope}),
      );
    });

/// How many files on the server a save can rewrite: it never writes to a WAV
/// file.
int writableFilesOf(CollectionInfo info) => info.editedTracks
    .where((track) => AudioCodecFamily.of(track.codec) != AudioCodecFamily.pcm)
    .length;

String _goneMessage(CollectionScope opened) => switch (opened) {
  AlbumScope() => albumGoneMessage,
  ArtistScope() => artistGoneMessage,
};

/// The tags that an edit can give all tracks of an album, by key: what one
/// value of the tag is called, and what several are.
const albumTagNames = {
  'album': ('an album', 'albums'),
  'album_artist': ('an album artist', 'album artists'),
  'genre': ('a genre', 'genres'),
  'year': ('a year', 'years'),
  'date': ('a release date', 'release dates'),
};

/// Those of [trackTags] that an edit of all tracks can give. An artist has
/// their name alone.
List<FieldDescriptor> _tagsOf(
  CollectionScope opened,
  List<FieldDescriptor> trackTags,
) => switch (opened) {
  AlbumScope() => [
    for (final tag in trackTags)
      if (albumTagNames.containsKey(tag.key)) tag,
  ],
  ArtistScope() => [
    for (final tag in trackTags)
      if (tag.key == 'artist')
        FieldDescriptor(
          key: tag.key,
          label: 'Name',
          valueType: tag.valueType,
          editable: tag.editable,
        ),
  ],
};

({double? progress})? _watchServerSave(Ref ref, Set<CollectionScope> scopes) {
  final batch = ref
      .watch(sentBatchEditsProvider)
      .value
      ?.firstWhereOrNull(
        (batch) => scopes.any(
          (scope) => switch (scope) {
            AlbumScope(:final albumId) => batch.albumId == albumId,
            ArtistScope(:final artistId) =>
              batch.albumId == null && batch.artistId == artistId,
          },
        ),
      );
  if (batch == null) return null;
  return (
    progress: ref.watch(
      followedBatchEditsProvider.select(
        (followed) => followed.progress[batch.batchId],
      ),
    ),
  );
}
