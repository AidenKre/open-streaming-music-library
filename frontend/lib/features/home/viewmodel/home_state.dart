import 'package:frontend/models/app/library_tool.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/models/app/value_equal.dart';
import 'package:frontend/models/library_shuffle.dart';

/// Home's own state; its sections have theirs.
final class HomeState extends ValueEqual {
  HomeState({
    required this.status,
    required this.isDownloadedOnly,
    required this.shuffleLibrary,
    required this.trackCount,
    required this.albumCount,
    required List<HomeShortcut> shortcuts,
    required this.syncLine,
    required this.canRefresh,
  }) : shortcuts = List.unmodifiable(shortcuts);

  /// What the library has to show; [ReadyStatus] shows the sections.
  final LoadStatus status;
  final bool isDownloadedOnly;

  /// Null while the library has no tracks.
  final LibraryShuffle? shuffleLibrary;

  /// Of the whole library; null until a complete sync has been made.
  final int? trackCount;

  /// As [trackCount]; a single grouping is no album.
  final int? albumCount;

  final List<HomeShortcut> shortcuts;
  final SyncLine syncLine;
  final bool canRefresh;

  @override
  List<Object?> get fields => [
    status,
    isDownloadedOnly,
    shuffleLibrary,
    trackCount,
    albumCount,
    shortcuts,
    syncLine,
    canRefresh,
  ];
}
