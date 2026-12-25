import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/confirm_prompt.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/effects_queue.dart';
import 'package:frontend/models/app/toast_message.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/scenarios/log_lines.dart';
import 'package:frontend/scenarios/runner.dart';
import 'package:frontend/scenarios/scenario.dart';
import 'package:frontend/ui/design/dialog.dart';
import 'package:frontend/ui/design/motion.dart';
import 'package:frontend/ui/design/page_spec.dart';
import 'package:frontend/ui/design/page_template.dart';
import 'package:frontend/ui/design/panel_route.dart';
import 'package:frontend/ui/design/toast.dart';
import 'package:frontend/ui/design/tokens.dart';
import 'package:frontend/ui/shell/app_root.dart';

import '../helpers/painted_pixels.dart';
import 'scenario_harness.dart';

const _artist = OpenArtist(ArtistScope(artistId: 4));

final _library = Provider<String>((ref) => 'the real library');

/// A page of the design layer whose view model asks for what a step says.
class _Stage {
  late BuildContext _context;
  late WidgetRef _ref;

  late final Widget home = Consumer(
    builder: (context, ref, _) {
      _context = context;
      _ref = ref;
      return const SizedBox.expand();
    },
  );

  EffectsCommands get _effects => _ref.read(effectsCommandsProvider);

  ScenarioStep opens(Destination destination, {required String action}) =>
      ScenarioStep(
        label: 'Opened',
        action: action,
        run: () async => _effects.open(destination),
      );

  ScenarioStep asks(String title) => ScenarioStep(
    label: 'Asked',
    action: 'ask',
    run: () async => _ref
        .read(promptCommandsProvider)
        .publish(
          ConfirmPrompt(
            title: title,
            body: 'It is gone for good.',
            confirmLabel: 'Delete',
            onConfirm: () {},
            onCancel: () {},
          ),
        ),
  );

  ScenarioStep opensPanel(String words) => ScenarioStep(
    label: 'Panel',
    action: 'press for more',
    run: () async =>
        unawaited(showPanel<void>(_context, builder: (_) => Text(words))),
  );

  ScenarioStep tells(String message) => ScenarioStep(
    label: 'Told',
    action: 'tell',
    run: () async => _effects.showToast(ToastMessage(message)),
  );
}

/// Shows what it is asked to open as a page that says who opened it.
class _Opener implements DestinationOpener {
  _Opener(this._context, this._ref);

  final BuildContext _context;
  final WidgetRef _ref;
  final opened = <Destination>[];

  @override
  bool takesPlaceOfScreen(Destination destination) => true;

  @override
  void open(Destination destination) {
    opened.add(destination);
    final words = 'page ${opened.length} of ${_ref.read(_library)}';
    Navigator.of(_context, rootNavigator: true)
        .push(
          PageRouteBuilder<void>(
            pageBuilder: (_, _, _) =>
                Text(words, textDirection: TextDirection.ltr),
          ),
        )
        .ignore();
  }
}

void main() {
  _hostTests();
  _groundTests();
  _openerTests();
}

void _hostTests() {
  testWidgets('a question and a toast that steps bring up are on screen when '
      'their lines are printed, and nothing moves', (tester) async {
    final stage = _Stage();
    final shown = <(String?, String?)>[];
    final motions = <bool>{};
    final probe = ScenarioProbe(tester)
      ..onLine = (_) {
        final questions = find.byType(Dialog).evaluate();
        final toasts = find.byType(Toast).evaluate();
        shown.add((
          questions.map((e) => (e.widget as Dialog).name).singleOrNull,
          toasts.map((e) => (e.widget as Toast).title).singleOrNull,
        ));
        for (final part in [...questions, ...toasts]) {
          motions.add(OsmlMotion.allowedOf(part));
        }
      };
    probe.run(
      ['sample'],
      [
        Scenario(
          name: 'sample',
          open: () => ScenarioScreen(
            home: stage.home,
            steps: [
              stage.asks('Delete 3 downloads?'),
              stage.tells('Added to the queue'),
            ],
          ),
        ),
      ],
    );
    await probe.pumpToEnd();

    expect(probe.lines.last, scenarioDoneLine);
    expect(shown.take(2), [
      ('Delete 3 downloads?', null),
      ('Delete 3 downloads?', 'Added to the queue'),
    ]);
    expect(motions, {false});
  });
}

void _groundTests() {
  testWidgets('a page that draws no ground of its own stands on that of the '
      'theme', (tester) async {
    await tester.pumpWidget(
      RepaintBoundary(
        child: scenarioApp(
          const ScenarioScreen(
            home: PageTemplate(
              PageSpec(title: PageTitle('Settings'), body: []),
            ),
            steps: [],
          ),
        ),
      ),
    );

    final pixels = await PaintedPixels.of(
      tester,
      find.byType(RepaintBoundary).first,
    );
    final corner = tester.getRect(find.byType(PageTemplate)).bottomLeft;
    expect(pixels.coloursIn(corner + const Offset(4, -8) & const Size(4, 4)), {
      OsmlTokens.dark.color(.background),
    });
  });
}

void _openerTests() {
  testWidgets('the first destination without an opener fails the run and is '
      'named', (tester) async {
    final stage = _Stage();
    final probe = ScenarioProbe(tester)
      ..run(
        ['sample'],
        [
          Scenario(
            name: 'sample',
            open: () => ScenarioScreen(
              home: stage.home,
              steps: [
                const ScenarioStep(label: 'Ready', action: 'show'),
                stage.opens(_artist, action: 'press the name'),
                stage.opens(const OpenSettings(), action: 'press the gear'),
              ],
            ),
          ),
        ],
      );
    await probe.pumpToEnd();
    tester.takeException();

    expect(probe.shots, hasLength(1));
    expect(probe.dones, isEmpty);
    expect(
      probe.failures.single,
      allOf(contains('OpenArtist'), isNot(contains('OpenSettings'))),
    );
  });

  testWidgets('every destination is handed to the one opener of the screen, '
      'which reaches the root navigator and the overrides', (tester) async {
    final stage = _Stage();
    final openers = <_Opener>[];
    final onScreen = <String?>[];
    final probe = ScenarioProbe(tester)
      ..onLine = (_) => onScreen.add(
        tester.widgetList<Text>(find.byType(Text)).singleOrNull?.data,
      );
    probe.run(
      ['sample'],
      [
        Scenario(
          name: 'sample',
          open: () => ScenarioScreen(
            home: stage.home,
            overrides: [_library.overrideWithValue('the fake library')],
            opener: (context, ref) {
              openers.add(_Opener(context, ref));
              return openers.last;
            },
            steps: [
              stage.opens(_artist, action: 'press the name'),
              stage.opens(const OpenSettings(), action: 'press the gear'),
            ],
          ),
        ),
      ],
    );
    await probe.pumpToEnd();

    expect(probe.lines.last, scenarioDoneLine);
    expect(openers.single.opened, [_artist, const OpenSettings()]);
    expect(onScreen.take(2), [
      'page 1 of the fake library',
      'page 2 of the fake library',
    ]);
  });

  testWidgets('a panel that a step opens is closed when a destination takes '
      'the place of the screen', (tester) async {
    final stage = _Stage();
    final hasPanel = <bool>[];
    // Also when the page that was opened hides it.
    final panel = find.text('panel', skipOffstage: false);
    final probe = ScenarioProbe(tester)
      ..onLine = (_) => hasPanel.add(panel.evaluate().isNotEmpty);
    probe.run(
      ['sample'],
      [
        Scenario(
          name: 'sample',
          open: () => ScenarioScreen(
            home: stage.home,
            overrides: [_library.overrideWithValue('the fake library')],
            opener: _Opener.new,
            steps: [
              stage.opensPanel('panel'),
              stage.opens(_artist, action: 'press the name'),
            ],
          ),
        ),
      ],
    );
    await probe.pumpToEnd();

    expect(probe.lines.last, scenarioDoneLine);
    expect(hasPanel.take(2), [true, false]);
  });
}
