import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/button.dart';

import '../../../helpers/app_fonts.dart';
import 'auth_stage.dart';

void main() {
  setUpAll(loadAppFonts);

  _factTests();
  _serverTests();
  _errorTests();
}

const _address = 'https://music.example.net';

void _factTests() {
  testWidgets('Reachable and the box show once the typed address has answered '
      'and go when it changes', (tester) async {
    final stage = await AuthStage.show(tester);
    await type(tester, 'Server address', _address);
    await tester.pump(const Duration(milliseconds: 800));
    expect(find.text('Reachable'), findsNothing);
    expect(find.text('THIS SERVER'), findsNothing);

    await stage.answer(_address);

    expect(find.text('Reachable'), findsOneWidget);
    expect(find.text('THIS SERVER'), findsOneWidget);
    expect(find.bySemanticsLabel('Answered in, 38 ms'), findsOneWidget);
    expect(
      find.bySemanticsLabel('New accounts, Can be created here'),
      findsOneWidget,
    );
    for (final gone in ['Version', 'Library', 'Last checked']) {
      expect(find.textContaining(gone), findsNothing);
      expect(find.bySemanticsLabel(RegExp('^$gone')), findsNothing);
    }

    await type(tester, 'Server address', '${_address}x');

    expect(find.text('Reachable'), findsNothing);
    expect(find.text('THIS SERVER'), findsNothing);
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('a server that does not say whether accounts can be created has '
      'no line for it, and one that refuses them says so', (tester) async {
    final stage = await AuthStage.show(tester);
    await type(tester, 'Server address', _address);
    await tester.pump(const Duration(milliseconds: 800));
    await stage.answer(
      _address,
      signupEnabled: null,
      answerTime: const Duration(milliseconds: 1200),
    );
    expect(find.bySemanticsLabel('Answered in, 1200 ms'), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp('^New accounts')), findsNothing);

    const other = 'https://home.example.org';
    await type(tester, 'Server address', other);
    await tester.pump(const Duration(milliseconds: 800));
    await stage.answer(other, signupEnabled: false);

    expect(
      find.bySemanticsLabel('New accounts, Cannot be created here'),
      findsOneWidget,
    );
  });
}

void _serverTests() {
  testWidgets('Use fills in the address of its server and sends one connect, '
      'also when pressed twice', (tester) async {
    final stage = await AuthStage.show(tester, servers: twoServers);
    stage.service.connectGate = Completer();
    await type(tester, 'Server address', 'typed.example.com');

    await tester.ensureVisible(buttonCalled('Use home.example.org'));
    await tester.pump();
    await tester.tap(buttonCalled('Use home.example.org'));
    await tester.tap(buttonCalled('Use home.example.org'));
    await tester.pump();

    expect(stage.service.connects, 1);
    for (final server in twoServers) {
      final use = buttonCalled('Use ${server.address}');
      expect(tester.widget<Button>(use).enabled, isFalse);
    }
    expect(fieldOf(tester, 'Server address').text, 'home.example.org');
    expect(
      tester.widget<EditableText>(editableOf('Server address')).controller.text,
      'home.example.org',
    );
    stage.service.connectGate!.complete();
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('a server used before says when it was signed in to, in the '
      'zone of the device, with the year on wide', (tester) async {
    const zone = Duration(hours: 2);
    await AuthStage.show(tester, servers: twoServers, zone: zone);
    expect(find.text('Last signed in 3 Dec'), findsOneWidget);
    expect(find.text('Last signed in 12 Oct'), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
    await AuthStage.show(
      tester,
      servers: twoServers,
      zone: zone,
      window: desktop,
    );
    expect(find.text('Last signed in 3 Dec 2026, 8:04 PM'), findsOneWidget);
  });
}

void _errorTests() {
  testWidgets('Enter in the address connects, and a refused address keeps its '
      'text with the sentence read out under the field', (tester) async {
    const sentence = 'Use an https:// address.';
    final stage = await AuthStage.show(tester);
    stage.service.connectError = sentence;
    await type(tester, 'Server address', 'http://music.example.net');

    await pressAction(tester, TextInputAction.done);

    expect(stage.service.connects, 1);
    final field = fieldOf(tester, 'Server address');
    expect((field.text, field.error), ('http://music.example.net', sentence));
    expect(
      tester.getSemantics(find.text(sentence)),
      isSemantics(isLiveRegion: true),
    );
    expect(
      tester.getTopLeft(find.text(sentence)).dy,
      greaterThan(tester.getBottomLeft(editableOf('Server address')).dy),
    );
    // The question about the typed address is still waiting to be asked.
    await tester.pump(const Duration(seconds: 1));
  });
}
