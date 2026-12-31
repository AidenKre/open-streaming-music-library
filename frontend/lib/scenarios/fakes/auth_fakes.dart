import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:frontend/database/database.dart' show DatabaseVersionRefused;
import 'package:frontend/models/app/known_server.dart';
import 'package:frontend/models/app/server_answer.dart';
import 'package:frontend/services/clock.dart';
import 'package:frontend/services/local_reset_service.dart';
import 'package:frontend/services/session/known_servers.dart';
import 'package:frontend/services/session/server_address.dart';
import 'package:frontend/services/session_service.dart';

const scenarioServer = 'https://music.example.net';

/// A session with made-up servers. An `http://` address is refused, any other
/// leads to the sign-in page, and every password is wrong. A reset leaves some
/// data behind where [isResetPartial].
class ScenarioSessionService implements SessionService {
  ScenarioSessionService({
    this.start = const SessionStart(SessionStartKind.serverAddress),
    this.isAcceptingAccounts = true,
    this.databaseVersions,
    this.isResetPartial = false,
    ServerBlockedReason blocked = ServerBlockedReason.none,
  }) : serverBlocked = ValueNotifier(blocked);

  final SessionStart start;
  final bool isAcceptingAccounts;

  /// The version of the database and that of this build, where the launch is to
  /// refuse the database.
  final ({int found, int expected})? databaseVersions;
  final bool isResetPartial;

  @override
  final ValueNotifier<ServerBlockedReason> serverBlocked;

  @override
  Future<SessionStart> resumeSavedSession() async {
    if (databaseVersions case (:final found, :final expected)) {
      throw DatabaseVersionRefused(found, expected);
    }
    return start;
  }

  @override
  Future<List<String>> pendingLossSummaries() async => const [
    '2 unsent uploads',
  ];

  @override
  Future<LocalResetException?> resetLocalData() async => isResetPartial
      ? LocalResetException([
          LocalResetFailure(
            SessionService,
            StateError('made up'),
            StackTrace.empty,
          ),
        ])
      : null;

  @override
  Future<void> logout({bool keepUnsent = false}) async {}

  @override
  Future<void> forgetStoredSignIn() async {}

  @override
  Future<ConnectOutcome> connect(String url) async => url.startsWith('http://')
      ? const ConnectFailed(httpsRequiredMessage)
      : ConnectSucceeded(url);

  @override
  Future<ServerAnswer?> askServer(String typed) async => ServerAnswered(
    const Duration(milliseconds: 38),
    signupEnabled: isAcceptingAccounts,
  );

  @override
  Future<SignInOutcome> login(String username, String password) async =>
      const SignInFailed('Wrong username or password.');

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _ScenarioKnownServers implements KnownServers {
  @override
  Future<List<KnownServer>> read() async => [
    KnownServer(
      scenarioServer,
      signedInAtUtcMs: DateTime.utc(2026, 12, 3, 18, 4).millisecondsSinceEpoch,
    ),
    KnownServer(
      'https://home.example.org',
      signedInAtUtcMs: DateTime.utc(
        2026,
        10,
        12,
        20,
        31,
      ).millisecondsSinceEpoch,
    ),
  ];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// The model of the pages before the app is open.
List<Override> authOverrides(ScenarioSessionService session) => [
  sessionServiceProvider.overrideWithValue(session),
  knownServersProvider.overrideWithValue(_ScenarioKnownServers()),
  zoneOffsetProvider.overrideWithValue((_) => Duration.zero),
];
