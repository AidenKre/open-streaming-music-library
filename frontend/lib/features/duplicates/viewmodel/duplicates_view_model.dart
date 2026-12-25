import 'package:frontend/features/duplicates/viewmodel/duplicates_commands.dart';
import 'package:frontend/features/duplicates/viewmodel/duplicates_state.dart';
import 'package:frontend/models/app/view_model.dart';
import 'package:frontend/models/duplicate_pair_status.dart';
import 'package:riverpod/riverpod.dart';

class DuplicatesViewModel extends ViewModel<DuplicatesState>
    implements DuplicatesCommands {
  @override
  DuplicatesState build() => throw UnimplementedError();

  @override
  void setFilter(DuplicatePairStatus filter) => throw UnimplementedError();

  @override
  void pressPrevious() => throw UnimplementedError();

  @override
  void pressNext() => throw UnimplementedError();

  @override
  void pressSetAside(String id) => throw UnimplementedError();

  @override
  void pressRestore(String id) => throw UnimplementedError();

  @override
  void pressRefresh() => throw UnimplementedError();

  @override
  void retry() => throw UnimplementedError();
}

final duplicatesStateProvider =
    NotifierProvider.autoDispose<DuplicatesViewModel, DuplicatesState>(
      DuplicatesViewModel.new,
    );

final duplicatesCommandsProvider = Provider.autoDispose<DuplicatesCommands>(
  (ref) => ref.watch(duplicatesStateProvider.notifier),
);
