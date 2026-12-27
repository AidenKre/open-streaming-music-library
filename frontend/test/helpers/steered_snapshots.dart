import 'package:frontend/repositories/history_snapshot.dart';

/// The product's snapshots of the listening history, which a test can hold up
/// or have fail, and which records what was asked of them. A read takes the
/// gate that is set when it starts.
class SteeredSnapshots extends HistorySnapshotService {
  SteeredSnapshots(super._db, {required super.clock});

  /// The filter key of each snapshot that was asked for, oldest first.
  final asked = <Object>[];

  /// The snapshots that were taken, oldest first.
  final taken = <HistorySnapshotToken>[];

  /// How many rows each read of a page asked for, oldest first.
  final pageLimits = <int>[];

  /// What every new snapshot waits for before it is taken.
  Future<void>? captureGate;

  /// What every read of a page waits for.
  Future<void>? pageGate;

  /// Whether a new snapshot, or a read of one, with this filter key fails.
  bool Function(Object filterKey) isFailing = (_) => false;

  @override
  Future<(HistorySnapshotToken, T)> captureWith<T>(
    Object filterKey,
    Future<T> Function(HistorySnapshotToken token) read, {
    bool attribution = false,
  }) async {
    asked.add(filterKey);
    await captureGate;
    _failIfAsked(filterKey);
    final captured = await super.captureWith(
      filterKey,
      read,
      attribution: attribution,
    );
    taken.add(captured.$1);
    return captured;
  }

  @override
  Future<SnapshotPageResult<T, K>> readPage<T, K>(
    HistorySnapshotToken token, {
    required int limit,
    required Future<List<T>> Function(int fetchLimit) fetch,
    required K Function(T item) cursorOf,
  }) async {
    pageLimits.add(limit);
    await pageGate;
    _failIfAsked(token.filterKey);
    return super.readPage(
      token,
      limit: limit,
      fetch: fetch,
      cursorOf: cursorOf,
    );
  }

  void _failIfAsked(Object filterKey) {
    if (isFailing(filterKey)) throw Exception('disk I/O error');
  }
}
