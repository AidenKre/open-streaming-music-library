import 'dart:ui' show Rect;

import 'package:frontend/features/artist/viewmodel/artist_commands.dart';
import 'package:frontend/features/artist/viewmodel/artist_state.dart';
import 'package:frontend/features/item_menu/item_menu_viewmodel.dart';
import 'package:frontend/models/app/view_model.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/library_sort.dart';
import 'package:riverpod/riverpod.dart';

/// The page of one artist. It lives as long as the page is open on some tab.
class ArtistViewModel extends ViewModel<ArtistState> implements ArtistCommands {
  ArtistViewModel(this.artist);

  final ArtistScope artist;

  @override
  ArtistState build() => throw UnimplementedError();

  @override
  void setSection(ArtistSection section) => throw UnimplementedError();

  @override
  void setSort(LibrarySort sort) => throw UnimplementedError();

  @override
  bool pressBack() => throw UnimplementedError();

  @override
  void pressPlay() => throw UnimplementedError();

  @override
  void pressShuffle() => throw UnimplementedError();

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
  void pressAlbum(String id) => throw UnimplementedError();

  @override
  void pressPlayAlbum(String id) => throw UnimplementedError();

  @override
  void tapTrack(ArtistSection section, String id) => throw UnimplementedError();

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

final artistStateProvider = NotifierProvider.autoDispose
    .family<ArtistViewModel, ArtistState, ArtistScope>(ArtistViewModel.new);

final artistCommandsProvider = Provider.autoDispose
    .family<ArtistCommands, ArtistScope>(
      (ref, artist) => ref.watch(artistStateProvider(artist).notifier),
    );
