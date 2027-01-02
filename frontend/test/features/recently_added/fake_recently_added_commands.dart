import 'dart:ui' show Rect;

import 'package:frontend/features/item_menu/item_menu_viewmodel.dart';
import 'package:frontend/features/recently_added/recently_added_viewmodel.dart';
import 'package:frontend/models/library_sort.dart';
import 'package:frontend/models/media_kind.dart';

/// Records every command a view of what was added lately sends, for widget
/// tests that override `recentlyAddedCommandsProvider` or that of Home's
/// section.
class FakeRecentlyAddedCommands implements RecentlyAddedCommands {
  final calls = <String>[];

  /// The place given with each command that opens a menu, in order.
  final anchors = <Rect>[];

  void _menu(String call, Rect anchor) {
    anchors.add(anchor);
    calls.add(call);
  }

  @override
  void pressTab(MediaKind? tab) => calls.add('tab ${tab?.name ?? 'all'}');

  @override
  void pressSeeAll(MediaKind kind) => calls.add('see all ${kind.name}');

  @override
  void chooseSort(LibrarySort sort) => calls.add('sort ${sort.name}');

  @override
  void pressDownloaded() => calls.add('downloaded');

  @override
  void setDownloadedOnly(bool value) => calls.add('downloaded only $value');

  @override
  void pressPlayAll() => calls.add('play all');

  @override
  void pressShuffleAll() => calls.add('shuffle all');

  @override
  Future<void> pressRefresh() async => calls.add('refresh');

  @override
  void pressSettings() => calls.add('settings');

  @override
  void retry() => calls.add('retry');

  @override
  void loadMore() => calls.add('load more');

  @override
  void tapRow(MediaKind kind, String id) => calls.add('tap ${kind.name} $id');

  @override
  void longPressRow(MediaKind kind, String id, Rect anchor) =>
      _menu('long press ${kind.name} $id', anchor);

  @override
  void rightClickRow(MediaKind kind, String id, Rect anchor) =>
      _menu('right click ${kind.name} $id', anchor);

  @override
  void pressRowMore(MediaKind kind, String id, Rect anchor) =>
      _menu('row more ${kind.name} $id', anchor);

  @override
  void pressRowAction(MediaKind kind, String id, ItemActionKind action) =>
      calls.add('row action ${kind.name} $id ${action.name}');

  @override
  void pressRowDownload(MediaKind kind, String id) =>
      calls.add('row download ${kind.name} $id');
}
