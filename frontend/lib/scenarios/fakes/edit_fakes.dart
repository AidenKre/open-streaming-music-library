import 'dart:async';

import 'package:collection/collection.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:frontend/models/app_info.dart';
import 'package:frontend/models/artist_merge_preview.dart';
import 'package:frontend/models/batch_edit.dart';
import 'package:frontend/models/edit_issue.dart';
import 'package:frontend/models/editable_fields.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/metadata_edit.dart';
import 'package:frontend/models/order_text.dart';
import 'package:frontend/scenarios/fakes/sample_library.dart';
import 'package:frontend/services/app_info_service.dart';
import 'package:frontend/services/artist_merge_preview.dart';
import 'package:frontend/services/edit_issues.dart';
import 'package:frontend/services/edit_outbox.dart';

/// Edits of the sample library, which are kept nowhere, and [issues], those
/// that need the person. The server takes each edit at once, or never while
/// [isOffline]. Any answer to an issue settles it.
class ScenarioEdits implements EditOutbox {
  ScenarioEdits({this.isOffline = false, List<EditIssue> issues = const []})
    : _issues = issues;

  final bool isOffline;
  List<EditIssue> _issues;
  final _answers = StreamController<void>.broadcast();

  List<Override> get overrides => [
    editOutboxProvider.overrideWithValue(this),
    editIssuesProvider.overrideWith((ref) async* {
      yield _issues;
      yield* _answers.stream.map((_) => _issues);
    }),
    queuedMergeProvider.overrideWith((ref, question) => _mergeOf(question)),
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
  Future<void> resolveKeepMine(int entryId) async => _settle(entryId);

  @override
  Future<void> resolveTakeServer(int entryId) async => _settle(entryId);

  @override
  Future<void> dismissRejected(int entryId) async => _settle(entryId);

  @override
  Future<bool> retry(int entryId) async {
    _settle(entryId);
    return true;
  }

  void _settle(int entryId) {
    _issues = [
      for (final issue in _issues)
        if (issue.entryId != entryId) issue,
    ];
    _answers.add(null);
  }

  /// All tracks of the renamed artist are on one album, which moves. Null when
  /// no artist has the new name.
  static ArtistMergePreview? _mergeOf(MergeQuestion question) {
    final into = sampleLibrary.artists.firstWhereOrNull(
      (artist) => artist.name == question.newName,
    );
    if (into == null) return null;
    final tracks = sampleLibrary.tracks.where(
      (track) => track.artistId == into.id,
    );
    final changed = question.trackCount!;
    return ArtistMergePreview(
      into: ArtistScope(artistId: into.id),
      intoName: into.name,
      changedTracks: changed,
      movedAlbums: 1,
      movedSingles: 0,
      tracksAfterwards: tracks.length + changed,
      renamedAlbums: const [],
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
