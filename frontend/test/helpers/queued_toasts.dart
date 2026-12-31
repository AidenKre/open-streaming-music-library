import 'package:frontend/models/app/effects_queue.dart';
import 'package:frontend/models/app/toast_message.dart';
import 'package:riverpod/riverpod.dart';

/// The toasts on the effects queue of [container], oldest first.
List<ToastMessage> queuedToasts(ProviderContainer container) => [
  for (final queued in container.read(effectsQueueProvider))
    (queued.effect as ToastEffect).toast,
];
