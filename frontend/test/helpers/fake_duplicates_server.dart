import 'dart:async';

import 'package:frontend/models/dto/library_tools_dtos.dart';

import 'duplicate_fixtures.dart';
import 'fake_library_tools_api.dart';
import 'run_async_until.dart';

export 'duplicate_fixtures.dart';
export 'fake_library_tools_api.dart';

/// What the fake server is asked for.
enum DuplicatesCall { list, summary, dismiss, restore }

/// A server with possible duplicates: it lists them in the order of the pairs
/// it is given, [pageSize] to a page, counts them and moves them between the
/// lists.
///
/// Each call is carried out, or fails with its [errors], when it arrives. The
/// answer to a call that is [held] is out until [release]. A page that asks
/// without end is stopped: it would never let the test go on.
class FakeDuplicatesServer extends FakeLibraryToolsApi {
  FakeDuplicatesServer(this.pairs, {this.pageSize = 2}) {
    onListDuplicates = (status, after, limit) {
      limits.add(limit);
      return _answer(DuplicatesCall.list, () => _page(status!, after));
    };
    onDuplicateSummary = () =>
        _answer(DuplicatesCall.summary, () => summary ?? _count());
    onDismissPair = (a, b) =>
        _answer(DuplicatesCall.dismiss, () => _move(a, b, 'dismissed'));
    onRestorePair = (a, b) =>
        _answer(DuplicatesCall.restore, () => _move(a, b, 'open'));
  }

  List<DuplicatePairDto> pairs;
  final int pageSize;

  /// Null for one that counts [pairs].
  DuplicateSummaryDto? summary;

  /// The page size each read of the list asked for, null for the server's own.
  final limits = <int?>[];

  final errors = <DuplicatesCall, Object>{};

  /// Whether a decision is carried out though it is answered with an error, as
  /// when only the answer is lost.
  bool carriesOutFailed = false;

  final held = <DuplicatesCall>{};
  final _gates = <DuplicatesCall, List<Completer<void>>>{};
  final _answers = <DuplicatesCall, List<Future<Object?>>>{};

  int waiting(DuplicatesCall call) => _gates[call]?.length ?? 0;

  /// Lets the oldest answer to [call] out, once there is one, and waits until
  /// it was heard.
  Future<void> release(DuplicatesCall call) async {
    await turnsUntil(() => waiting(call) > 0, reason: 'a ${call.name} is out');
    final answer = _answers[call]!.removeAt(0);
    _gates[call]!.removeAt(0).complete();
    await answer.then((_) {}, onError: (Object _) {});
  }

  Future<T> _answer<T>(DuplicatesCall call, T Function() carryOut) async {
    if (calls.length > 100) throw StateError('asked without end');
    final error = errors[call];
    final value = error == null || carriesOutFailed ? carryOut() : null;
    if (held.contains(call)) {
      final gate = Completer<void>();
      _gates.putIfAbsent(call, () => []).add(gate);
      await gate.future;
    }
    if (error != null) {
      Error.throwWithStackTrace(error, StackTrace.current);
    }
    return value as T;
  }

  /// Keeps the future that the caller listens to.
  Future<T> _kept<T>(DuplicatesCall call, Future<T> answer) {
    if (held.contains(call)) _answers.putIfAbsent(call, () => []).add(answer);
    return answer;
  }

  @override
  Future<DuplicatePairPageDto> listDuplicates({
    String? status,
    String? after,
    int? limit,
    Future<void>? abortTrigger,
    bool waitForBinding = true,
  }) => _kept(
    DuplicatesCall.list,
    super.listDuplicates(
      status: status,
      after: after,
      limit: limit,
      abortTrigger: abortTrigger,
      waitForBinding: waitForBinding,
    ),
  );

  @override
  Future<DuplicateSummaryDto> duplicateSummary({
    Future<void>? abortTrigger,
    bool waitForBinding = true,
  }) => _kept(
    DuplicatesCall.summary,
    super.duplicateSummary(
      abortTrigger: abortTrigger,
      waitForBinding: waitForBinding,
    ),
  );

  @override
  Future<DuplicatePairStatusDto> dismissPair(
    String uuidA,
    String uuidB, {
    Future<void>? abortTrigger,
  }) => _kept(
    DuplicatesCall.dismiss,
    super.dismissPair(uuidA, uuidB, abortTrigger: abortTrigger),
  );

  @override
  Future<DuplicatePairStatusDto> restorePair(
    String uuidA,
    String uuidB, {
    Future<void>? abortTrigger,
  }) => _kept(
    DuplicatesCall.restore,
    super.restorePair(uuidA, uuidB, abortTrigger: abortTrigger),
  );

  static String _key(DuplicatePairDto pair) => '${pair.uuidA}|${pair.uuidB}';

  /// The ids of the pairs on the list [status], in the server's order.
  List<String> idsOn(String status) => [
    for (final pair in pairs)
      if (pair.status == status) _key(pair),
  ];

  DuplicatePairPageDto _page(String status, String? after) {
    final start = pairs.indexWhere((pair) => _key(pair) == after) + 1;
    final rest = pairs.skip(start).where((pair) => pair.status == status);
    final page = [...rest.take(pageSize)];
    return dupPage(page, next: rest.length > pageSize ? _key(page.last) : null);
  }

  DuplicateSummaryDto _count() => dupSummary(
    open: idsOn('open').length,
    dismissed: idsOn('dismissed').length,
  );

  DuplicatePairStatusDto _move(String a, String b, String status) {
    final index = pairs.indexWhere((pair) => _key(pair) == '$a|$b');
    if (index < 0) throw apiError(404, 'pair_not_found', retryable: false);
    final pair = pairs[index];
    pairs = [...pairs]
      ..[index] = dupPair(
        a,
        b,
        band: pair.band,
        score: pair.score,
        status: status,
        trackA: pair.trackA,
        trackB: pair.trackB,
      );
    return dupStatus(a, b, status);
  }

  /// The server forgets the pairs of the track [uuid].
  void forget(String uuid) => pairs = [
    for (final pair in pairs)
      if (pair.uuidA != uuid && pair.uuidB != uuid) pair,
  ];
}

/// Five pairs in the server's order, named by the first letter of their copies.
/// The ids sort otherwise, and f and x have the same score.
List<DuplicatePairDto> fivePairs({String status = 'open'}) => [
  dupPair('m1', 'm2', status: status),
  dupPair('f1', 'f2', band: 'strong', status: status),
  dupPair('x1', 'x2', band: 'strong', status: status),
  dupPair('c1', 'c2', band: 'strong', score: 0.8, status: status),
  dupPair('a1', 'a2', band: 'possible', score: 0.95, status: status),
];
