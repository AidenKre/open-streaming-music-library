import 'package:frontend/features/get_info/viewmodel/get_info_commands.dart';
import 'package:frontend/features/get_info/viewmodel/get_info_state.dart';
import 'package:frontend/models/app/view_model.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:riverpod/riverpod.dart';

/// The Get info page of one track. It lives as long as the page is open on some
/// tab.
class GetInfoViewModel extends ViewModel<GetInfoState>
    implements GetInfoCommands {
  GetInfoViewModel(this.opened);

  /// The track as it was when the page was opened.
  final TrackScope opened;

  @override
  GetInfoState build() => throw UnimplementedError();

  @override
  void pressEdit() => throw UnimplementedError();

  @override
  void pressCancel() => throw UnimplementedError();

  @override
  void changeTag(String key, Object? value) => throw UnimplementedError();

  @override
  void setWritesFile({required bool writesFile}) => throw UnimplementedError();

  @override
  void pressSave() => throw UnimplementedError();

  @override
  void pressConvert() => throw UnimplementedError();

  @override
  bool pressBack() => throw UnimplementedError();
}

final getInfoStateProvider = NotifierProvider.autoDispose
    .family<GetInfoViewModel, GetInfoState, TrackScope>(GetInfoViewModel.new);

final getInfoCommandsProvider = Provider.autoDispose
    .family<GetInfoCommands, TrackScope>(
      (ref, opened) => ref.watch(getInfoStateProvider(opened).notifier),
    );
