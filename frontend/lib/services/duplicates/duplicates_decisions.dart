import 'package:frontend/models/app/value_equal.dart';
import 'package:frontend/models/dto/library_tools_dtos.dart';
import 'package:frontend/models/duplicate_pair_status.dart';
import 'package:riverpod/riverpod.dart';

/// What the user last decided on one pair, and what became of it.
final class PairDecision extends ValueEqual {
  const PairDecision({
    required this.pair,
    required this.first,
    required this.confirmed,
    required this.shownOn,
    required this.isBeingSent,
    required this.isUnsure,
  });

  final DuplicatePairDto pair;

  /// The list the pair was on before the first decision on it.
  final DuplicatePairStatus first;

  /// The list the server last had the pair on, as far as it said so; null when
  /// it does not know the pair any more.
  final DuplicatePairStatus? confirmed;

  /// The list to show the pair on: the one the user chose, and [confirmed] once
  /// that did not go through.
  final DuplicatePairStatus? shownOn;

  final bool isBeingSent;

  /// Whether an answer was lost, so that the pair may be on the other list than
  /// [confirmed].
  final bool isUnsure;

  @override
  List<Object?> get fields => [
    pair.uuidA,
    pair.uuidB,
    first,
    confirmed,
    shownOn,
    isBeingSent,
    isUnsure,
  ];
}

abstract interface class DuplicatesDecisionCommands {
  /// Moves [pair] from Open to Dismissed, with a toast that offers to undo it.
  void setAside(DuplicatePairDto pair);

  /// Moves [pair] from Dismissed to Open.
  void restore(DuplicatePairDto pair);
}

/// The last decision on each pair that was decided on since the sign-in, by
/// `pairKey`. It outlives the page, as the toast with Undo does.
class DuplicatesDecisions extends Notifier<Map<String, PairDecision>>
    implements DuplicatesDecisionCommands {
  @override
  Map<String, PairDecision> build() => const {};

  @override
  void setAside(DuplicatePairDto pair) => throw UnimplementedError();

  @override
  void restore(DuplicatePairDto pair) => throw UnimplementedError();
}

final duplicatesDecisionsProvider =
    NotifierProvider<DuplicatesDecisions, Map<String, PairDecision>>(
      DuplicatesDecisions.new,
    );

final duplicatesDecisionCommandsProvider = Provider<DuplicatesDecisionCommands>(
  (ref) => ref.watch(duplicatesDecisionsProvider.notifier),
);
