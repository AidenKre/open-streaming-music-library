import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:frontend/models/app/known_server.dart';
import 'package:frontend/models/app/server_answer.dart';
import 'package:frontend/services/clock.dart';
import 'package:frontend/services/session/known_servers.dart';
import 'package:frontend/services/session/server_address.dart';
import 'package:frontend/services/session_service.dart';

const scenarioServer = 'https://music.example.net';

/// A session with made-up servers. An `http://` address is refused, the first
/// server above is reached but not saved, another one signs in, and every
/// password is wrong.
class ScenarioSessionService implements SessionService {
  ScenarioSessionService({
    this.start = const SessionStart(SessionStartKind.serverAddress),
    this.isAcceptingAccounts = true,
  });

  final SessionStart start;
  final bool isAcceptingAccounts;

  @override
  final ValueNotifier<ServerBlockedReason> serverBlocked = ValueNotifier(
    ServerBlockedReason.none,
  );

  @override
  Future<SessionStart> resumeSavedSession() async => start;

  @override
  Future<ConnectOutcome> connect(String url) async => switch (url) {
    _ when url.startsWith('http://') => const ConnectFailed(
      httpsRequiredMessage,
    ),
    scenarioServer => const ConnectFailed(connectNotSavedMessage),
    _ => const ConnectSucceeded(scenarioServer),
  };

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
