import 'dart:ui' show Rect;

import 'package:frontend/features/album/viewmodel/album_commands.dart';
import 'package:frontend/features/album/viewmodel/album_state.dart';
import 'package:frontend/features/item_menu/item_menu_viewmodel.dart';
import 'package:frontend/models/app/view_model.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:riverpod/riverpod.dart';

/// The page of one album. It lives as long as the page is open on some tab.
class AlbumViewModel extends ViewModel<AlbumState> implements AlbumCommands {
  AlbumViewModel(this.album);

  final AlbumScope album;

  @override
  AlbumState build() => throw UnimplementedError();

  @override
  void pressPlay() => throw UnimplementedError();

  @override
  void pressShuffle() => throw UnimplementedError();

  @override
  void pressPlayNext() => throw UnimplementedError();

  @override
  void pressAddToQueue() => throw UnimplementedError();

  @override
  void pressDownload() => throw UnimplementedError();

  @override
  void pressDeleteDownloads() => throw UnimplementedError();

  @override
  void pressSelect() => throw UnimplementedError();

  @override
  void pressArtist() => throw UnimplementedError();

  @override
  void pressMore(Rect anchor) => throw UnimplementedError();

  @override
  void pressRefresh() => throw UnimplementedError();

  @override
  void pressSettings() => throw UnimplementedError();

  @override
  void retry() => throw UnimplementedError();

  @override
  void loadMore() => throw UnimplementedError();

  @override
  void tapRow(String id) => throw UnimplementedError();

  @override
  void longPressRow(String id, Rect anchor) => throw UnimplementedError();

  @override
  void rightClickRow(String id, Rect anchor) => throw UnimplementedError();

  @override
  void pressRowMore(String id, Rect anchor) => throw UnimplementedError();

  @override
  void pressRowAction(String id, ItemActionKind action) =>
      throw UnimplementedError();

  @override
  void pressRowDownload(String id) => throw UnimplementedError();
}

final albumStateProvider = NotifierProvider.autoDispose
    .family<AlbumViewModel, AlbumState, AlbumScope>(AlbumViewModel.new);

final albumCommandsProvider = Provider.autoDispose
    .family<AlbumCommands, AlbumScope>(
      (ref, album) => ref.watch(albumStateProvider(album).notifier),
    );
