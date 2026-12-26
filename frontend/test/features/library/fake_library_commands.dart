import 'dart:async';
import 'dart:ui' show Rect;

import 'package:frontend/features/item_menu/item_menu_viewmodel.dart';
import 'package:frontend/features/library/library_viewmodel.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/library_sort.dart';
import 'package:frontend/models/media_kind.dart';

/// Records every command a view of the library sends, for widget tests that
/// override `libraryCommandsProvider`.
class FakeLibraryCommands implements LibraryCommands {
  final calls = <String>[];

  /// When set, [pressRefresh] waits for it.
  Completer<void>? refreshGate;

  /// The place given with each command that opens a menu, in order.
  final anchors = <Rect>[];

  void _menu(String call, Rect anchor) {
    anchors.add(anchor);
    calls.add('$call $anchor');
  }

  @override
  void openWith(OpenLibrary library) =>
      calls.add('open with ${library.fields}');

  @override
  void pressAction(PageAction action) => calls.add('action ${action.name}');

  @override
  void pressPickFilter() => calls.add('pick filter');

  @override
  void pressDownloadPicked() => calls.add('download picked');

  @override
  void pressDownloadPickedQuality() => calls.add('download picked quality');

  @override
  void pressConvertPicked() => calls.add('convert picked');

  @override
  void pressCancelPick() => calls.add('cancel pick');

  @override
  void pressTab(MediaKind tab) => calls.add('tab ${tab.name}');

  @override
  void chooseSort(LibrarySort sort) => calls.add('sort ${sort.name}');

  @override
  void changeSearchText(String text) => calls.add('change search text $text');

  @override
  void submitSearchText(String text) => calls.add('submit search text $text');

  @override
  void clearSearchText() => calls.add('clear search text');

  @override
  void pressDownloaded() => calls.add('downloaded');

  @override
  void pressPlayAll() => calls.add('play all');

  @override
  void pressShuffleAll() => calls.add('shuffle all');

  @override
  void pressShuffleLibrary() => calls.add('shuffle library');

  @override
  void pressPlayArtist(String id) => calls.add('play artist $id');

  @override
  void pressShuffleArtist(String id) => calls.add('shuffle artist $id');

  @override
  Future<void> pressRefresh() async {
    calls.add('refresh');
    await refreshGate?.future;
  }

  @override
  void pressSettings() => calls.add('settings');

  @override
  void retry() => calls.add('retry');

  @override
  void loadMore() => calls.add('load more');

  @override
  void pressSelect() => calls.add('select');

  @override
  void pressPlaySelected() => calls.add('play selected');

  @override
  void pressPlaySelectedNext() => calls.add('play selected next');

  @override
  void pressAddSelectedToQueue() => calls.add('add selected to queue');

  @override
  void pressDeleteSelectedDownloads() => calls.add('delete selected downloads');

  @override
  void tapRow(String id) => calls.add('tap row $id');

  @override
  void longPressRow(String id, Rect anchor) =>
      _menu('long press row $id', anchor);

  @override
  void rightClickRow(String id, Rect anchor) =>
      _menu('right click row $id', anchor);

  @override
  void pressRowMore(String id, Rect anchor) => _menu('row more $id', anchor);

  @override
  void pressRowAction(String id, ItemActionKind action) =>
      calls.add('row action $id ${action.name}');

  @override
  void pressRowDownload(String id) => calls.add('row download $id');
}
