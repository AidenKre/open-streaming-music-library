import 'package:flutter/foundation.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/toast_message.dart';
import 'package:frontend/models/app/value_equal.dart';
import 'package:riverpod/riverpod.dart';

/// A one-shot thing for the app root to do.
sealed class Effect extends ValueEqual {
  const Effect();
}

final class DestinationEffect extends Effect {
  const DestinationEffect(this.destination);

  final Destination destination;

  @override
  List<Object?> get fields => [destination];
}

final class ToastEffect extends Effect {
  const ToastEffect(this.toast);

  final ToastMessage toast;

  @override
  List<Object?> get fields => [toast];
}

/// One entry of the queue. [id] is never reused, so two equal effects stay two
/// entries and a late acknowledgement cannot remove a newer one.
@immutable
final class QueuedEffect {
  const QueuedEffect(this.id, this.effect);

  final int id;
  final Effect effect;
}

abstract interface class EffectsCommands {
  void open(Destination destination);

  void showToast(ToastMessage toast);

  /// Removes the effect the host has consumed. False when [id] is not queued.
  bool acknowledge(int id);
}

/// The unacknowledged effects, oldest first. They wait here until a host
/// takes them, so none is lost before one is mounted. One that comes after the
/// queue itself was disposed is dropped: no host is left to take it.
class EffectsQueue extends Notifier<List<QueuedEffect>>
    implements EffectsCommands {
  int _lastId = 0;

  @override
  List<QueuedEffect> build() => const [];

  @override
  void open(Destination destination) =>
      _enqueue(DestinationEffect(destination));

  @override
  void showToast(ToastMessage toast) => _enqueue(ToastEffect(toast));

  @override
  bool acknowledge(int id) {
    if (!state.any((queued) => queued.id == id)) return false;
    state = [
      for (final queued in state)
        if (queued.id != id) queued,
    ];
    return true;
  }

  void _enqueue(Effect effect) {
    if (!ref.mounted) return;
    _lastId++;
    state = [...state, QueuedEffect(_lastId, effect)];
  }
}

final effectsQueueProvider = NotifierProvider<EffectsQueue, List<QueuedEffect>>(
  EffectsQueue.new,
);

final effectsCommandsProvider = Provider<EffectsCommands>(
  (ref) => ref.watch(effectsQueueProvider.notifier),
);
