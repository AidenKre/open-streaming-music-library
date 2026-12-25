import 'package:frontend/features/get_info/viewmodel/get_info_collection_state.dart';
import 'package:frontend/features/get_info/viewmodel/get_info_commands.dart';
import 'package:frontend/models/app/view_model.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:riverpod/riverpod.dart';

/// The Get info page of an album or an artist. It lives as long as the page is
/// open on some tab.
class GetInfoCollectionViewModel extends ViewModel<GetInfoCollectionState>
    implements GetInfoCommands {
  GetInfoCollectionViewModel(this.opened);

  /// The album or artist the page was opened for.
  final CollectionScope opened;

  @override
  GetInfoCollectionState build() => throw UnimplementedError();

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

final getInfoCollectionStateProvider = NotifierProvider.autoDispose
    .family<
      GetInfoCollectionViewModel,
      GetInfoCollectionState,
      CollectionScope
    >(GetInfoCollectionViewModel.new);

final getInfoCollectionCommandsProvider = Provider.autoDispose
    .family<GetInfoCommands, CollectionScope>(
      (ref, opened) =>
          ref.watch(getInfoCollectionStateProvider(opened).notifier),
    );
