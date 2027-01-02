import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/dto/upload_dtos.dart';
import 'package:frontend/models/upload_duplicate_summary.dart';
import 'package:frontend/models/upload_item_state.dart';
import 'package:frontend/services/uploads/upload_intent_store.dart';
import 'package:frontend/services/uploads/upload_review_rules.dart'
    show ReviewReadOrder, moreItemsReady;
import 'package:frontend/services/uploads/uploads_overview.dart';

/// A state of a file that this device heard of, and the one before it.
typedef FileChange = ({
  String itemUuid,
  UploadItemState before,
  UploadItemState after,
});

/// The files of a review in their order, and which of them is on screen.
class ReviewFiles {
  ReviewFiles(OpenUploadReview opened)
    : _runId = opened.runId,
      _startAt = opened.startAt,
      _batches = {opened.batchUuid, ...opened.moreBatches};

  final String? _runId;
  final String? _startAt;
  Set<String> _batches;
  final _reads = ReviewReadOrder();
  final _files = <String, UploadItem>{};
  List<String> _order = const [];
  int _position = 0;
  Map<String, UploadIntentRecord> _heard = const {};
  final _lastStates = <String, UploadItemState>{};

  /// The files whose last read failed, but can work another time.
  final unread = <String>{};

  /// Whether the files were read once.
  bool isRead = false;

  Set<String> get batches => _batches;
  int get position => _position;
  int get total => _order.length;
  Set<String> get uuids => _files.keys.toSet();
  UploadItem? get current => _order.isEmpty ? null : _files[_order[_position]];
  UploadIntentRecord? get heardOfCurrent => _heard[current?.itemUuid];
  UploadItem? operator [](String uuid) => _files[uuid];

  /// The file [step] places after the one on screen; null past the ends.
  String? neighbour(int step) {
    final at = _position + step;
    return at < 0 ? null : _order.elementAtOrNull(at);
  }

  /// The next file after the one on screen that still needs a decision, from
  /// the end on to the start; null without another one.
  String? get nextToReview => _order
      .skip(_position + 1)
      .followedBy(_order.take(_position))
      .where((uuid) => UploadStateGroup.reviewable.contains(_lastStates[uuid]!))
      .firstOrNull;

  /// All batches: those that the review has, and those that its run got since.
  Set<String> batchesIn(UploadsOverview? overview) => {
    ..._batches,
    for (final run in overview?.runs ?? const <UploadRunSummary>[])
      if (run.runId == _runId) ...run.reviewBatchUuids,
  };

  bool hasNewFiles(UploadsOverview? overview) =>
      isRead &&
      (batchesIn(overview).length > _batches.length ||
          moreItemsReady(
            snapshot: uuids,
            batchUuids: _batches,
            intents: _heard.values,
          ));

  /// Made once for the files as they are: it looks at all of them.
  DuplicateSummary get duplicateSummary =>
      _duplicateSummary ??= DuplicateSummary.of([
        for (final uuid in _order) _files[uuid]!,
      ], sameUpload: _batches);
  DuplicateSummary? _duplicateSummary;

  /// Call when a read starts; what it brings is taken with the number.
  int beginRead() => _reads.begin();

  /// Where the review is once [files] are its files: at the same file, or else
  /// at the same place.
  int _placeIn(List<UploadItem> files) {
    final uuid = isRead ? current?.itemUuid : _startAt;
    final at = files.indexWhere((file) => file.itemUuid == uuid);
    if (at >= 0) return at;
    return files.isEmpty ? 0 : _position.clamp(0, files.length - 1);
  }

  /// The file on screen once [files] are taken; null without any.
  String? shownOf(List<UploadItem> files) =>
      files.elementAtOrNull(_placeIn(files))?.itemUuid;

  /// Takes all [files] of [batches], read as [read]. False when a later read of
  /// them was taken already. A file that was read later on its own keeps that.
  bool takeAll(List<UploadItem> files, Set<String> batches, int read) {
    if (!_reads.acceptSnapshot(read)) return false;
    _position = _placeIn(files);
    _order = [for (final file in files) file.itemUuid];
    final taken = _order.toSet();
    _files.removeWhere((uuid, _) => !taken.contains(uuid));
    for (final file in files) {
      if (_reads.accept(file.itemUuid, read)) {
        _files[file.itemUuid] = file;
        unread.remove(file.itemUuid);
      } else {
        _files.putIfAbsent(file.itemUuid, () => file);
      }
      // A state that changed since this read is a change, also when it is the
      // first that this device hears of.
      _lastStates.putIfAbsent(file.itemUuid, () => file.state);
    }
    _batches = batches;
    _duplicateSummary = null;
    isRead = true;
    return true;
  }

  void take(UploadItem file, int read) {
    if (!_files.containsKey(file.itemUuid)) return;
    if (!_reads.accept(file.itemUuid, read)) return;
    _files[file.itemUuid] = file;
    _duplicateSummary = null;
  }

  /// Takes what this device knows of every file now, and tells what changed.
  List<FileChange> hear(List<UploadIntentRecord> records) {
    _heard = {for (final record in records) record.itemUuid: record};
    final changes = <FileChange>[];
    for (final record in records) {
      final before = _lastStates[record.itemUuid];
      _lastStates[record.itemUuid] = record.state;
      if (before == null ||
          before == record.state ||
          !_files.containsKey(record.itemUuid)) {
        continue;
      }
      changes.add((
        itemUuid: record.itemUuid,
        before: before,
        after: record.state,
      ));
    }
    return changes;
  }

  /// Shows the file [uuid]. False when the review does not have it any more.
  bool goTo(String uuid) {
    final at = _order.indexOf(uuid);
    if (at < 0) return false;
    _position = at;
    return true;
  }
}
