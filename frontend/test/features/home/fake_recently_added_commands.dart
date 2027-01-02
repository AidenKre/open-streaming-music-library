import 'dart:ui' show Rect;

import 'package:frontend/features/item_menu/item_menu_viewmodel.dart';
import 'package:frontend/features/recently_added/recently_added_viewmodel.dart';
import 'package:frontend/models/library_sort.dart';
import 'package:frontend/models/media_kind.dart';

/// Records the filter handed to Home's section of what was added lately, which
/// is all Home sends it.
class FakeRecentlyAddedCommands implements RecentlyAddedCommands {
  final calls = <String>[];

  @override
  void setDownloadedOnly(bool value) => calls.add('downloaded only $value');

  @override
  void pressTab(MediaKind? tab) => throw UnimplementedError();

  @override
  void pressSeeAll(MediaKind kind) => throw UnimplementedError();

  @override
  void chooseSort(LibrarySort sort) => throw UnimplementedError();

  @override
  void pressDownloaded() => throw UnimplementedError();

  @override
  void pressPlayAll() => throw UnimplementedError();

  @override
  void pressShuffleAll() => throw UnimplementedError();

  @override
  Future<void> pressRefresh() => throw UnimplementedError();

  @override
  void pressSettings() => throw UnimplementedError();

  @override
  void retry() => throw UnimplementedError();

  @override
  void loadMore() => throw UnimplementedError();

  @override
  void tapRow(MediaKind kind, String id) => throw UnimplementedError();

  @override
  void longPressRow(MediaKind kind, String id, Rect anchor) =>
      throw UnimplementedError();

  @override
  void rightClickRow(MediaKind kind, String id, Rect anchor) =>
      throw UnimplementedError();

  @override
  void pressRowMore(MediaKind kind, String id, Rect anchor) =>
      throw UnimplementedError();

  @override
  void pressRowAction(MediaKind kind, String id, ItemActionKind action) =>
      throw UnimplementedError();

  @override
  void pressRowDownload(MediaKind kind, String id) =>
      throw UnimplementedError();
}
