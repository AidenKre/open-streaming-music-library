import 'package:flutter/foundation.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/toast_message.dart';
import 'package:riverpod/riverpod.dart';

/// A one-shot thing for the app root to do. Value-equal.
@immutable
sealed class Effect {
  const Effect();
}

final class DestinationEffect extends Effect {
  const DestinationEffect(this.destination);

  final Destination destination;
}

final class ToastEffect extends Effect {
  const ToastEffect(this.toast);

  final ToastMessage toast;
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
/// takes them, so none is lost before one is mounted.
class EffectsQueue extends Notifier<List<QueuedEffect>>
    implements EffectsCommands {
  @override
  List<QueuedEffect> build() => throw UnimplementedError();

  @override
  void open(Destination destination) => throw UnimplementedError();

  @override
  void showToast(ToastMessage toast) => throw UnimplementedError();

  @override
  bool acknowledge(int id) => throw UnimplementedError();
}

final effectsQueueProvider = NotifierProvider<EffectsQueue, List<QueuedEffect>>(
  EffectsQueue.new,
);

final effectsCommandsProvider = Provider<EffectsCommands>(
  (ref) => ref.watch(effectsQueueProvider.notifier),
);
