import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/features/recently_added/recently_added.dart';
import 'package:frontend/features/recently_added/recently_added_viewmodel.dart';
import 'package:frontend/scenarios/fakes/item_menu_fakes.dart';
import 'package:frontend/scenarios/fakes/sample_library.dart';
import 'package:frontend/scenarios/scenario.dart';
import 'package:frontend/services/clock.dart';
import 'package:frontend/ui/shell/destination_switch.dart';

/// The Recently added page with its real view model, over the sample library.
///
/// - `recently_added_page`: All, all of its albums, another order of these, and
///   the menu of one.
/// - `recently_added_downloaded`: the Downloaded filter on All, on the singles,
///   none of which is on the device, and turned off again on All.
/// - `recently_added_offline`: what is on the device, and all of its albums.
List<Scenario> recentlyAddedScenarios() => const [
  Scenario(name: 'recently_added_page', open: _all),
  Scenario(name: 'recently_added_downloaded', open: _downloaded),
  Scenario(name: 'recently_added_offline', open: _offline),
];

class _Page {
  late final WidgetRef ref;

  /// Presses what [press] does on the page.
  ScenarioStep step(
    String label, {
    required String action,
    required void Function(RecentlyAddedCommands commands) press,
  }) => ScenarioStep(
    label: label,
    action: action,
    run: () async => press(
      ref.read(
        recentlyAddedCommandsProvider((tab: null, downloadedOnly: false)),
      ),
    ),
  );
}

/// The page over [items] at the time of the sample library, and the steps that
/// [stepsOf] makes with it.
ScenarioScreen _screen(
  ScenarioItems items,
  List<ScenarioStep> Function(_Page page) stepsOf,
) {
  final page = _Page();
  return ScenarioScreen(
    home: const RecentlyAddedPage(),
    overrides: [
      ...items.overrides,
      clockProvider.overrideWithValue(const _SampleClock()),
    ],
    opener: (context, ref) {
      page.ref = ref;
      return SwitchOpener(context, ref);
    },
    steps: stepsOf(page),
  );
}

ScenarioScreen _all() => _screen(
  ScenarioItems(),
  (page) => [
    const ScenarioStep(label: 'All', action: 'open'),
    page.step(
      'Albums',
      action: 'press See all of the albums',
      press: (commands) => commands.pressSeeAll(.albums),
    ),
    page.step(
      'By title',
      action: 'choose Album title',
      press: (commands) => commands.chooseSort(.title),
    ),
    page.step(
      'Album menu',
      action: 'press an album for long',
      press: (commands) => commands.longPressRow(
        .albums,
        '10',
        const Rect.fromLTWH(0, 302, 390, 52),
      ),
    ),
  ],
);

ScenarioScreen _downloaded() => _screen(
  ScenarioItems(),
  (page) => [
    page.step(
      'Downloaded',
      action: 'press Downloaded',
      press: (commands) => commands.pressDownloaded(),
    ),
    page.step(
      'No singles',
      action: 'press Singles',
      press: (commands) => commands.pressTab(.singles),
    ),
    page.step(
      'Everything',
      action: 'press Downloaded again and then All',
      press: (commands) => commands
        ..pressDownloaded()
        ..pressTab(null),
    ),
  ],
);

ScenarioScreen _offline() => _screen(
  ScenarioItems(isOffline: true),
  (page) => [
    const ScenarioStep(label: 'Offline', action: 'open'),
    page.step(
      'Albums offline',
      action: 'press Albums',
      press: (commands) => commands.pressTab(.albums),
    ),
  ],
);

/// Stands at the time of the sample library.
class _SampleClock implements Clock {
  const _SampleClock();

  @override
  int nowUtcMs() => SampleLibrary.nowUtcMs;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
