import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:frontend/features/settings/settings_viewmodel.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/library_tool.dart';
import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/providers/cover_art_cache_manager.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/services/cover_cache.dart';
import 'package:frontend/services/history/history_diagnostics.dart';
import 'package:frontend/services/library_sync_status.dart';
import 'package:frontend/services/library_tools.dart';
import 'package:frontend/services/live_value.dart';
import 'package:frontend/services/server_binding_gate.dart';
import 'package:frontend/services/settings_service.dart';

/// Made-up settings of this device, and the rows that features would add to the
/// Settings page for them.
///
/// Storing a setting never ends here, and until it does the page shows the new
/// value. [rows] stands for the made-up rows where it is given. The settings of
/// the device are those of [stored], where it is given. The page's own rows of
/// Sync & storage are made from [sync], which is at rest unless given.
List<Override> settingsOverrides({
  Override? rows,
  ValueNotifier<AppSettings>? stored,
  ScenarioSync? sync,
}) => [
  ...(sync ?? ScenarioSync()).overrides,
  settingsProvider.overrideWithBuild(
    (ref, _) => stored == null
        ? const AppSettings().withValue(Setting.downloadQuality, '192')
        : liveValue(ref, stored),
  ),
  sharedPreferencesProvider.overrideWith((_) => Completer<Never>().future),
  libraryToolsProvider.overrideWithValue(LibraryTool.values),
  rows ?? contributedSettingsRowsProvider.overrideWithValue(_rows),
];

/// What the rows of Sync & storage are made from, in memory: a history sync
/// that is up to date, a cover cache of 48 MB, and a library sync that only
/// waits for the check of the server.
class ScenarioSync {
  ScenarioSync({this.pendingListens = 0});

  /// The listens of this device that the server does not have yet.
  final int pendingListens;

  final _line = ValueNotifier<SyncLine>(const NoSyncLine());
  final _isOffline = ValueNotifier(false);
  final _gate = _UncheckedServer();

  /// What the library sync says from here on.
  set line(SyncLine value) => _line.value = value;

  /// The check of the server fails, and with it a sync that waits for it.
  void failCheck() => _gate._checked.complete();

  void goOffline() => _isOffline.value = true;

  List<Override> get overrides => [
    syncLineProvider.overrideWith((ref) => liveValue(ref, _line)),
    offlineModeProvider.overrideWithBuild(
      (ref, _) => liveValue(ref, _isOffline),
    ),
    serverBindingGateProvider.overrideWithValue(_gate),
    historyDiagnosticsProvider.overrideWithValue(
      AsyncData(HistoryDiagnostics(pending: pendingListens)),
    ),
    coverArtDiskCacheProvider.overrideWithValue(_ScenarioCoverCache()),
  ];
}

/// The check of a server that never becomes the verified one.
class _UncheckedServer implements ServerBindingGate {
  final _checked = Completer<void>();

  @override
  BindingGateState get state => const BindingVerifying();

  @override
  Future<void> verdictSettled() => _checked.future;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _ScenarioCoverCache implements CoverDiskCache {
  int _bytes = 48300000;

  @override
  Future<int> sizeInBytes() async => _bytes;

  @override
  Future<void> clear() async => _bytes = 0;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void _ignore() {}

final Map<SettingsSection, List<SettingsRow>> _rows = {
  SettingsSection.downloads: [
    ChoiceRow(
      Setting.downloadQuality,
      title: 'Download quality',
      subtitle: 'new downloads only',
      values: const ['original', '192'],
      labelOf: (value) => value == '192' ? '192 kbps' : 'Original (FLAC)',
    ),
    const SwitchRow(
      Setting.notifyStaleDownloads,
      title: 'Notify about changes',
      subtitle: 'When a downloaded track changes',
      keywords: ['download'],
    ),
    const ValueRow(
      id: 'downloads.size',
      title: 'On this device',
      subtitle: '70 tracks downloaded at 192 kbps',
      keywords: ['download'],
      value: '352 MB of 32 GB',
      share: 0.011,
      link: LinkRow(
        id: 'downloads.manage',
        title: 'Manage downloads',
        destination: OpenDownloads(),
      ),
    ),
  ],
  SettingsSection.home: const [
    SwitchRow(
      Setting.showRediscover,
      title: 'Rediscover',
      subtitle: 'Albums not played for a while',
    ),
  ],
  SettingsSection.syncAndStorage: const [
    LinkRow(
      id: 'notifications',
      title: 'Notifications',
      subtitle: '3 need your attention',
      destination: OpenDownloads(),
    ),
  ],
  SettingsSection.serverAndAccount: const [
    ActionRow(id: 'signOut', title: 'Sign out', onPressed: _ignore),
  ],
  SettingsSection.about: const [
    ValueRow(id: 'version', title: 'Version', value: '1.0.0'),
  ],
};
