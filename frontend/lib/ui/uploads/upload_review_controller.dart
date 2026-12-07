// The review page's presentation state: holds what the page shows and
// calls the model; the rules come from upload_review_rules.dart.
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/api/api_client.dart'
    show ApiException, NetworkException;
import 'package:frontend/api/authenticated_client.dart'
    show TokenWithheldException;
import 'package:frontend/api/gated_send.dart'
    show BindingNotVerified, BindingRefusal;
import 'package:frontend/models/app_info.dart';
import 'package:frontend/models/count_text.dart';
import 'package:frontend/models/editable_fields.dart';
import 'package:frontend/models/metadata_edit.dart';
import 'package:frontend/models/server_blocked_reason.dart';
import 'package:frontend/services/app_info_service.dart';
import 'package:frontend/services/library_tools_pages.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/services/operations/durable_submission.dart'
    show SubmissionConflict;
import 'package:frontend/services/uploads/upload_duplicate_banners.dart';
import 'package:frontend/services/uploads/upload_duplicate_summary.dart';
import 'package:frontend/services/uploads/upload_intent_store.dart';
import 'package:frontend/services/uploads/upload_item_rules.dart'
    show ServerItemState;
import 'package:frontend/services/uploads/uploads_overview.dart'
    show UploadsOverview;
import 'package:frontend/services/uploads/upload_types.dart'
    show RetryOutcome, UploadIntentMissing;
import 'package:frontend/services/uploads/upload_review.dart';
import 'package:frontend/services/uploads/upload_status_text.dart'
    show reviewActionFailedText, reviewItemNotHereText, retryOutcomeText;
import 'package:frontend/services/uploads/uploads_overview_provider.dart';
import 'package:frontend/models/dto/upload_dtos.dart';
import 'package:frontend/ui/preview_controller.dart';
import 'package:frontend/services/uploads/upload_review_rules.dart' as rules;
import 'package:frontend/services/uploads/upload_review_rules.dart'
    show ReviewItemView, ReviewTryAgain;

enum ReviewLoad { loading, failed, ready }

/// What the review page says when its load failed for [reason]; without a
/// reason, the server's own [refusal] sentence when it gave one.
String reviewLoadFailedText(LibraryToolsUnreachable? reason,
        {String? refusal}) =>
    switch (reason) {
      LibraryToolsUnreachable.needsConnection =>
        'The files to review need a connection.',
      LibraryToolsUnreachable.differentServer =>
        'The files to review are not available: a different server answers '
            'at this address.',
      LibraryToolsUnreachable.signedOut =>
        'The files to review are not available: you are signed out.',
      null => refusal ?? "Couldn't load the files to review.",
    };

class ReviewImported {
  const ReviewImported(
    this.displayName,
    this.track, {
    this.alreadyInLibrary = false,
  });

  /// Closed as a duplicate of a library track (nothing was imported).
  final bool alreadyInLibrary;
  final String displayName;
  final TrackUI? track;
}

abstract interface class UploadReviewControls implements Listenable {
  ReviewLoad get load;

  /// Why the failed load could not reach the server: the session's block
  /// while there is one, else the reason the load was refused (forgotten
  /// once a block clears); null for any other failure, and while the load
  /// has not failed.
  LibraryToolsUnreachable? get loadUnreachable;

  /// The server's own sentence when the last load failed with an answer the
  /// server called final; null otherwise.
  String? get loadRefusal;

  /// Whether Try again can help the failed load.
  bool get loadRetryHelps;
  int get position;
  int get total;
  String get positionText;
  ReviewItemView? get current;
  MetadataEdit get edit;
  Object? detectedValue(String key);

  /// The editable fields the form shows (the server's, else the built-in
  /// list).
  List<FieldDescriptor> get fields;
  bool get busy;
  bool get canPrevious;
  bool get canNext;
  bool get moreItemsReady;
  TrackUI? get currentTrack;
  ReviewImported? get lastImported;
  String? get notice;

  /// [moreBatches]: the upload's other batches to review after [batchUuid],
  /// in that order; the review reads each and goes through them as one list.
  /// [runId]: the upload the review was opened from (its line's Review tags).
  /// A batch of that upload that gets files to review after the page opened
  /// raises [moreItemsReady], and [refresh] then reads it too. Null for one
  /// batch: a row, an archive's file list, another device's upload.
  Future<void> start(
    String batchUuid, {
    String? startAt,
    List<String> moreBatches = const [],
    String? runId,
  });
  Future<void> next();
  Future<void> previous();
  void editChanged(MetadataEdit edit);
  Future<void> confirm({
    required String itemUuid,
    required int reviewVersion,
    required bool writeTags,
  });
  Future<void> skip();
  Future<void> cancelItem();
  Future<void> refresh();
  Future<List<String>> suggestions(String key, String query);
  void dismissNotice();
  void dispose();

  /// The batch duplicate summary over the snapshot (null while loading).
  DuplicateSummary? get duplicateSummary;

  /// Import as separate track ([DuplicateGroup.library]) / Import both
  /// ([DuplicateGroup.staged]).
  void chooseDuplicates(DuplicateGroup group);

  /// Use existing track (review banner or conflict view).
  Future<void> useExisting();

  /// Don't import (best fingerprint match).
  Future<void> dontImport();

  /// Back to review from a `duplicate_conflict`.
  Future<void> backToReview();

  /// Try again for the item shown: import it as it is, or send the file
  /// again (see [ReviewItemView.tryAgain]).
  Future<void> tryAgain();
}

typedef UploadReviewControlsFactory = UploadReviewControls Function();

final uploadReviewControllerFactoryProvider =
    Provider<UploadReviewControlsFactory>(
      (ref) =>
          () => UploadReviewController(ref),
    );

class UploadReviewController extends ChangeNotifier
    implements UploadReviewControls {
  UploadReviewController(this._ref) {
    _subs.add(
      _ref.listen<UploadsOverview?>(uploadsOverviewProvider, (_, o) {
        _overview = o;
        _online = o?.networkActionsEnabled ?? false;
        _actionsOffText = o?.actionsOffText;
        _otherDeviceSending = o?.otherDeviceSending ?? const {};
        _transfersPaused = o?.transfersPaused ?? false;
        _notify();
      }, fireImmediately: true),
    );
    _subs.add(_ref.listen(appInfoProvider, (_, _) => _notify()));
  }

  final Ref _ref;
  final _subs = <ProviderSubscription<Object?>>[];
  StreamSubscription<List<UploadIntentRecord>>? _intentsSub;
  bool _online = false;

  /// Why the server's actions are off, or null when they are on or unknown.
  String? _actionsOffText;

  /// The Uploads page's other-device and paused inputs, so the review says
  /// the same thing about an item.
  Set<String> _otherDeviceSending = const {};
  bool _transfersPaused = false;
  bool _disposed = false;

  List<String> _batches = const [];
  Set<String> _batchSet = const {};
  String? _runId;
  UploadsOverview? _overview;
  ReviewLoad _load = ReviewLoad.loading;

  /// Why the last load could not reach the server; null for any other
  /// failure.
  BindingRefusal? _loadRefusal;
  String? _loadRefusalMessage;
  ProviderSubscription<Object?>? _blockedSub;
  var _items = <String, UploadItem>{};
  var _order = <String>[];
  int _position = 0;
  final _drafts = <String, MetadataEdit>{};
  var _intents = <UploadIntentRecord>[];
  final _lastStates = <String, String>{};
  final _trackWatches = <String>{};
  final _tracks = <String, TrackUI?>{};
  bool _busy = false;
  String? _notice;
  String? _importedName;
  String? _importedTrackUuid;
  bool _importedAlreadyInLibrary = false;
  String? _importedItemUuid;

  /// Items whose read after a state change failed; tried again on the next
  /// intent emission (no timer).
  final _pendingReads = <String>{};
  final _retrying = <String>{};

  UploadReview get _review => _ref.read(uploadReviewProvider);
  PreviewControls get _preview => _ref.read(previewControlsProvider);

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  ReviewLoad get load => _load;
  @override
  LibraryToolsUnreachable? get loadUnreachable {
    if (_load != ReviewLoad.failed) return null;
    final blocked = _ref.read(libraryToolsServerBlockedProvider);
    if (_loadRefusal == null && blocked == ServerBlockedReason.none) {
      return null;
    }
    return libraryToolsUnreachable(blocked: blocked, refusal: _loadRefusal);
  }

  @override
  String? get loadRefusal => _loadRefusalMessage;
  @override
  bool get loadRetryHelps =>
      _load != ReviewLoad.failed ||
      libraryToolsRetryHelps(_ref.read(libraryToolsServerBlockedProvider));
  @override
  int get position => _position;
  @override
  int get total => _order.length;
  @override
  String get positionText => total == 0
      ? ''
      : '${formatCount(_position + 1)}/${formatCount(total)}';
  String? get _currentUuid => _order.isEmpty ? null : _order[_position];
  UploadItem? get _currentItem => _items[_currentUuid];

  @override
  ReviewItemView? get current {
    final item = _currentItem;
    if (item == null) return null;
    return ReviewItemView.of(
      item: item,
      intent: _intents.where((i) => i.itemUuid == item.itemUuid).firstOrNull,
      online: _online,
      chosen: _review.chosenDuplicates(item),
      sameUpload: _batchSet,
      otherDeviceSending: _otherDeviceSending,
      transfersPaused: _transfersPaused,
      // A draft not read yet may hold edits: Try again waits for it.
      hasEdit: !_drafts.containsKey(_currentUuid) || edit.isNotEmpty,
    );
  }

  @override
  MetadataEdit get edit => _drafts[_currentUuid] ?? const MetadataEdit.empty();
  @override
  List<FieldDescriptor> get fields {
    final info = _ref.read(appInfoProvider).value;
    final list = info == null ? null : editableFieldsFor(info, 'track');
    return list == null || list.isEmpty ? defaultEditableTrackFields : list;
  }

  @override
  Object? detectedValue(String key) =>
      _currentItem?.detectedMetadata?.tags.valueOf(key);
  @override
  bool get busy => _busy;
  @override
  bool get canPrevious => _position > 0;
  @override
  bool get canNext => _position < _order.length - 1;
  @override
  bool get moreItemsReady =>
      _laterRunBatches.isNotEmpty ||
      rules.moreItemsReady(
        snapshot: _items.keys.toSet(),
        batchUuids: _batchSet,
        intents: _intents,
      );

  /// The batches of the upload the review was opened from that its line
  /// lists now and the review does not hold yet, in the line's order.
  List<String> get _laterRunBatches {
    final runId = _runId;
    if (runId == null) return const [];
    final run = _overview?.runs.where((r) => r.runId == runId).firstOrNull;
    return [
      for (final b in run?.reviewBatchUuids ?? const <String>[])
        if (!_batchSet.contains(b)) b,
    ];
  }
  @override
  TrackUI? get currentTrack {
    final uuid = _currentItem?.resultTrackUuid;
    return uuid != null && (current?.done ?? false) ? _tracks[uuid] : null;
  }

  @override
  ReviewImported? get lastImported => _importedName == null
      ? null
      : ReviewImported(
          _importedName!,
          _tracks[_importedTrackUuid],
          alreadyInLibrary: _importedAlreadyInLibrary,
        );
  @override
  String? get notice => _notice;

  @override
  Future<void> start(
    String batchUuid, {
    String? startAt,
    List<String> moreBatches = const [],
    String? runId,
  }) async {
    _runId = runId;
    _batches = [
      batchUuid,
      ...{...moreBatches}.where((b) => b != batchUuid),
    ];
    _batchSet = _batches.toSet();
    _load = ReviewLoad.loading;
    _loadRefusal = null;
    _loadRefusalMessage = null;
    _notify();
    try {
      final ticket = _reads.begin();
      final list = await _snapshotAll(_batches);
      if (_disposed) return;
      if (!_reads.acceptSnapshot(ticket)) {
        _notify();
        return;
      }
      _setItems(list, ticket);
      final at = startAt == null ? -1 : _order.indexOf(startAt);
      _position = at < 0 ? 0 : at;
      if (startAt != null && at < 0) {
        _notice = 'That file is no longer waiting for review.';
      }
      // What the snapshot read is the baseline of the first intent emission:
      // a state that changed since the page was read is a change.
      for (final item in _items.values) {
        _lastStates.putIfAbsent(item.itemUuid, () => item.rawState);
      }
      await _loadDraft(_currentUuid);
      if (_disposed) return;
      _load = ReviewLoad.ready;
      _watchIntents();
    } catch (e) {
      _load = ReviewLoad.failed;
      _loadRefusalMessage = e is ApiException ? e.finalRefusalMessage : null;
      _loadRefusal = switch (e) {
        BindingNotVerified(:final reason) => reason,
        TokenWithheldException() || NetworkException() => BindingRefusal.notYet,
        _ => null,
      };
      // Every failed load follows the block: while there is one, its reason
      // is the page's and Try again cannot help.
      if (_blockedSub == null && !_disposed) {
        _blockedSub = _ref.listen(
          libraryToolsServerBlockedProvider,
          (_, blocked) {
            // The block cleared: the stored refusal no longer says why.
            if (blocked == ServerBlockedReason.none) _loadRefusal = null;
            _notify();
          },
        );
        _subs.add(_blockedSub!);
      }
    }
    _notify();
  }

  /// Every batch of the review read one after the other, in order, as one
  /// list; a failed read of any batch fails the whole read.
  Future<List<UploadItem>> _snapshotAll(
    List<String> batches, {
    Set<String> keep = const {},
  }) async {
    final all = <UploadItem>[];
    for (final b in batches) {
      all.addAll(await _review.snapshot(b, keep: keep));
    }
    return all;
  }

  void _closeIntents() {
    _intentsSub?.cancel();
    _intentsSub = null;
  }

  void _watchIntents() {
    _closeIntents();
    _intentsSub = _ref
        .read(uploadReviewIntentsProvider)(_batches)
        .listen(_onIntents, onError: (Object _) {});
  }

  /// The snapshot sets the order and the membership; an item a newer read
  /// already replaced keeps that newer read ([_reads]).
  void _setItems(List<UploadItem> list, int ticket) {
    final old = _items;
    _items = {};
    for (final i in list) {
      if (_reads.accept(i.itemUuid, ticket)) {
        _items[i.itemUuid] = i;
        // Just read: nothing left to retry, and the note's track is known.
        _pendingReads.remove(i.itemUuid);
        if (i.itemUuid == _importedItemUuid) {
          _importedTrackUuid = i.resultTrackUuid;
        }
      } else {
        _items[i.itemUuid] = old[i.itemUuid] ?? i;
      }
    }
    _order = [for (final i in list) i.itemUuid];
    list.forEach(_watchTrack);
  }

  void _watchTrack(UploadItem item) {
    final uuid = item.resultTrackUuid;
    if (uuid == null || !_trackWatches.add(uuid)) return;
    _subs.add(
      _ref.listen<AsyncValue<TrackUI?>>(uploadedTrackProvider(uuid), (_, v) {
        _tracks[uuid] = v.value;
        _notify();
      }, fireImmediately: true),
    );
  }

  /// Loads [uuid]'s draft once; a draft that cannot be read is no edits.
  Future<void> _loadDraft(String? uuid) async {
    if (uuid == null || _drafts.containsKey(uuid)) return;
    try {
      _drafts[uuid] = await _review.draftOf(uuid);
    } catch (_) {
      _drafts[uuid] = const MetadataEdit.empty();
    }
  }

  int _navigation = 0;

  /// Moves to [index]. The target's draft is loaded first (local), so the
  /// screen, the draft and a submit stay on the item shown until it is
  /// ready; a newer move makes an older one a no-op. The item is then
  /// refreshed in the background and never waits on the network.
  /// The preview stops when the move is asked for and again when the item
  /// changes.
  Future<void> _goTo(int index) async {
    final generation = ++_navigation;
    final uuid = _order[index];
    // Before the draft read: a preview still loading could start to sound
    // during it, and closing it after it sounded would leave the music
    // paused. Closed now, before it sounded, it gives the music back.
    unawaited(_preview.close());
    // Started alongside the local draft load, never awaited: a gated or hung
    // read cannot hold the move. It only refreshes the item, never _position.
    unawaited(
      _reread(uuid).then((_) => _notify(), onError: (_) {
        // The item stays as last read.
      }),
    );
    await _loadDraft(uuid);
    final at = _order.indexOf(uuid);
    if (_disposed || generation != _navigation || at < 0) return;
    // Again as the item changes: while the draft was read the old item was
    // still on screen and its preview could be started; it must not play on
    // over the next item.
    unawaited(_preview.close());
    _position = at;
    _notify();
  }

  final _reads = rules.ReviewReadOrder();

  Future<void> _reread(String uuid) async {
    final ticket = _reads.begin();
    final item = await _review.item(uuid);
    // An older read landing after a newer one never undoes it.
    if (_disposed || !_reads.accept(uuid, ticket)) return;
    _items[uuid] = item;
    if (uuid == _importedItemUuid) _importedTrackUuid = item.resultTrackUuid;
    _watchTrack(item);
  }

  @override
  Future<void> next() async {
    if (canNext) await _goTo(_position + 1);
  }

  @override
  Future<void> previous() async {
    if (canPrevious) await _goTo(_position - 1);
  }

  @override
  void editChanged(MetadataEdit edit) {
    final uuid = _currentUuid;
    if (uuid == null) return;
    _drafts[uuid] = edit;
    unawaited(_review.saveDraft(uuid, edit).catchError((_) {}));
    _notify();
  }

  void _onIntents(List<UploadIntentRecord> list) {
    _intents = list;
    _notify();
    final changed = <String>{};
    for (final intent in list) {
      final before = _lastStates[intent.itemUuid];
      _lastStates[intent.itemUuid] = intent.lastState;
      if (before == null ||
          before == intent.lastState ||
          !_items.containsKey(intent.itemUuid)) {
        continue;
      }
      changed.add(intent.itemUuid);
      unawaited(_onChanged(intent.itemUuid, before, intent.lastState));
    }
    for (final uuid in _pendingReads.toList()) {
      if (!changed.contains(uuid)) unawaited(_retryRead(uuid));
    }
  }

  Future<void> _retryRead(String uuid) async {
    if (!_retrying.add(uuid)) return;
    try {
      await _reread(uuid);
      _pendingReads.remove(uuid);
      _notify();
    } catch (e) {
      // Stays pending for the next intent emission, unless the server
      // refuses the read for good.
      if (e is ApiException && e.isDefinitiveRefusal) {
        _pendingReads.remove(uuid);
      }
    } finally {
      _retrying.remove(uuid);
    }
  }

  Future<void> _onChanged(String uuid, String before, String after) async {
    try {
      await _reread(uuid);
      _pendingReads.remove(uuid);
    } catch (e) {
      // The import is durable on the server whether or not this read lands;
      // the read is tried again on the next intent emission, unless the
      // server refuses it for good.
      if (!(e is ApiException && e.isDefinitiveRefusal)) {
        _pendingReads.add(uuid);
      }
    }
    if (_disposed) return;
    final held = _items[uuid];
    if (held != null &&
        uuid == _currentUuid &&
        rules.reviewAdvances(before: before, after: after)) {
      _importedItemUuid = uuid;
      _importedName = held.filename;
      _importedTrackUuid = held.resultTrackUuid;
      _importedAlreadyInLibrary = after == ServerItemState.duplicate;
      if (canNext) {
        await _goTo(_position + 1);
        return;
      }
    }
    _notify();
  }

  Future<void> _submit(
    bool Function(ReviewItemView) allowed,
    Future<void> Function(UploadItem) send,
  ) async {
    final view = current;
    final item = _currentItem;
    if (view == null || item == null || !allowed(view) || _busy) return;
    _busy = true;
    _notice = null;
    _notify();
    try {
      await send(item);
    } on SubmissionConflict {
      _notice = 'This file is already being imported.';
    } on UploadIntentMissing {
      await _itemNotHere();
    } catch (e) {
      _notice = reviewActionFailedText(e);
    } finally {
      _busy = false;
      _notify();
    }
  }

  /// The item has no upload record on this device: read the list again, then
  /// say so (set after the read, so a failed read's notice does not replace
  /// this one).
  Future<void> _itemNotHere() async {
    await refresh();
    _notice = reviewItemNotHereText;
  }

  @override
  Future<void> confirm({
    required String itemUuid,
    required int reviewVersion,
    required bool writeTags,
  }) {
    final shown = current;
    final offText = _actionsOffText;
    if (shown != null &&
        shown.itemUuid == itemUuid &&
        shown.reviewVersion == reviewVersion &&
        !_busy &&
        !(_online && !_transfersPaused) &&
        offText != null) {
      // The same file and version, but the server cannot be reached: the
      // person is told the true cause, not that the file changed.
      _notice =
          '${offText.endsWith('.') ? offText : '$offText.'} '
          'Nothing was imported.';
      _notify();
      return Future<void>.value();
    }
    if (shown == null ||
        shown.itemUuid != itemUuid ||
        shown.reviewVersion != reviewVersion ||
        // The same file and version, which can no longer be confirmed (a
        // second tap while a submit is being sent stays silent).
        (!shown.canConfirm && !_busy)) {
      // The sheet was opened for a file that is no longer the one on screen:
      // nothing is sent, and the person is told.
      _notice =
          'This file changed while you were choosing. Check it and import '
          'again.';
      _notify();
      return Future<void>.value();
    }
    return _submit(
      // Only the item and version the sheet was opened for.
      (v) => v.canConfirm,
      (item) => _review.confirm(item, edit, writeTags: writeTags),
    );
  }

  @override
  Future<void> skip() => _submit((v) => v.canSkip, _review.skip);

  @override
  Future<void> cancelItem() async {
    final uuid = _currentUuid;
    // Like Confirm and Skip: nothing while a review submit is being sent.
    if (uuid == null || !(current?.canCancel ?? false) || _busy) return;
    if (_notice != null) {
      _notice = null;
      _notify();
    }
    try {
      await _review.cancel(uuid);
    } on UploadIntentMissing {
      await _itemNotHere();
      _notify();
    } catch (e) {
      _notice = reviewActionFailedText(e);
      _notify();
    }
  }

  @override
  Future<void> refresh() async {
    try {
      final keep = _items.keys.toSet();
      final ticket = _reads.begin();
      final added = _laterRunBatches;
      final batches = [..._batches, ...added];
      final list = await _snapshotAll(batches, keep: keep);
      if (_disposed) return;
      if (!_reads.acceptSnapshot(ticket)) {
        _notify();
        return;
      }
      if (added.isNotEmpty) {
        _batches = batches;
        _batchSet = batches.toSet();
        _watchIntents();
      }
      final uuid = _currentUuid;
      _setItems(list, ticket);
      // A batch added here is followed from its first read, as at start.
      for (final item in _items.values) {
        _lastStates.putIfAbsent(item.itemUuid, () => item.rawState);
      }
      final at = uuid == null ? -1 : _order.indexOf(uuid);
      _position = at < 0 ? 0 : at;
      if (_currentUuid != uuid) unawaited(_preview.close());
      await _loadDraft(_currentUuid);
    } catch (e) {
      _notice = reviewActionFailedText(e);
    }
    _notify();
  }

  @override
  Future<List<String>> suggestions(String key, String query) =>
      _review.suggestions(key, query);

  @override
  void dismissNotice() {
    if (_notice == null) return;
    _notice = null;
    _notify();
  }

  @override
  DuplicateSummary? get duplicateSummary => _load == ReviewLoad.ready
      ? DuplicateSummary.of([for (final u in _order) _items[u]!],
          sameUpload: _batchSet)
      : null;

  @override
  void chooseDuplicates(DuplicateGroup group) {
    final item = _currentItem;
    if (item == null || current?.canDecideDuplicates != true || _busy) return;
    _review.chooseDuplicates(item, group);
    _notify();
  }

  @override
  Future<void> useExisting() => _submit(
    (v) => v.useExistingTrackUuid != null,
    (item) => _review.resolveDuplicate(item, current!.useExistingTrackUuid!),
  );

  @override
  Future<void> dontImport() => _submit(
    (v) => v.dontImportTrackUuid != null,
    (item) => _review.resolveDuplicate(item, current!.dontImportTrackUuid!),
  );

  @override
  Future<void> backToReview() =>
      _retryItem((v) => v.canBackToReview);

  @override
  Future<void> tryAgain() => switch (current?.tryAgain) {
    ReviewTryAgain.importAsIs => _submit(
      (v) => v.tryAgain == ReviewTryAgain.importAsIs,
      _review.skip,
    ),
    ReviewTryAgain.sendAgain => _retryItem(
      (v) => v.tryAgain == ReviewTryAgain.sendAgain,
    ),
    null => Future<void>.value(),
  };

  /// Sends the current item through the model's retry (`UploadManager.retry`)
  /// when [allowed] says the view offers it.
  Future<void> _retryItem(bool Function(ReviewItemView) allowed) async {
    final view = current;
    final uuid = _currentUuid;
    if (uuid == null || view == null || !allowed(view) || _busy) return;
    _busy = true;
    _notice = null;
    _notify();
    try {
      final outcome = await _review.backToReview(uuid);
      if (outcome == RetryOutcome.accepted) {
        // Not awaited, like the read of a move (_goTo): a gated or hung read
        // cannot hold the buttons. The next intent change reads the item
        // again if this one fails.
        unawaited(
          _reread(uuid).then((_) => _notify(), onError: (_) {}),
        );
      } else {
        _notice = retryOutcomeText(outcome);
      }
    } on UploadIntentMissing {
      await _itemNotHere();
    } catch (e) {
      _notice = reviewActionFailedText(e);
    } finally {
      _busy = false;
      _notify();
    }
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    unawaited(_preview.close());
    _closeIntents();
    for (final s in _subs) {
      s.close();
    }
    super.dispose();
  }
}
