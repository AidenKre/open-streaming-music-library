import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/settings/settings.dart';
import 'package:frontend/features/settings/settings_viewmodel.dart';
import 'package:frontend/ui/design/progress_bar.dart';
import 'package:frontend/ui/design/switch.dart' as design;

import '../../../helpers/app_fonts.dart';
import '../../../helpers/typed_parts.dart';
import '../../../ui/design/print_piece.dart' show linesOf;
import 'fake_settings_commands.dart';
import 'settings_page_stage.dart';

/// What each kind of row shows and which command it sends.
void main() {
  setUpAll(loadAppFonts);

  _switchTests();
  _choiceTests();
  _pressTests();
  _actionTests();
  _valueTests();
  _linkOfAValueTests();
  _compactSubtitleTests();
}

const _reason = 'The owner of the server has turned this off.';

Future<FakeSettingsCommands> _show(
  WidgetTester tester,
  RowControl control, {
  String? subtitle,
  Size window = compactWindow,
}) => showSettings(
  tester,
  settingsState({
    SettingsSection.playback: [
      settingsRow('id', control, title: 'Quality', subtitle: subtitle),
    ],
  }),
  window: window,
);

void _switchTests() {
  testWidgets('a switch turns its row over', (tester) async {
    final commands = await _show(tester, const SwitchControl(isOn: false));
    expect(find.text('Off'), findsOneWidget);

    await tester.tap(find.byType(design.Switch));
    expect(commands.calls, ['toggle id']);
  });

  testWidgets('a locked switch says why and takes no press, and one that is '
      'not known is not drawn', (tester) async {
    final commands = await _show(
      tester,
      const SwitchControl(isOn: true, lockedReason: _reason),
    );
    expect(find.text(_reason), findsOneWidget);
    await tester.tap(find.byType(design.Switch));
    expect(commands.calls, isEmpty);

    await changeSettings(
      tester,
      settingsState({
        SettingsSection.playback: [
          settingsRow('id', const SwitchControl(isOn: null), title: 'Quality'),
        ],
      }),
    );
    expect(find.text('Quality'), findsOneWidget);
    expect(find.byType(design.Switch), findsNothing);
  });
}

void _choiceTests() {
  final control = ChoiceControl(
    labels: const ['Original', '192 kbps', '96 kbps'],
    chosenIndex: 1,
  );

  for (final (name, window) in const [
    ('compact', compactWindow),
    ('wide', wideWindow),
  ]) {
    testWidgets('a choice shows what is chosen, and Change offers the others, '
        '$name', (tester) async {
      final commands = await _show(tester, control, window: window);
      expect(find.text('192 kbps'), findsOneWidget);
      expect(find.text('96 kbps'), findsNothing);

      await tester.tap(spokenPart('Change Quality'));
      await tester.pumpAndSettle();
      for (final label in control.labels) {
        expect(
          tester.getSemantics(spokenPart(label)),
          isSemantics(isChecked: label == '192 kbps'),
          reason: label,
        );
      }
      await tester.tap(spokenPart('96 kbps'));
      await tester.pumpAndSettle();
      expect(commands.calls, ['choose id 2']);
      expect(find.text('96 kbps'), findsNothing);
    });
  }

  testWidgets('what is chosen stands before what else is said of the row, and '
      'is left out while it is not known', (tester) async {
    await _show(tester, control, subtitle: 'this device', window: wideWindow);
    expect(find.text('192 kbps  ·  this device'), findsOneWidget);

    await _show(
      tester,
      ChoiceControl(labels: const ['Original'], chosenIndex: null),
      subtitle: 'this device',
      window: wideWindow,
    );
    expect(find.text('this device'), findsOneWidget);
  });

  testWidgets('a locked choice says why and offers nothing', (tester) async {
    await _show(
      tester,
      ChoiceControl(
        labels: const ['Original', '192 kbps'],
        chosenIndex: 0,
        lockedReason: _reason,
      ),
    );
    expect(find.text(_reason), findsOneWidget);
    await tester.tap(spokenPart('Change Quality'));
    await tester.pumpAndSettle();
    expect(find.text('192 kbps'), findsNothing);
  });
}

void _pressTests() {
  testWidgets('a link and an action are pressed, but not an action that runs', (
    tester,
  ) async {
    for (final (control, label, calls) in const [
      (LinkControl(), 'Open Quality', ['press id']),
      (LinkControl(label: 'Details'), 'Details Quality', ['press id']),
      (ActionControl(value: 'High'), 'Change Quality', ['press id']),
      (ActionControl(), 'Quality', ['press id']),
      (ActionControl(isRunning: true), 'Quality', <String>[]),
      (
        ActionControl(value: 'High', isRunning: true),
        'Change Quality',
        <String>[],
      ),
    ]) {
      final commands = await _show(tester, control);
      await tester.tap(spokenPart(label));
      expect(commands.calls, calls, reason: '$control, $label');
    }
  });
}

void _actionTests() {
  for (final (name, window) in const [
    ('compact', compactWindow),
    ('wide', wideWindow),
  ]) {
    testWidgets('an action with a label is pressed beside its title, also '
        'after a failure, which it tells, $name', (tester) async {
      final commands = await _show(
        tester,
        const ActionControl(label: 'Clear', failure: "Couldn't clear it."),
        subtitle: 'What it does',
        window: window,
      );
      expect(find.text('Quality'), findsOneWidget);
      expect(find.text('What it does'), findsOneWidget);
      expect(find.text("Couldn't clear it."), findsOneWidget);

      await tester.tap(spokenPart('Clear Quality'));
      expect(commands.calls, ['press id']);
    });
  }

  testWidgets('a locked action says why and takes no press, with a label and '
      'without', (tester) async {
    for (final (control, button) in const [
      (ActionControl(label: 'Clear', lockedReason: _reason), 'Clear Quality'),
      (ActionControl(value: 'High', lockedReason: _reason), 'Change Quality'),
      (ActionControl(lockedReason: _reason), 'Quality'),
    ]) {
      final commands = await _show(tester, control);
      expect(find.text(_reason), findsOneWidget, reason: button);
      await tester.tap(spokenPart(button));
      expect(commands.calls, isEmpty, reason: button);
    }
  });

  testWidgets('an action without a label tells of a failure too', (
    tester,
  ) async {
    final commands = await _show(
      tester,
      const ActionControl(failure: "Couldn't clear it."),
    );
    expect(find.text("Couldn't clear it."), findsOneWidget);
    await tester.tap(spokenPart('Quality'));
    expect(commands.calls, ['press id']);
  });
}

void _valueTests() {
  testWidgets('a value has a bar of its share, also of 0, and none while the '
      'share is not known', (tester) async {
    for (final (share, bars) in const [
      (0.0, [0.0]),
      (0.25, [0.25]),
      (null, <double>[]),
    ]) {
      final commands = await _show(
        tester,
        ValueControl(value: '8 GB of 32 GB', share: share),
      );
      expect(find.text('8 GB of 32 GB'), findsOneWidget);
      expect([
        for (final bar in tester.widgetList<ProgressBar>(
          find.byType(ProgressBar),
        ))
          bar.value,
      ], bars);
      await tester.tap(find.text('8 GB of 32 GB'));
      expect(commands.calls, isEmpty);
    }
  });

  testWidgets('a value that is not known leaves its place empty', (
    tester,
  ) async {
    await _show(
      tester,
      const ValueControl(value: null),
      subtitle: '70 tracks downloaded',
    );
    expect(find.text('Quality'), findsOneWidget);
    expect(find.text('70 tracks downloaded'), findsOneWidget);
    expect(find.textContaining('null'), findsNothing);
  });
}

void _linkOfAValueTests() {
  const longNote = '123,456 tracks downloaded in original quality on this one';

  for (final (name, window, isBeside) in const [
    ('compact', compactWindow, false),
    ('wide', wideWindow, true),
  ]) {
    testWidgets('the link of a value is pressed by its own id, and never '
        'stands on the text beside it, $name', (tester) async {
      for (final (subtitle, share) in const [
        ('70 tracks', 0.5),
        (longNote, 0.5),
        (longNote, null),
        (null, null),
      ]) {
        final commands = await _show(
          tester,
          ValueControl(
            value: '8 GB',
            share: share,
            link: settingsRow('manage', const LinkControl(), title: 'Manage'),
          ),
          subtitle: subtitle,
          window: window,
        );
        final link = find.byKey(settingsRowKey('manage'));
        final title = tester.getRect(find.text('Quality'));
        final linkText = linesOf(tester, link)
            .firstWhere((line) => line.text.startsWith('Manage'))
            .rect
            .shift(tester.getTopLeft(link));
        expect(linkText.top, greaterThan(title.center.dy));
        if (subtitle != null) {
          final note = tester.getRect(find.text(subtitle));
          expect(note.overlaps(linkText), isFalse, reason: subtitle);
          expect(linkText.top < note.bottom, isBeside, reason: subtitle);
        }

        await tester.tap(spokenPart(isBeside ? 'Manage' : 'Open Manage'));
        expect(commands.calls, ['press manage']);
      }
    });
  }
}

void _compactSubtitleTests() {
  testWidgets('each kind of row says its shorter subtitle on a compact layout '
      'only', (tester) async {
    const long = 'Longer words for a wide page';
    const short = 'Short words';
    for (final control in [
      const SwitchControl(isOn: true),
      ChoiceControl(labels: const ['Original'], chosenIndex: null),
      const LinkControl(),
      const ActionControl(),
      const ValueControl(value: '1.0.0'),
    ]) {
      for (final (window, shown, hidden) in const [
        (compactWindow, short, long),
        (wideWindow, long, short),
      ]) {
        await showSettings(
          tester,
          settingsState({
            SettingsSection.playback: [
              settingsRow(
                'id',
                control,
                subtitle: long,
                compactSubtitle: short,
              ),
            ],
          }),
          window: window,
        );
        final reason = '${control.runtimeType}, ${window.width}';
        expect(find.text(shown), findsOneWidget, reason: reason);
        expect(find.text(hidden), findsNothing, reason: reason);
      }
    }
  });
}
