import 'package:frontend/features/queue/viewmodel/queue_commands.dart';
import 'package:frontend/models/app/view_model.dart';
import 'package:riverpod/riverpod.dart';

/// Whether the docked panel is open. Kept nowhere: it starts closed.
class QueueDockedViewModel extends ViewModel<bool>
    implements QueueDockCommands {
  @override
  bool build() => throw UnimplementedError();

  @override
  void toggleDocked() => throw UnimplementedError();
}

final queueDockedProvider = NotifierProvider<QueueDockedViewModel, bool>(
  QueueDockedViewModel.new,
);

final queueDockCommandsProvider = Provider<QueueDockCommands>(
  (ref) => ref.watch(queueDockedProvider.notifier),
);
