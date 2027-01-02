import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/services/session_service.dart';

import '../../../helpers/app_fonts.dart';
import 'auth_stage.dart';

void main() {
  setUpAll(loadAppFonts);

  _scrollTests();
}

const _server = 'https://music.example.net';
const _keyboard = 336.0;

/// Fails unless scrolling brings each of [parts] wholly above the keyboard.
Future<void> _expectAllReachable(
  WidgetTester tester,
  List<Finder> parts, {
  required double keyboard,
}) async {
  for (final part in parts) {
    await tester.ensureVisible(part);
    await tester.pump();
    final rect = tester.getRect(part);
    expect(rect.top, greaterThanOrEqualTo(0), reason: '$part');
    expect(
      rect.bottom,
      lessThanOrEqualTo(phone.height - keyboard),
      reason: '$part',
    );
  }
}

void _scrollTests() {
  for (final (what, keyboard, textScale) in [
    ('with the keyboard open', _keyboard, 1.0),
    ('with the text at 200%', 0.0, 2.0),
    ('with both', _keyboard, 2.0),
  ]) {
    testWidgets('$what, every field and button of the three pages can be '
        'reached by scrolling', (tester) async {
      final connect = await AuthStage.show(
        tester,
        servers: twoServers,
        keyboard: keyboard,
        textScale: textScale,
      );
      await type(tester, 'Server address', _server);
      await tester.pump(const Duration(milliseconds: 800));
      await connect.answer(_server);
      await _expectAllReachable(tester, [
        fieldNamed('Server address'),
        buttonCalled('Connect'),
        find.text('THIS SERVER'),
        buttonCalled('Use music.example.net'),
        buttonCalled('Use home.example.org'),
      ], keyboard: keyboard);

      await tester.pumpWidget(const SizedBox());
      await AuthStage.show(
        tester,
        kind: SessionStartKind.logIn,
        serverUrl: _server,
        keyboard: keyboard,
        textScale: textScale,
      );
      await _expectAllReachable(tester, [
        fieldNamed('Username'),
        fieldNamed('Password'),
        buttonCalled('Sign in'),
        buttonCalled('Create account'),
        buttonCalled('Change server'),
      ], keyboard: keyboard);

      await press(tester, 'Create account');
      await _expectAllReachable(tester, [
        fieldNamed('Username'),
        fieldNamed('Password'),
        fieldNamed('Confirm password'),
        buttonCalled('Create account'),
        buttonCalled('I have an account'),
      ], keyboard: keyboard);
    });
  }
}
