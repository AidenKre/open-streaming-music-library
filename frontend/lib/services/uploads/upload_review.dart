// The review model: the batch's ready-item snapshot over every page,
// per-item drafts kept in the local intent, and the Confirm / Skip / Cancel
// sends. Model code: nothing from ui/.
import 'dart:typed_data';

import 'package:drift/drift.dart' show Value;
import 'package:frontend/api/gated_send.dart';
import 'package:frontend/api/uploads_api.dart';
import 'package:frontend/models/dto/upload_dtos.dart';
import 'package:frontend/models/metadata_edit.dart';
import 'package:frontend/models/upload_duplicate_banners.dart';
import 'package:frontend/models/upload_item_state.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/repositories/server_binding_repository.dart';
import 'package:frontend/services/edit_outbox.dart';
import 'package:frontend/services/uploads/upload_draft_codec.dart';
import 'package:frontend/services/uploads/upload_duplicate_decisions.dart';
import 'package:frontend/services/uploads/upload_intent_store.dart';
import 'package:frontend/services/uploads/upload_item_pages.dart';
import 'package:frontend/services/uploads/upload_manager.dart'
    show UploadManager, uploadIntentStoreProvider, uploadManagerProvider;
import 'package:frontend/services/uploads/upload_review_transport.dart';
import 'package:frontend/services/uploads/upload_types.dart'
    show RetryOutcome, UploadsUnavailable;
import 'package:riverpod/riverpod.dart';

export 'package:frontend/services/uploads/upload_draft_codec.dart'
    show encodeDraft, decodeDraft;

class UploadReview {
  UploadReview({
    required UploadsApi api,
    required UploadIntentStore intents,
    required ServerBindingRepository binding,
    required UploadManager manager,
    required UploadDuplicateDecisions decisions,
    Future<List<String>> Function(String key, String query)? suggest,
  }) : _suggest = suggest ?? ((_, _) async => const []),
       _api = api,
       _intents = intents,
       _binding = binding,
       _manager = manager,
       _decisions = decisions;

  final UploadsApi _api;
  final UploadIntentStore _intents;
  final ServerBindingRepository _binding;
  final UploadManager _manager;
  final UploadDuplicateDecisions _decisions;
  final Future<List<String>> Function(String key, String query) _suggest;

  Future<String> _token() async {
    final token = (await _binding.current())?.localBindingId;
    if (token == null) throw const UploadsUnavailable();
    return token;
  }

  /// The batch's items that are `review_ready` or `duplicate_conflict` (both
  /// need a decision) or in [keep], in the server's order, over every page.
  /// A listed item without a local intent gets one on the way (see
  /// `adoptListedItems`), and every fresh state is stored (see [_storeStates]).
  Future<List<UploadItem>> snapshot(
    String batchUuid, {
    Set<String> keep = const {},
  }) async {
    final token = await _token();
    final checking = _checkingAmong(
      await _intents.forBatches(token, {batchUuid}, _checkingStates),
    );
    final result = <UploadItem>[];
    // The review page's read: like the person's own action, it waits for a
    // server check only within the gate's bound, and fails at once on a
    // different server, signed out, or offline with the server still
    // verified; never without a limit.
    await for (final items in uploadItemPages(
      _api,
      batchUuid,
      wait: BindingWait.forPendingVerdict,
    )) {
      await _intents.adoptListedItems(token, items);
      await _storeStates(token, items, checking);
      for (final item in items) {
        if (UploadStateGroup.reviewable.contains(item.state) ||
            keep.contains(item.itemUuid)) {
          result.add(item);
        }
      }
    }
    return result;
  }

  /// The item as the server has it now; its state is stored in its local intent
  /// (see [_storeStates]).
  Future<UploadItem> item(String itemUuid) async {
    final token = (await _binding.current())?.localBindingId;
    if (token == null) return _api.getItem(itemUuid);
    final checking = _checkingAmong([?await _intents.find(token, itemUuid)]);
    final item = await _api.getItem(itemUuid);
    await _storeStates(token, [item], checking);
    return item;
  }

  /// Those that the server moves on by itself, before a review.
  static final _checkingStates = UploadStateGroup.serverDriven.states
      .difference(UploadStateGroup.reviewInFlight.states);

  /// The state of each of [intents] that the server still takes or checks.
  Map<String, UploadItemState> _checkingAmong(
    List<UploadIntentRecord> intents,
  ) => {
    for (final intent in intents)
      if (_checkingStates.contains(intent.state)) intent.itemUuid: intent.state,
  };

  /// Stores what the server said of [items] in their local intents, as
  /// `mirrorReviewStates` does, and moves on those of [checking], as they were
  /// when the read began. One that changed since keeps its state: the read can
  /// be older than the change.
  Future<void> _storeStates(
    String token,
    List<UploadItem> items,
    Map<String, UploadItemState> checking,
  ) async {
    await _intents.storeRetryable(token, items);
    await _intents.mirrorReviewStates(token, items);
    for (final item in items) {
      final before = checking[item.itemUuid];
      if (before == null ||
          before == item.state ||
          UploadStateGroup.awaitingOrReceivingBytes.contains(item.state)) {
        continue;
      }
      await _intents.update(
        token,
        [item.itemUuid],
        lastState: Value(item.rawState),
        lastErrorCode: Value(item.error?.code),
        onlyIfStateIn: {before},
      );
    }
  }

  /// The picture inside the file; null when it has none or it could not be
  /// read, which no page tells apart.
  Future<Uint8List?> pictureOf(String itemUuid) async {
    try {
      return await _api.itemCover(itemUuid);
    } catch (_) {
      return null;
    }
  }

  Future<MetadataEdit> draftOf(String itemUuid) async {
    final token = await _token();
    final intent = await _intents.find(token, itemUuid);
    return decodeDraft(intent?.draftJson);
  }

  /// Stores the draft locally; nothing is sent and no version changes.
  Future<void> saveDraft(String itemUuid, MetadataEdit edit) async => _intents
      .update(await _token(), [itemUuid], draftJson: Value(encodeDraft(edit)));

  Future<void> confirm(
    UploadItem item,
    MetadataEdit edits, {
    required bool writeTags,
  }) => _send(item, edits.submitted.toPayload(), writeTags);

  /// Imports with the file's own tags and writes none; the draft is ignored.
  Future<void> skip(UploadItem item) =>
      _send(item, const {}, false, useFileTags: true);

  Future<void> _send(
    UploadItem item,
    Map<String, Object?> edits,
    bool writeTags, {
    bool useFileTags = false,
  }) => _manager.submitReviewAction(
    item.itemUuid,
    ReviewActionKind.commit,
    reviewVersion: item.reviewVersion,
    body: CommitBody(
      baseReviewVersion: item.reviewVersion,
      edits: edits,
      writeTags: writeTags,
      useFileTags: useFileTags,
      acknowledged: _decisions.acknowledgementsFor(item),
    ).toJson(),
  );

  Future<void> cancel(String itemUuid) => _manager.cancel(itemUuid);

  /// Import as separate track / Import both.
  void chooseDuplicates(UploadItem item, DuplicateGroup group) =>
      _decisions.choose(item, group);

  Set<DuplicateGroup> chosenDuplicates(UploadItem item) =>
      _decisions.chosenFor(item);

  /// Use existing track / Don't import: closes the item as a duplicate of
  /// [trackUuid].
  Future<void> resolveDuplicate(UploadItem item, String trackUuid) =>
      _manager.submitReviewAction(
        item.itemUuid,
        ReviewActionKind.resolveDuplicate,
        reviewVersion: item.reviewVersion,
        body: ResolveDuplicateBody(
          expectedReviewVersion: item.reviewVersion,
          existingTrackUuid: trackUuid,
        ).toJson(),
      );

  /// Back to review: the server re-checks the item.
  Future<RetryOutcome> backToReview(String itemUuid) =>
      _manager.retry(itemUuid);

  /// Values already used for [key] that start with [query] (local cache).
  Future<List<String>> suggestions(String key, String query) =>
      _suggest(key, query);
}

final uploadReviewProvider = Provider<UploadReview>(
  (ref) => UploadReview(
    api: ref.read(uploadsApiProvider),
    intents: ref.read(uploadIntentStoreProvider),
    binding: ref.read(serverBindingRepositoryProvider),
    manager: ref.read(uploadManagerProvider),
    decisions: ref.read(uploadDuplicateDecisionsProvider),
    suggest: ref.read(editOutboxProvider).fieldSuggestions,
  ),
);

/// The intents of a review's batches of the current binding, live, from one
/// watched statement ([UploadIntentStore.watchBatches]); empty without a
/// binding. A function, so nothing is kept in the scope once the review stops
/// listening.
final uploadReviewIntentsProvider =
    Provider<
      Stream<List<UploadIntentRecord>> Function(List<String> batchUuids)
    >((ref) {
      final store = ref.read(uploadIntentStoreProvider);
      final binding = ref.read(serverBindingRepositoryProvider);
      return (batchUuids) => binding.watchForSignedIn(
        empty: const [],
        watch: (token) => store.watchBatches(token, batchUuids),
      );
    });
