import 'dart:ui' show Rect;

import 'package:frontend/features/item_menu/item_menu_viewmodel.dart';
import 'package:frontend/features/recently_added/viewmodel/recently_added_commands.dart';
import 'package:frontend/features/recently_added/viewmodel/recently_added_state.dart';
import 'package:frontend/models/app/view_model.dart';
import 'package:frontend/models/library_sort.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:riverpod/riverpod.dart';

/// What was added to the library lately.
class RecentlyAddedViewModel extends ViewModel<RecentlyAddedState>
    implements RecentlyAddedCommands {
  /// A page, which lives as long as it is open on some tab.
  RecentlyAddedViewModel.ofPage(RecentlyAddedPageKey page) : _page = page;

  /// Home's section: the first rows of the list of tracks. It lives as long as
  /// the session.
  RecentlyAddedViewModel.ofHomeSection() : _page = null;

  /// Null for Home's section.
  final RecentlyAddedPageKey? _page;

  @override
  RecentlyAddedState build() => throw UnimplementedError('$_page');

  @override
  void pressTab(MediaKind? tab) => throw UnimplementedError();

  @override
  void pressSeeAll(MediaKind kind) => throw UnimplementedError();

  @override
  void chooseSort(LibrarySort sort) => throw UnimplementedError();

  @override
  void pressDownloaded() => throw UnimplementedError();

  @override
  void setDownloadedOnly(bool value) => throw UnimplementedError();

  @override
  void pressPlayAll() => throw UnimplementedError();

  @override
  void pressShuffleAll() => throw UnimplementedError();

  @override
  void pressRefresh() => throw UnimplementedError();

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

final recentlyAddedStateProvider = NotifierProvider.autoDispose
    .family<RecentlyAddedViewModel, RecentlyAddedState, RecentlyAddedPageKey>(
      RecentlyAddedViewModel.ofPage,
    );

final recentlyAddedCommandsProvider = Provider.autoDispose
    .family<RecentlyAddedCommands, RecentlyAddedPageKey>(
      (ref, page) => ref.watch(recentlyAddedStateProvider(page).notifier),
    );

final recentlyAddedSectionStateProvider =
    NotifierProvider<RecentlyAddedViewModel, RecentlyAddedState>(
      RecentlyAddedViewModel.ofHomeSection,
    );

final recentlyAddedSectionCommandsProvider = Provider<RecentlyAddedCommands>(
  (ref) => ref.watch(recentlyAddedSectionStateProvider.notifier),
);
