import 'dart:ui' show Rect;

import 'package:frontend/features/item_menu/item_menu_viewmodel.dart';
import 'package:frontend/features/library/viewmodel/library_commands.dart';
import 'package:frontend/features/library/viewmodel/library_state.dart';
import 'package:frontend/models/app/view_model.dart';
import 'package:frontend/models/library_sort.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:riverpod/riverpod.dart';

/// The Library page. It is the first page of its tab, so it lives as long as
/// the session: the tab, the orders, the search text, the filter and the rows
/// stay while another page is shown.
class LibraryViewModel extends ViewModel<LibraryState>
    implements LibraryCommands {
  @override
  LibraryState build() => throw UnimplementedError();

  @override
  void pressTab(MediaKind tab) => throw UnimplementedError();

  @override
  void chooseSort(LibrarySort sort) => throw UnimplementedError();

  @override
  void changeSearchText(String text) => throw UnimplementedError();

  @override
  void submitSearchText(String text) => throw UnimplementedError();

  @override
  void clearSearchText() => throw UnimplementedError();

  @override
  void pressDownloaded() => throw UnimplementedError();

  @override
  void pressPlayAll() => throw UnimplementedError();

  @override
  void pressShuffleAll() => throw UnimplementedError();

  @override
  void pressShuffleLibrary() => throw UnimplementedError();

  @override
  void pressPlayArtist(String id) => throw UnimplementedError();

  @override
  void pressShuffleArtist(String id) => throw UnimplementedError();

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

final libraryStateProvider = NotifierProvider<LibraryViewModel, LibraryState>(
  LibraryViewModel.new,
);

final libraryCommandsProvider = Provider<LibraryCommands>(
  (ref) => ref.watch(libraryStateProvider.notifier),
);
