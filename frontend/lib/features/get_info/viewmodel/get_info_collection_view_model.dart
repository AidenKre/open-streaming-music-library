import 'package:frontend/features/get_info/viewmodel/build_get_info_collection_state.dart';
import 'package:frontend/features/get_info/viewmodel/get_info_collection_reading.dart';
import 'package:frontend/features/get_info/viewmodel/get_info_collection_state.dart';
import 'package:frontend/features/get_info/viewmodel/get_info_commands.dart';
import 'package:frontend/features/get_info/viewmodel/get_info_editor.dart';
import 'package:frontend/features/get_info/viewmodel/get_info_prompts.dart';
import 'package:frontend/models/app/confirm_prompt.dart';
import 'package:frontend/models/app/effects_queue.dart';
import 'package:frontend/models/app/toast_message.dart';
import 'package:frontend/models/batch_edit.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/metadata_edit.dart';
import 'package:frontend/models/tag_match_key.dart';
import 'package:frontend/models/ui/collection_info.dart';
import 'package:frontend/playback/codec_support.dart';
import 'package:frontend/services/artist_merge_preview.dart';
import 'package:frontend/services/edit_outbox.dart';
import 'package:riverpod/riverpod.dart';

/// The Get info page of an album or an artist.
class GetInfoCollectionViewModel extends GetInfoEditor<GetInfoCollectionState> {
  GetInfoCollectionViewModel(this.opened);

  @override
  final CollectionScope opened;

  GetInfoCollectionReading? _lastReading;

  /// The album or artist when Edit was pressed, and the revision and the tags
  /// of each of its tracks then.
  CollectionScope? _editedScope;
  Map<String, int?> _editedRevisions = const {};
  Map<String, Map<String, Object?>> _editedTags = const {};

  GetInfoCollectionReading get _reading => _lastReading!;

  @override
  CollectionScope get convertScope => _reading.info!.scope;

  @override
  GetInfoCollectionState build() {
    final reading = ref.watch(getInfoCollectionReadingProvider(opened));
    final isNews = !identical(reading.info, _lastReading?.info);
    _lastReading = reading;
    return buildEditing(isNews: isNews);
  }

  @override
  GetInfoCollectionState stateWith(TagEditing editing) =>
      buildGetInfoCollectionState(_reading, editing);

  @override
  void rememberVersion() {
    final info = _reading.info!;
    _editedScope = info.scope;
    _editedRevisions = {
      for (final track in info.editedTracks) track.uuidId: track.revision,
    };
    _editedTags = {
      for (final track in info.editedTracks) track.uuidId: track.editableTags,
    };
  }

  /// The page follows the tracks to another album or artist, and an edit of the
  /// one before must not change that one.
  @override
  ToastMessage? get whyEditEnds {
    final info = _reading.info;
    if (info == null || info.scope == _editedScope) return null;
    return ToastMessage(
      'The tracks are now under "${info.title}", '
      'so your changes were not saved.',
    );
  }

  @override
  Future<SendEdit?> store(MetadataEdit changes, EditWriteMode mode) async {
    final outbox = ref.read(editOutboxProvider);
    final batchId = await switch (_reading.info!) {
      final AlbumInfo album => _storeAlbum(album, changes, mode),
      final ArtistInfo artist => _storeName(artist, changes, mode),
    };
    if (batchId == null) return null;
    return () async => switch (await outbox.sendBatch(batchId)) {
      EditStanding.unresolved => await outbox.unresolvedSentence(batchId),
      final standing => standingMessage(standing),
    };
  }

  /// The id of the batch; null when none is queued.
  Future<String?> _storeAlbum(
    AlbumInfo album,
    MetadataEdit changes,
    EditWriteMode mode,
  ) async {
    if (changes.isEmpty && mode == EditWriteMode.dbOnly) {
      return _refuse(noChangesToast);
    }
    final outbox = ref.read(editOutboxProvider);
    final prompts = ref.read(promptCommandsProvider);
    final tracks = [
      for (final track in album.editedTracks)
        BatchEditTrack(
          uuidId: track.uuidId,
          baseRevision: track.revision,
        ).asSeen(_editedRevisions),
    ];
    if (!await _mayWriteFiles(prompts, album, mode)) return null;
    return outbox.enqueueBatch(
      target: album.scope,
      tracks: tracks,
      edit: changes,
      writeMode: mode,
      seenTags: _editedTags,
    );
  }

  /// As [_storeAlbum], for the new name of [artist].
  Future<String?> _storeName(
    ArtistInfo artist,
    MetadataEdit changes,
    EditWriteMode mode,
  ) async {
    if (changes.isEmpty) return _refuse(noChangesToast);
    final name = savedName(changes.values['artist'] as String?);
    if (name == null) {
      return _refuse(const ToastMessage('An artist needs a name.'));
    }
    if (name == savedName(artist.name)) return _refuse(noChangesToast);
    final outbox = ref.read(editOutboxProvider);
    final prompts = ref.read(promptCommandsProvider);
    final merge = await ref
        .read(artistMergePreviewsProvider)
        .read(artist.scope, name);
    if (merge != null &&
        !await askAboutMerge(prompts, merge, oldName: artist.name)) {
      return null;
    }
    if (!await _mayWriteFiles(prompts, artist, mode)) return null;
    return outbox.enqueueArtistRename(
      artist.scope,
      name,
      mergeWith: merge?.into,
      writeMode: mode,
      seenRevisions: _editedRevisions,
      seenTags: _editedTags,
    );
  }

  /// Asks before files are rewritten. The server never writes to a WAV file.
  static Future<bool> _mayWriteFiles(
    PromptCommands prompts,
    CollectionInfo info,
    EditWriteMode mode,
  ) async {
    if (mode == EditWriteMode.dbOnly) return true;
    final files = info.editedTracks
        .where(
          (track) => AudioCodecFamily.of(track.codec) != AudioCodecFamily.pcm,
        )
        .length;
    return files == 0 || await askAboutFileWrite(prompts, files: files);
  }

  Null _refuse(ToastMessage reason) {
    ref.read(effectsCommandsProvider).showToast(reason);
    return null;
  }
}

final getInfoCollectionStateProvider = NotifierProvider.autoDispose
    .family<
      GetInfoCollectionViewModel,
      GetInfoCollectionState,
      CollectionScope
    >(GetInfoCollectionViewModel.new);

final getInfoCollectionCommandsProvider = Provider.autoDispose
    .family<GetInfoCommands, CollectionScope>(
      (ref, opened) =>
          ref.watch(getInfoCollectionStateProvider(opened).notifier),
    );
