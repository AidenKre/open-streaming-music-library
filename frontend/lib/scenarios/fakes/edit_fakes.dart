import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:frontend/models/app_info.dart';
import 'package:frontend/models/batch_edit.dart';
import 'package:frontend/models/editable_fields.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/metadata_edit.dart';
import 'package:frontend/models/order_text.dart';
import 'package:frontend/scenarios/fakes/sample_library.dart';
import 'package:frontend/services/app_info_service.dart';
import 'package:frontend/services/edit_outbox.dart';

/// Edits of the sample library, which are kept nowhere. The server takes each
/// one at once, or never while [isOffline].
class ScenarioEdits implements EditOutbox {
  ScenarioEdits({this.isOffline = false});

  final bool isOffline;

  List<Override> get overrides => [
    editOutboxProvider.overrideWithValue(this),
    appInfoProvider.overrideWith(
      (ref) => const AppInfo(
        entities: {'track': EntityInfo(fields: defaultEditableTrackFields)},
      ),
    ),
  ];

  @override
  Stream<bool> watchPendingMasterWrite(String uuidId) => Stream.value(false);

  @override
  Future<List<String>> fieldSuggestions(
    String fieldKey,
    String prefix,
  ) async => [
    if (fieldKey == 'artist')
      for (final artist in sampleLibrary.artists)
        if (orderText(artist.name).startsWith(orderText(prefix))) artist.name,
  ];

  @override
  Future<EditSavePlan> planSave(
    String uuidId,
    MetadataEdit edit,
    EditWriteMode requested,
  ) async => switch (requested) {
    EditWriteMode.dbAndMaster => EditSavePlan.confirmMasterWrite,
    EditWriteMode.dbOnly =>
      edit.isEmpty ? EditSavePlan.noChanges : EditSavePlan.ready,
  };

  @override
  Future<void> enqueue({
    required String uuidId,
    required MetadataEdit edit,
    required EditWriteMode writeMode,
    required int? baseRevision,
  }) async {}

  @override
  Future<EditStanding> sendTrackEdit(String uuidId) async =>
      isOffline ? EditStanding.waiting : EditStanding.saved;

  @override
  Future<String?> enqueueBatch({
    required CollectionScope target,
    required List<BatchEditTrack> tracks,
    required MetadataEdit edit,
    required EditWriteMode writeMode,
  }) async => 'fields';

  @override
  Future<String?> enqueueArtistRename(
    ArtistScope artist,
    String newName, {
    required ArtistScope? mergeWith,
    required EditWriteMode writeMode,
    Map<String, int?> seenRevisions = const {},
  }) async => 'rename';

  @override
  Future<EditStanding> sendBatch(String batchId) async =>
      isOffline ? EditStanding.waiting : EditStanding.saved;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
