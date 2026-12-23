import 'package:frontend/models/app/view_model.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:riverpod/riverpod.dart';

import 'example_commands.dart';
import 'example_state.dart';

/// The page of one album, which has a view model of its own. It lives as long
/// as the page is open on some tab.
class ExampleViewModel extends ViewModel<ExampleState>
    implements ExampleCommands {
  ExampleViewModel(this.album);

  final AlbumScope album;

  @override
  ExampleState build() => throw UnimplementedError();

  @override
  void pressArtist() => throw UnimplementedError();

  @override
  void retry() => throw UnimplementedError();
}

final exampleStateProvider = NotifierProvider.autoDispose
    .family<ExampleViewModel, ExampleState, AlbumScope>(ExampleViewModel.new);

final exampleCommandsProvider = Provider.autoDispose
    .family<ExampleCommands, AlbumScope>(
      (ref, album) => ref.watch(exampleStateProvider(album).notifier),
    );
