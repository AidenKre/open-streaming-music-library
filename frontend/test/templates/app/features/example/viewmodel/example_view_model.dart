import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/effects_queue.dart';
import 'package:frontend/models/app/keep_while_open.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/app/view_model.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/ui/album_summary.dart';
import 'package:frontend/models/ui/album_ui.dart';
import 'package:frontend/providers/providers.dart';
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
  ExampleState build() {
    keepWhileOpen(ref, OpenAlbum(album));
    return _stateOf(ref.watch(albumSummaryProvider(album)));
  }

  @override
  void pressArtist() {
    if (state.artist == null) return;
    ref.read(effectsCommandsProvider).open(OpenArtist(album.artist));
  }

  @override
  void retry() {
    if (state.status is! ErrorStatus) return;
    ref.invalidate(albumSummaryProvider(album));
  }
}

/// A read that fails after one that did not leaves the album on the page.
ExampleState _stateOf(AsyncValue<AlbumSummary?> read) => switch (read.value) {
  AlbumSummary(:final album, :final trackCount) => ExampleState(
    status: const ReadyStatus(),
    title: albumDetailTitle(album),
    artist: album.artist,
    trackCount: trackCount,
  ),
  null when read.isGone => const ExampleState(
    status: EmptyStatus(message: exampleGoneMessage),
  ),
  null when read.hasError => const ExampleState(
    status: ErrorStatus(message: exampleLoadFailedMessage, canRetry: true),
  ),
  null => const ExampleState(status: LoadingStatus()),
};

final exampleStateProvider = NotifierProvider.autoDispose
    .family<ExampleViewModel, ExampleState, AlbumScope>(ExampleViewModel.new);

final exampleCommandsProvider = Provider.autoDispose
    .family<ExampleCommands, AlbumScope>(
      (ref, album) => ref.watch(exampleStateProvider(album).notifier),
    );
