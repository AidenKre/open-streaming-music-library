import 'package:frontend/features/uploads/viewmodel/upload_adding_state.dart';
import 'package:frontend/features/uploads/viewmodel/uploads_commands.dart';
import 'package:frontend/models/app/view_model.dart';
import 'package:riverpod/riverpod.dart';

class UploadAddingViewModel extends ViewModel<UploadAddingState>
    implements UploadAddingCommands {
  @override
  UploadAddingState build() => throw UnimplementedError();

  @override
  void pressAddFiles() => throw UnimplementedError();

  @override
  void pressAddFolder() => throw UnimplementedError();

  @override
  void pressChooseFolder(String runId) => throw UnimplementedError();

  @override
  void pressStopReading() => throw UnimplementedError();

  @override
  void setImportWithoutReview({required bool isOn}) =>
      throw UnimplementedError();

  @override
  void confirmFolder() => throw UnimplementedError();

  @override
  void cancelFolder() => throw UnimplementedError();
}

final uploadAddingStateProvider =
    NotifierProvider.autoDispose<UploadAddingViewModel, UploadAddingState>(
      UploadAddingViewModel.new,
    );

final uploadAddingCommandsProvider = Provider.autoDispose<UploadAddingCommands>(
  (ref) => ref.watch(uploadAddingStateProvider.notifier),
);
