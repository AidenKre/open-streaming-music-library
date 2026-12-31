import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/api/api_client_provider.dart';
import 'package:frontend/features/auth/auth.dart';
import 'package:frontend/models/app/confirm_prompt.dart';
import 'package:frontend/services/allowed_motion.dart';
import 'package:frontend/services/session_service.dart';
import 'package:http/testing.dart';

import '../../../helpers/fake_session_service.dart';
import '../../../helpers/signed_in_app.dart';
import '../../../helpers/test_credentials.dart';
import '../../../helpers/test_database.dart';
import '../../../ui/browse_harness.dart';
import 'auth_stage.dart' show storedServers;

const _still = AllowedMotion(
  rain: false,
  animations: false,
  visualizer: false,
  reduceMotion: ReduceMotion.chosenByUser,
);

/// Stands for the signed-in app where a test needs no page of it.
const signedInMarker = 'the signed-in app';

/// The gate and the app behind it over a scripted session. The providers are
/// built anew where the model would build them.
class GatedApp {
  GatedApp._(this.tester, this.service);

  static Future<GatedApp> show(
    WidgetTester tester, {
    SessionStartKind kind = SessionStartKind.online,
    Widget? root,
    ServerBlockedReason blocked = ServerBlockedReason.none,
    List<Override> overrides = const [],
  }) async {
    storedServers(const []);
    final db = testDatabase(closeAtEnd: false);
    final harness = await tester.runAsync(() => BrowseHarness.create(db));
    addTearDown(() async {
      await harness!.dispose();
      await db.close();
    });
    final service = FakeSessionService(
      start: SessionStart(kind, serverUrl: _urlOf(kind)),
    )..blocked.value = blocked;
    final builds = ValueNotifier(0);
    service.onRebuild = () {
      harness!.audio = RecordingAudio();
      builds.value++;
    };
    await tester.pumpWidget(
      ValueListenableBuilder(
        valueListenable: builds,
        builder: (_, build, _) => KeyedSubtree(
          key: ValueKey(build),
          child: harness!.wrap(
            signInGate(
              root:
                  root ??
                  const Center(
                    child: Text(
                      signedInMarker,
                      textDirection: TextDirection.ltr,
                    ),
                  ),
            ),
            overrides: [
              apiClientProvider.overrideWithValue(
                testApiClient(
                  _urlOf(kind) ?? '',
                  MockClient((_) async => fail('the app sends nothing')),
                ),
              ),
              credentialStoreTestOverride(),
              sessionServiceProvider.overrideWithValue(service),
              // Still, so that the pages before the app come to rest.
              allowedMotionProvider.overrideWithValue(_still),
              ...overrides,
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return GatedApp._(tester, service);
  }

  static String? _urlOf(SessionStartKind kind) => switch (kind) {
    SessionStartKind.serverAddress => null,
    _ => 'https://music.example.net',
  };

  final WidgetTester tester;
  final FakeSessionService service;

  ProviderContainer get container =>
      ProviderScope.containerOf(tester.element(find.byType(AuthGate)));

  /// Whether the signed-in app is in the tree, which it is only while a session
  /// is open.
  bool get isOpen => find.byType(AuthPages).evaluate().isEmpty;

  /// The title of the question that is open, or null.
  String? get question => container.read(activePromptProvider)?.title;

  /// The next build of the providers launches into [kind].
  void thenLaunches(SessionStartKind kind) =>
      service.start = SessionStart(kind, serverUrl: _urlOf(kind));
}
