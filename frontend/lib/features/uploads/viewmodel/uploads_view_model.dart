import 'package:frontend/features/uploads/viewmodel/uploads_commands.dart';
import 'package:frontend/features/uploads/viewmodel/uploads_state.dart';
import 'package:frontend/models/app/view_model.dart';
import 'package:frontend/models/upload_filter.dart';
import 'package:riverpod/riverpod.dart';

class UploadsViewModel extends ViewModel<UploadsState>
    implements UploadsCommands {
  @override
  UploadsState build() => throw UnimplementedError();

  @override
  void setPageVisible(Object page, {required bool isVisible}) =>
      throw UnimplementedError();

  @override
  void chooseFilter(UploadFilter filter) => throw UnimplementedError();

  @override
  void pressTryAgain() => throw UnimplementedError();

  @override
  void pressRowAction(String id, UploadRowAction action) =>
      throw UnimplementedError();
}

final uploadsStateProvider =
    NotifierProvider.autoDispose<UploadsViewModel, UploadsState>(
      UploadsViewModel.new,
    );

final uploadsCommandsProvider = Provider.autoDispose<UploadsCommands>(
  (ref) => ref.watch(uploadsStateProvider.notifier),
);
