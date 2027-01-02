import 'dart:ui' show Rect;

import 'package:frontend/features/item_menu/item_menu_viewmodel.dart';
import 'package:frontend/features/recently_played/recently_played_viewmodel.dart';
import 'package:frontend/models/media_kind.dart';

/// Records every command sent to one place of recently played, for tests that
/// override `recentlyPlayedCommandsProvider`.
class FakeRecentlyPlayedCommands implements RecentlyPlayedCommands {
  final calls = <String>[];

  /// The place given with each command that opens a menu, in order.
  final anchors = <Rect>[];

  void _menu(String call, Rect anchor) {
    anchors.add(anchor);
    calls.add('$call $anchor');
  }

  @override
  void takeSnapshot() => calls.add('take snapshot');

  @override
  void setDownloadedOnly(bool value) => calls.add('downloaded only $value');

  @override
  void pressDownloaded() => calls.add('downloaded');

  @override
  Future<void> pressRefresh() async => calls.add('refresh');

  @override
  void pressSettings() => calls.add('settings');

  @override
  void pressPlay() => calls.add('play');

  @override
  void pressShuffle() => calls.add('shuffle');

  @override
  void pressSeeAll(MediaKind kind) => calls.add('see all ${kind.name}');

  @override
  void retry() => calls.add('retry');

  @override
  void loadMore() => calls.add('load more');

  @override
  void tapRow(MediaKind kind, String id) =>
      calls.add('tap row ${kind.name} $id');

  @override
  void longPressRow(MediaKind kind, String id, Rect anchor) =>
      _menu('long press row ${kind.name} $id', anchor);

  @override
  void rightClickRow(MediaKind kind, String id, Rect anchor) =>
      _menu('right click row ${kind.name} $id', anchor);

  @override
  void pressRowMore(MediaKind kind, String id, Rect anchor) =>
      _menu('row more ${kind.name} $id', anchor);

  @override
  void pressRowAction(MediaKind kind, String id, ItemActionKind action) =>
      calls.add('row action ${kind.name} $id ${action.name}');
}
