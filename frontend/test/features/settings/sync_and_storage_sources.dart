import 'dart:async';

import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/providers/cover_art_cache_manager.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/services/cover_cache.dart';
import 'package:frontend/services/history/history_diagnostics.dart';

import '../../helpers/steered_cover_cache.dart';
import '../../helpers/stub_track_sync.dart';
import '../../helpers/test_offline.dart';

/// What the rows of Sync & storage are made from, for the test to steer: the
/// library sync, the offline flag, the history sync and the cover cache.
class SyncAndStorageSources {
  SyncAndStorageSources({
    SyncLine line = const NoSyncLine(),
    bool offline = false,
    HistoryDiagnostics? history,
    this.hasCoverCache = true,
    this.diskCache,
  }) : library = RecordingTrackSync(initial: TrackSyncState(library: line)),
       offline = TestOffline(offline) {
    if (history != null) this.history = history;
  }

  final RecordingTrackSync library;
  final TestOffline offline;
  final bool hasCoverCache;
  final covers = SteeredCoverCache();

  /// Stands in for [covers] when there is one.
  final CoverDiskCache? diskCache;
  final _history = StreamController<HistoryDiagnostics>(sync: true);

  /// Not known until it is set.
  set history(HistoryDiagnostics value) => _history.add(value);

  List<Override> get overrides => [
    trackSyncProvider.overrideWith(() => library),
    offlineModeProvider.overrideWith(() => offline),
    historyDiagnosticsProvider.overrideWith((ref) => _history.stream),
    coverArtDiskCacheProvider.overrideWithValue(
      hasCoverCache ? diskCache ?? covers : null,
    ),
  ];
}
