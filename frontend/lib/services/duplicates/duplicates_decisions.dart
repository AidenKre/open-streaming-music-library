import 'dart:async';

import 'package:frontend/api/api_exception.dart';
import 'package:frontend/api/library_tools_api.dart';
import 'package:frontend/models/app/effects_queue.dart';
import 'package:frontend/models/app/toast_message.dart';
import 'package:frontend/models/app/value_equal.dart';
import 'package:frontend/models/dto/library_tools_dtos.dart';
import 'package:frontend/models/duplicate_pair_status.dart';
import 'package:frontend/services/duplicates/duplicates_delete_rules.dart';
import 'package:frontend/services/duplicates/possible_duplicates_count.dart';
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

  PairDecision _answered({
    required DuplicatePairStatus? confirmed,
    bool isUnsure = false,
  }) => PairDecision(
    pair: pair,
    first: first,
    confirmed: confirmed,
    shownOn: shownOn,
    isBeingSent: isBeingSent,
    isUnsure: isUnsure,
  );

  PairDecision _ended() => PairDecision(
    pair: pair,
    first: first,
    confirmed: confirmed,
    shownOn: confirmed,
    isBeingSent: false,
    isUnsure: isUnsure,
  );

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

const _gone = 'This pair is no longer in your library.';

const _maybeLost =
    'The connection to the server failed, so this may not have gone through. '
    'The list is read again when the connection is back.';

/// The last decision on each pair that was decided on since the sign-in, by
/// [pairKey]. It outlives the page, as the toast with Undo does.
class DuplicatesDecisions extends Notifier<Map<String, PairDecision>>
    implements DuplicatesDecisionCommands {
  /// Of each pair: how many decisions there were, and when the last one ends.
  final _decided = <String, ({int number, Future<void> end})>{};

  @override
  Map<String, PairDecision> build() => const {};

  @override
  void setAside(DuplicatePairDto pair) {
    final number = _decide(
      pair,
      to: DuplicatePairStatus.dismissed,
      refusal: "Couldn't mark these as not duplicates. Nothing changed.",
    );
    ref
        .read(effectsCommandsProvider)
        .showToast(
          ToastMessage(
            'Marked as not duplicates',
            action: ToastAction(.undo, onPressed: () => _undo(pair, number)),
          ),
        );
  }

  @override
  void restore(DuplicatePairDto pair) {
    _decide(
      pair,
      to: DuplicatePairStatus.open,
      refusal: "Couldn't restore this pair. Nothing changed.",
    );
    ref
        .read(effectsCommandsProvider)
        .showToast(const ToastMessage('Restored to Open'));
  }

  /// Takes back the setting aside that was the decision [number] on [pair],
  /// unless it was taken back, did not go through or was followed by another.
  void _undo(DuplicatePairDto pair, int number) {
    if (!ref.mounted) return;
    final key = pair.key;
    if (_decided[key]?.number != number ||
        state[key]?.shownOn != DuplicatePairStatus.dismissed) {
      return;
    }
    _decide(
      pair,
      to: DuplicatePairStatus.open,
      refusal: "Couldn't undo. The pair stays under Dismissed.",
    );
  }

  /// Sends that [pair] belongs on the list [to], once the decisions on it
  /// before this one have ended. Returns the number of this one.
  int _decide(
    DuplicatePairDto pair, {
    required DuplicatePairStatus to,
    required String refusal,
  }) {
    final key = pair.key;
    final before = state[key];
    // Once that has ended, another device may have moved the pair since.
    final unfinished = before != null && before.isBeingSent ? before : null;
    final last = _decided[key];
    final number = (last?.number ?? 0) + 1;
    _put(
      key,
      PairDecision(
        pair: pair,
        first: before?.first ?? to.other,
        confirmed: unfinished?.confirmed ?? to.other,
        shownOn: to,
        isBeingSent: true,
        isUnsure: unfinished?.isUnsure ?? false,
      ),
    );
    final end = (last?.end ?? Future<void>.value()).then(
      (_) => _send(key, number, to: to, refusal: refusal),
    );
    _decided[key] = (number: number, end: end);
    return number;
  }

  Future<void> _send(
    String key,
    int number, {
    required DuplicatePairStatus to,
    required String refusal,
  }) async {
    if (!ref.mounted) return;
    final before = state[key]!;
    // The one before was refused, so the pair is there already, or the server
    // does not know the pair.
    if (before.confirmed == null ||
        before.confirmed == to && !before.isUnsure) {
      return _end(key, number, before);
    }
    Object? error;
    try {
      await _request(before.pair, to);
    } catch (e) {
      error = e;
    }
    if (!ref.mounted) return;
    final now = _afterAnswer(state[key]!, to, error);
    if (error == null) ref.invalidate(possibleDuplicatesCountProvider);
    _end(
      key,
      number,
      now,
      failure: switch (now) {
        _ when error == null => null,
        PairDecision(confirmed: null) => _gone,
        PairDecision(isUnsure: true) => _maybeLost,
        _ => refusal,
      },
    );
  }

  /// Without an [error] the server has the pair on the list [to] now.
  static PairDecision _afterAnswer(
    PairDecision decision,
    DuplicatePairStatus to,
    Object? error,
  ) {
    if (error == null) return decision._answered(confirmed: to);
    if (error is ApiException && error.errorCode == 'pair_not_found') {
      return decision._answered(confirmed: null);
    }
    return decision._answered(
      confirmed: decision.confirmed,
      isUnsure: decision.isUnsure || _isLostAnswer(error),
    );
  }

  /// Ends the decision [number] on a pair with what came of it. Of a pair that
  /// was decided on again, only what that comes to counts, unless the server
  /// does not know the pair.
  void _end(String key, int number, PairDecision now, {String? failure}) {
    final isOver = _decided[key]!.number == number || now.confirmed == null;
    _put(key, isOver ? now._ended() : now);
    if (failure != null && isOver) {
      ref.read(effectsCommandsProvider).showToast(ToastMessage(failure));
    }
  }

  Future<void> _request(DuplicatePairDto pair, DuplicatePairStatus to) {
    final api = ref.read(duplicatePairsApiProvider);
    return switch (to) {
      DuplicatePairStatus.open => api.restorePair(pair.uuidA, pair.uuidB),
      DuplicatePairStatus.dismissed => api.dismissPair(pair.uuidA, pair.uuidB),
    };
  }

  /// Whether the server may have carried it out all the same.
  static bool _isLostAnswer(Object error) =>
      error is NetworkException ||
      error is FormatException ||
      error is MalformedBodyException ||
      error is ApiException &&
          error.servedBy == null &&
          _gatewayFailures.contains(error.statusCode);

  /// What a proxy answers when it got no answer from the server.
  static const _gatewayFailures = {502, 504};

  void _put(String key, PairDecision decision) =>
      state = Map.unmodifiable({...state, key: decision});
}

final duplicatesDecisionsProvider =
    NotifierProvider<DuplicatesDecisions, Map<String, PairDecision>>(
      DuplicatesDecisions.new,
    );

final duplicatesDecisionCommandsProvider = Provider<DuplicatesDecisionCommands>(
  (ref) => ref.watch(duplicatesDecisionsProvider.notifier),
);
