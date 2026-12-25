import 'dart:ui' show Rect;

import 'package:frontend/features/item_menu/item_menu_viewmodel.dart';
import 'package:frontend/features/recently_played/viewmodel/recently_played_commands.dart';
import 'package:frontend/features/recently_played/viewmodel/recently_played_place.dart';
import 'package:frontend/features/recently_played/viewmodel/recently_played_state.dart';
import 'package:frontend/models/app/view_model.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:riverpod/riverpod.dart';

/// The lists of what was played, for one place.
class RecentlyPlayedViewModel extends ViewModel<RecentlyPlayedState>
    implements RecentlyPlayedCommands {
  RecentlyPlayedViewModel(this.place);

  final RecentlyPlayedPlace place;

  @override
  RecentlyPlayedState build() => throw UnimplementedError();

  @override
  void takeSnapshot() => throw UnimplementedError();

  @override
  void setDownloadedOnly(bool value) => throw UnimplementedError();

  @override
  void pressDownloaded() => throw UnimplementedError();

  @override
  void pressRefresh() => throw UnimplementedError();

  @override
  void pressSettings() => throw UnimplementedError();

  @override
  void pressPlay() => throw UnimplementedError();

  @override
  void pressShuffle() => throw UnimplementedError();

  @override
  void pressSeeAll(MediaKind kind) => throw UnimplementedError();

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
}

final recentlyPlayedStateProvider = NotifierProvider.autoDispose
    .family<RecentlyPlayedViewModel, RecentlyPlayedState, RecentlyPlayedPlace>(
      RecentlyPlayedViewModel.new,
    );

final recentlyPlayedCommandsProvider = Provider.autoDispose
    .family<RecentlyPlayedCommands, RecentlyPlayedPlace>(
      (ref, place) => ref.watch(recentlyPlayedStateProvider(place).notifier),
    );
