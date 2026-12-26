import 'dart:async';
import 'dart:ui' show Rect;

import 'package:frontend/features/artist/artist_viewmodel.dart';
import 'package:frontend/features/item_menu/item_menu_viewmodel.dart';
import 'package:frontend/models/library_sort.dart';

/// Records every command a view of an artist sends, for widget tests that
/// override `artistCommandsProvider`.
class FakeArtistCommands implements ArtistCommands {
  final calls = <String>[];

  /// When set, [pressRefresh] waits for it.
  Completer<void>? refreshGate;

  /// The place given with each command that opens a menu, in order.
  final anchors = <Rect>[];

  /// What a step back does, with its answer; null on the overview.
  bool Function()? stepBack;

  void _menu(String call, Rect anchor) {
    anchors.add(anchor);
    calls.add(call);
  }

  @override
  void setSection(ArtistSection section) =>
      calls.add('section ${section.name}');

  @override
  void setSort(LibrarySort sort) => calls.add('sort ${sort.name}');

  @override
  bool pressBack() {
    calls.add('back');
    return stepBack?.call() ?? false;
  }

  @override
  void pressPlay() => calls.add('play');

  @override
  void pressShuffle() => calls.add('shuffle');

  @override
  void pressMore(Rect anchor) => _menu('more', anchor);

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
  void pressAlbum(String id) => calls.add('album $id');

  @override
  void pressPlayAlbum(String id) => calls.add('play album $id');

  @override
  void pressPauseAlbum(String id) => calls.add('pause album $id');

  @override
  void tapTrack(ArtistSection section, String id) =>
      calls.add('tap ${section.name} $id');

  @override
  void longPressRow(String id, Rect anchor) => _menu('long press $id', anchor);

  @override
  void rightClickRow(String id, Rect anchor) =>
      _menu('right click $id', anchor);

  @override
  void pressRowMore(String id, Rect anchor) => _menu('row more $id', anchor);

  @override
  void pressRowAction(String id, ItemActionKind action) =>
      calls.add('row action $id ${action.name}');

  @override
  void pressRowDownload(String id) => calls.add('row download $id');
}
