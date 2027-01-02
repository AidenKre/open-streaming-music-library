import 'dart:async';
import 'dart:typed_data';

import 'package:frontend/models/dto/upload_dtos.dart';
import 'package:frontend/models/metadata_edit.dart';
import 'package:frontend/models/upload_duplicate_banners.dart';
import 'package:frontend/models/upload_item_state.dart';
import 'package:frontend/services/uploads/upload_review.dart';
import 'package:frontend/services/uploads/upload_types.dart' show RetryOutcome;

/// A review model whose server, stored edits and answers the test sets. It
/// records each call. The library sync after an import is not its business: a
/// call for one fails the test.
class FakeUploadReview implements UploadReview {
  final calls = <String>[];
  List<UploadItem> snap = [];
  final snapByBatch = <String, List<UploadItem>>{};
  final snapshotErrorFor = <String, Object>{};
  Object? snapshotError;
  final server = <String, UploadItem>{};
  final drafts = <String, MetadataEdit>{};
  final saved = <(String, MetadataEdit)>[];
  final confirmed = <(String, int, MetadataEdit, bool)>[];
  Exception? submitError;
  Completer<void>? submitGate;

  @override
  Future<List<UploadItem>> snapshot(
    String batchUuid, {
    Set<String> keep = const {},
  }) async {
    calls.add('snapshot $batchUuid');
    _snapshotWaits.remove(++_snapshots)?.complete();
    // The list as the server had it when the read started.
    final answer = [
      for (final item in snapByBatch[batchUuid] ?? snap)
        if (UploadStateGroup.reviewable.contains(item.state) ||
            keep.contains(item.itemUuid))
          item,
    ];
    await snapshotGate?.future;
    await snapshotGates[batchUuid]?.future;
    if (snapshotError != null) {
      Error.throwWithStackTrace(snapshotError!, StackTrace.current);
    }
    final failed = snapshotErrorFor[batchUuid];
    if (failed != null) Error.throwWithStackTrace(failed, StackTrace.current);
    return answer;
  }

  int _snapshots = 0;
  final _snapshotWaits = <int, Completer<void>>{};

  /// Completes once [count] snapshots were asked for in all.
  Future<void> snapshotsAsked(int count) {
    if (_snapshots >= count) return Future.value();
    return (_snapshotWaits[count] ??= Completer()).future;
  }

  /// When set, every snapshot() read waits for it.
  Completer<void>? snapshotGate;

  /// Holds the reads of one batch until completed.
  final snapshotGates = <String, Completer<void>>{};

  Object? itemError;
  Completer<void>? itemGate;
  Exception? draftError;

  /// When set, backToReview() waits for it.
  Completer<void>? retryGate;
  Exception? saveError;

  /// When set, every item() read waits for its own completer here.
  bool holdEachRead = false;
  final heldReads = <(String, Completer<UploadItem>)>[];

  @override
  Future<UploadItem> item(String itemUuid) async {
    calls.add('item $itemUuid');
    if (holdEachRead) {
      final c = Completer<UploadItem>();
      heldReads.add((itemUuid, c));
      return c.future;
    }
    await itemGate?.future;
    if (itemError != null) {
      Error.throwWithStackTrace(itemError!, StackTrace.current);
    }
    return server[itemUuid] ?? snap.firstWhere((i) => i.itemUuid == itemUuid);
  }

  /// Holds one item's draft load until completed.
  final draftGates = <String, Completer<void>>{};

  @override
  Future<MetadataEdit> draftOf(String itemUuid) async {
    await draftGates[itemUuid]?.future;
    if (draftError != null) throw draftError!;
    return drafts[itemUuid] ?? const MetadataEdit.empty();
  }

  @override
  Future<void> saveDraft(String itemUuid, MetadataEdit edit) async {
    saved.add((itemUuid, edit));
    if (saveError != null) throw saveError!;
    drafts[itemUuid] = edit;
  }

  @override
  Future<void> confirm(
    UploadItem item,
    MetadataEdit edits, {
    required bool writeTags,
  }) async {
    calls.add('confirm ${item.itemUuid} v${item.reviewVersion}');
    confirmed.add((item.itemUuid, item.reviewVersion, edits, writeTags));
    await submitGate?.future;
    if (submitError != null) throw submitError!;
  }

  @override
  Future<void> skip(UploadItem item) async {
    calls.add('skip ${item.itemUuid} v${item.reviewVersion}');
    await submitGate?.future;
    if (submitError != null) throw submitError!;
  }

  @override
  Future<void> cancel(String itemUuid) async {
    calls.add('cancel $itemUuid');
    if (cancelError != null) throw cancelError!;
  }

  Exception? cancelError;

  /// Every file a picture was asked for, with what completes its answer.
  final pictures = <(String, Completer<Uint8List?>)>[];

  @override
  Future<Uint8List?> pictureOf(String itemUuid) {
    final answer = Completer<Uint8List?>();
    pictures.add((itemUuid, answer));
    return answer.future;
  }

  final chosen = <String, Set<DuplicateGroup>>{};
  RetryOutcome retryOutcome = RetryOutcome.accepted;
  Exception? retryError;

  @override
  void chooseDuplicates(UploadItem item, DuplicateGroup group) {
    calls.add('choose ${item.itemUuid} v${item.reviewVersion} ${group.name}');
    (chosen[item.itemUuid] ??= {}).add(group);
  }

  @override
  Set<DuplicateGroup> chosenDuplicates(UploadItem item) =>
      chosen[item.itemUuid] ?? const {};

  @override
  Future<void> resolveDuplicate(UploadItem item, String trackUuid) async {
    calls.add('resolve ${item.itemUuid} v${item.reviewVersion} $trackUuid');
    await submitGate?.future;
    if (submitError != null) throw submitError!;
  }

  @override
  Future<RetryOutcome> backToReview(String itemUuid) async {
    calls.add('backToReview $itemUuid');
    await retryGate?.future;
    if (retryError != null) throw retryError!;
    return retryOutcome;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
