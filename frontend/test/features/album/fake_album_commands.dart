import 'dart:ui' show Rect;

import 'package:frontend/features/album/album_viewmodel.dart';
import 'package:frontend/features/item_menu/item_menu_viewmodel.dart';

/// Records every command a view of an album sends, for widget tests that
/// override `albumCommandsProvider`.
class FakeAlbumCommands implements AlbumCommands {
  final calls = <String>[];

  /// The place given with each command that opens a menu, in order.
  final anchors = <Rect>[];

  void _menu(String call, Rect anchor) {
    anchors.add(anchor);
    calls.add('$call $anchor');
  }

  @override
  void pressPlay() => calls.add('play');

  @override
  void pressShuffle() => calls.add('shuffle');

  @override
  void pressPlayNext() => calls.add('play next');

  @override
  void pressAddToQueue() => calls.add('add to queue');

  @override
  void pressDownload() => calls.add('download');

  @override
  void pressDeleteDownloads() => calls.add('delete downloads');

  @override
  void pressSelect() => calls.add('select');

  @override
  void pressArtist() => calls.add('artist');

  @override
  void pressGetInfo() => calls.add('get info');

  @override
  void pressMore(Rect anchor) => _menu('more', anchor);

  @override
  Future<void> pressRefresh() async => calls.add('refresh');

  @override
  void pressSettings() => calls.add('settings');

  @override
  void retry() => calls.add('retry');

  @override
  void loadMore() => calls.add('load more');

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
