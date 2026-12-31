import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/auth/auth.dart';
import 'package:frontend/features/auth/auth_viewmodel.dart';
import 'package:frontend/models/app/known_server.dart';
import 'package:frontend/models/app/server_answer.dart';
import 'package:frontend/services/clock.dart';
import 'package:frontend/ui/design/motion.dart';

import '../../../helpers/app_fonts.dart';
import '../../../helpers/osml_app.dart';
import '../../../helpers/osml_themes.dart';
import '../../../helpers/render_capture.dart';
import 'auth_stage.dart';

/// The pages with the sample content of the approved pictures.
void main() {
  setUpAll(loadAppFonts);

  _connectTests();
  _signInTests();
  _createTests();
}

const _server = 'music.example.net';
const _studio = KnownServer(
  'studio.example.net',
  signedInAtUtcMs: 1785661920000,
);
const _facts = ServerAnswered(Duration(milliseconds: 38), signupEnabled: true);

/// The windows of the checks: a phone, a tablet and a desktop.
const _windows = [Size(390, 844), Size(834, 1112), Size(1280, 800)];

/// The frames of the approved pictures of a page that moves.
const _motionTimes = [
  Duration.zero,
  Duration(milliseconds: 1300),
  Duration(milliseconds: 2600),
  Duration(milliseconds: 3900),
];

/// What is typed into the fields of a picture, by their labels, and the label
/// of the field that has the focus.
typedef _Typed = ({Map<String, String> texts, String? focus});

const _Typed _nothing = (texts: {}, focus: null);

/// Draws [state] for [name] in each window, after [typed] is typed, and at each
/// of [times].
Future<void> _draw(
  WidgetTester tester,
  String name,
  AuthState Function(Size window) state, {
  _Typed typed = _nothing,
  List<Size> windows = _windows,
  List<Duration> times = const [Duration.zero],
}) async {
  for (final window in windows) {
    for (final time in times) {
      final motion = times.length > 1;
      await captureRenders(
        tester,
        page: 'auth',
        state: motion ? '${name}_t${time.inMilliseconds}' : name,
        widths: [window.width],
        height: window.height,
        builder: (_) => ProviderScope(
          overrides: [
            authStateProvider.overrideWith(
              () => HeldAuthViewModel(state(window)),
            ),
            authRainProvider.overrideWithValue(true),
            zoneOffsetProvider.overrideWithValue((_) => Duration.zero),
          ],
          child: osmlApp(
            osmlThemes['dark']!,
            OsmlMotion(allowed: motion, child: const AuthPages()),
          ),
        ),
        beforeCapture: (tester) async {
          for (final MapEntry(key: label, value: text) in typed.texts.entries) {
            await tester.enterText(editableOf(label), text);
          }
          if (typed.focus case final label?) {
            await tester.tap(editableOf(label));
            await tester.pump();
            final field = tester.widget<EditableText>(editableOf(label));
            field.controller.selection = TextSelection.collapsed(
              offset: field.controller.text.length,
            );
          }
          await tester.pump();
          await tester.pump(time);
          expect(tester.takeException(), isNull);
          expect(find.byType(AuthPages), findsOneWidget);
          await tester.pump();
        },
      );
    }
  }
}

List<KnownServer> _serversIn(Size window) => [
  ...twoServers,
  if (window.width >= 1000) _studio,
];

AuthState Function(Size) _connect({
  String? error,
  String address = _server,
  bool isConnecting = false,
  ServerAnswered? facts,
  List<KnownServer> Function(Size window) servers = _serversIn,
}) =>
    (window) => AuthConnect(
      knownServers: servers(window),
      address: address,
      error: error,
      isConnecting: isConnecting,
      server: facts,
    );

const _addressFocus = (texts: <String, String>{}, focus: 'Server address');

void _connectTests() {
  testWidgets('the connect page with no server, with three, answered and '
      'refused', (tester) async {
    await _draw(
      tester,
      'first_start',
      _connect(servers: (_) => const [], address: ''),
    );
    await _draw(
      tester,
      'first_start_servers',
      _connect(servers: (_) => const [...twoServers, _studio], address: ''),
    );
    await _draw(
      tester,
      'server',
      _connect(facts: _facts),
      typed: _addressFocus,
    );
    await _draw(
      tester,
      'server_no_accounts',
      _connect(
        facts: const ServerAnswered(
          Duration(milliseconds: 38),
          signupEnabled: false,
        ),
      ),
    );
    await _draw(tester, 'connecting', _connect(isConnecting: true));
    await _draw(
      tester,
      'unreachable',
      _connect(error: 'Could not reach the server.'),
    );
    await _draw(
      tester,
      'refused',
      _connect(
        address: 'http://$_server',
        error:
            'Use an https:// address. http:// works only for a server on '
            'this computer.',
      ),
    );
  });
}

AuthState Function(Size) _signIn({
  String? error,
  bool isCreatingAccount = false,
  ServerAnswered? facts,
}) =>
    (_) => AuthSignIn(
      serverUrl: _server,
      error: error,
      isCreatingAccount: isCreatingAccount,
      server: facts,
    );

const _signInTyped = (
  texts: {'Password': 'sunday-ride', 'Username': 'mira'},
  focus: 'Username',
);

void _signInTests() {
  testWidgets('the sign-in page, moving, with a wrong password and after too '
      'many tries', (tester) async {
    await _draw(
      tester,
      'login',
      _signIn(),
      typed: _signInTyped,
      windows: [_windows.first, _windows.last],
      times: _motionTimes,
    );
    await _draw(
      tester,
      'login',
      _signIn(),
      typed: _signInTyped,
      windows: [_windows[1]],
    );
    await _draw(
      tester,
      'wrong_password',
      _signIn(error: 'Wrong username or password.'),
      typed: _signInTyped,
    );
    await _draw(
      tester,
      'busy_server',
      _signIn(error: 'The server is busy. Try again shortly.'),
      typed: _signInTyped,
    );
  });
}

const _createTyped = (
  texts: {'Password': '12345678', 'Username': 'mira'},
  focus: 'Username',
);

void _createTests() {
  testWidgets('a new account, with a mistake in its input and on a server '
      'that accepts none', (tester) async {
    await _draw(
      tester,
      'create_account',
      _signIn(isCreatingAccount: true),
      typed: _createTyped,
    );
    await _draw(
      tester,
      'create_account_error',
      _signIn(isCreatingAccount: true, error: 'The passwords do not match.'),
      typed: _createTyped,
    );
    await _draw(
      tester,
      'no_new_accounts',
      _signIn(
        isCreatingAccount: true,
        facts: const ServerAnswered(Duration.zero, signupEnabled: false),
      ),
    );
  });
}
