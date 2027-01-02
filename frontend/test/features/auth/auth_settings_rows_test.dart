import 'package:flutter_riverpod/misc.dart' show Override, ProviderListenable;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/api/api_client_provider.dart';
import 'package:frontend/features/auth/auth_viewmodel.dart';
import 'package:frontend/features/settings/settings_viewmodel.dart';
import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/models/downloads_usage.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/services/library_sync_status.dart';
import 'package:frontend/services/session_service.dart';
import 'package:http/testing.dart';

import '../../helpers/fake_session_service.dart';
import '../../helpers/shown_states.dart';
import '../../helpers/test_offline.dart';
import '../settings/settings_harness.dart';
import 'auth_harness.dart';

void main() {
  setUp(storedPreferences);

  _serverRowTests();
  _signOutTests();
  _disconnectTests();
  _resetRowTests();
}

List<Override> _surroundings({
  String url = 'https://music.example.net',
  bool offline = false,
  SyncLine line = const NoSyncLine(),
}) => [
  apiClientProvider.overrideWithValue(
    testApiClient(url, MockClient((_) async => fail('rows send nothing'))),
  ),
  offlineModeProvider.overrideWith(() => TestOffline(offline)),
  syncLineProvider.overrideWithValue(line),
];

Future<AuthHarness> _live({
  List<Override>? overrides,
  DownloadsUsage? downloads,
}) => AuthHarness.launch(
  kind: SessionStartKind.online,
  serverUrl: 'https://music.example.net',
  overrides: overrides ?? _surroundings(),
  downloads: downloads,
);

List<SettingsRow> _rows(
  AuthHarness auth,
  ProviderListenable<List<SettingsRow>> provider,
) {
  auth.container.listen(provider, (_, _) {});
  return auth.container.read(provider);
}

ActionRow _action(AuthHarness auth, String title) => _rows(
  auth,
  authServerRowsProvider,
).whereType<ActionRow>().singleWhere((row) => row.title == title);

void _serverRowTests() {
  group('the server rows', () {
    test('name the server, say it is online, and offer Sign out and then '
        'Disconnect', () async {
      final auth = await _live();
      final rows = _rows(auth, authServerRowsProvider);
      expect(
        [for (final row in rows) row.title],
        ['Server', 'Sign out', 'Disconnect'],
      );
      final server = rows.first as ServerRow;
      expect(server.address, 'music.example.net');
      expect(server.isOnline, isTrue);
    });

    test('offline, with an address that names no server, say offline and name '
        'none', () async {
      final auth = await _live(
        overrides: _surroundings(url: '', offline: true),
      );
      final server = _rows(auth, authServerRowsProvider).first as ServerRow;
      expect(server.address, isNull);
      expect(server.isOnline, isFalse);
    });

    test('reach the Settings page offline as they are', () async {
      final page = SettingsHarness(
        rows: const {
          SettingsSection.serverAndAccount: [
            ServerRow(
              id: 'serverAndAccount.server',
              title: 'Server',
              address: 'music.example.net',
              isOnline: false,
            ),
          ],
        },
      );
      await page.load();
      expect(
        page.state.serverRows.single.control,
        const ServerControl(address: 'music.example.net', isOnline: false),
      );
    });
  });
}

void _signOutTests() {
  group('the Sign out row', () {
    test('with nothing unsent asks nothing and signs out', () async {
      final auth = await _live();
      _action(auth, 'Sign out').onPressed();
      await auth.container.shows(
        authStateProvider,
        (state) => state is AuthSignIn,
      );
      expect(auth.openQuestion, isNull);
      expect(auth.service.calls, ['logout']);
    });

    test('with unsent work asks first; Cancel keeps the session, the confirm '
        'drops the work', () async {
      final auth = await _live();
      auth.service.logoutLosses = twoUnsentUploads;
      _action(auth, 'Sign out').onPressed();
      auth.cancel(await auth.question());
      expect(auth.state, isA<AuthLive>());
      expect(auth.service.calls, isEmpty);
      // The cancelled command has ended once the next event is handled.
      await Future<void>.value();
      _action(auth, 'Sign out').onPressed();
      auth.confirm(await auth.question());
      await auth.container.shows(
        authStateProvider,
        (state) => state is AuthSignIn,
      );
      expect(auth.service.calls, ['logout']);
    });
  });
}

void _disconnectTests() {
  group('the Disconnect row', () {
    test('asks Reset and disconnect?, lists what is deleted and what is lost, '
        'and resets only on the confirm', () async {
      final auth = await _live();
      auth.service.losses = const ['2 unsent uploads'];
      _action(auth, 'Disconnect').onPressed();
      final question = await auth.question();
      expect(question.title, 'Reset and disconnect?');
      final deletes = question.deletes!;
      expect(deletes.lead, 'This deletes, on this device only:');
      expect(deletes.rows, const [
        'the local library database',
        'downloaded tracks',
        'caches, the queue and playback state',
        'saved settings',
      ]);
      expect(
        deletes.note,
        'Your library on music.example.net is not touched. You will be asked '
        'for the server address again. The list of servers stays on this '
        'device.',
      );
      expect(question.body, 'These will be lost:\n2 unsent uploads');
      auth.confirm(question);
      await auth.container.shows(
        authStateProvider,
        (state) => state is AuthConnect,
      );
      expect(auth.service.calls, ['resetLocalData', 'reloadSession']);
    });

    for (final (count, bytes, row) in const [
      (70, 352000000, '70 downloaded tracks (352 MB)'),
      (1, 7000000, '1 downloaded track (7.0 MB)'),
      (70, null, '70 downloaded tracks'),
      (0, 0, 'downloaded tracks'),
    ]) {
      test('lists $count downloads of $bytes bytes as "$row"', () async {
        final auth = await _live(
          downloads: DownloadsUsage(
            trackCount: count,
            bytes: bytes,
            quality: null,
          ),
        );
        _action(auth, 'Disconnect').onPressed();
        final question = await auth.question();
        expect(question.deletes!.rows[1], row);
        expect(question.body, isEmpty);
        auth.cancel(question);
      });
    }
  });
}

void _resetRowTests() {
  group('the Reset row', () {
    for (final line in const [ServerRestoredLine(), ListensRestoredLine()]) {
      test('is there for ${line.runtimeType} and asks before it '
          'resets', () async {
        final auth = await _live(overrides: _surroundings(line: line));
        final row = _rows(auth, authResetRowsProvider).single as ActionRow;
        expect(row.title, 'Reset');
        row.onPressed();
        final question = await auth.question();
        expect(question.title, 'Reset and disconnect?');
        auth.cancel(question);
        expect(auth.service.calls, isEmpty);
      });
    }

    test('is not there while another sync, or nothing, can help', () async {
      for (final line in const [
        NoSyncLine(),
        SyncingLine(),
        SyncFailedLine(),
        SyncRefusedLine('The library folder is not usable.'),
      ]) {
        final auth = await _live(overrides: _surroundings(line: line));
        expect(_rows(auth, authResetRowsProvider), isEmpty, reason: '$line');
      }
    });
  });
}
