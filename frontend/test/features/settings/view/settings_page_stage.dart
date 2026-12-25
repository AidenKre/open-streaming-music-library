import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/settings/settings.dart';
import 'package:frontend/features/settings/settings_viewmodel.dart';
import 'package:frontend/ui/design/motion.dart';
import 'package:frontend/ui/design/page_template.dart';

import '../../../helpers/osml_app.dart';
import '../../../helpers/pump_app.dart';
import 'fake_settings_commands.dart';

export '../../../ui/design/page_stage.dart' show compactWindow, wideWindow;

SettingsRowState settingsRow(
  String id,
  RowControl control, {
  String? title,
  String? subtitle,
  String? compactSubtitle,
}) => SettingsRowState(
  id: id,
  title: title ?? id,
  subtitle: subtitle,
  compactSubtitle: compactSubtitle,
  control: control,
);

/// The page with [rows]. During a search [serverRows] are those of Server &
/// account that it has without one.
SettingsState settingsState(
  Map<SettingsSection, List<SettingsRowState>> rows, {
  String searchText = '',
  List<SettingsRowState>? serverRows,
}) => SettingsState(
  searchText: searchText,
  sections: [
    for (final MapEntry(key: section, value: rows) in rows.entries)
      SettingsSectionState(section, rows),
  ],
  serverRows: serverRows ?? rows[SettingsSection.serverAndAccount] ?? const [],
);

/// [count] links in each of [sections]: the first of Home is 'home 1'.
SettingsState linksIn(Iterable<SettingsSection> sections, {int count = 6}) =>
    settingsState({
      for (final section in sections)
        section: [
          for (var number = 1; number <= count; number++)
            settingsRow('${section.name} $number', const LinkControl()),
        ],
    });

/// The sections of the page until a feature brings rows of Server & account.
final sectionsWithoutServer = [
  for (final section in SettingsSection.values)
    if (section != .serverAndAccount) section,
];

/// Gives the page [state] and has its commands recorded in [commands].
List<Override> settingsFakes(
  SettingsState state, {
  SettingsCommands? commands,
}) => [
  settingsStateProvider.overrideWithBuild((_, _) => state),
  settingsCommandsProvider.overrideWithValue(
    commands ?? FakeSettingsCommands(),
  ),
];

/// Shows the page alone in [window], in the dark theme, where things move only
/// with [motion], and returns what records its commands.
Future<FakeSettingsCommands> showSettings(
  WidgetTester tester,
  SettingsState state, {
  required Size window,
  bool motion = false,
}) async {
  final commands = FakeSettingsCommands();
  await pumpApp(
    tester,
    openSettings(),
    surface: window,
    overrides: settingsFakes(state, commands: commands),
    wrap: (page, overrides) => ProviderScope(
      key: UniqueKey(),
      overrides: overrides,
      child: OsmlMotion(allowed: motion, child: osmlApp(.dark, page)),
    ),
  );
  await tester.pump();
  return commands;
}

/// Gives the page on the screen another [state].
Future<void> changeSettings(WidgetTester tester, SettingsState state) async {
  ProviderScope.containerOf(
    tester.element(find.byType(PageTemplate)),
  ).read(settingsStateProvider.notifier).state = state;
  await tester.pumpAndSettle();
}

ScrollPosition settingsScroll(WidgetTester tester) => tester
    .state<ScrollableState>(
      find
          .descendant(
            of: find.byType(PageTemplate),
            matching: find.byType(Scrollable),
          )
          .first,
    )
    .position;

/// What a screen reader calls [label], where a press meets it.
Finder spokenPart(String label) =>
    find.bySemanticsLabel(label).hitTestable().first;

/// The name of a section in the row or the list of names, not its heading.
Finder sectionName(SettingsSection section) => find.byElementPredicate(
  (element) => switch (element.widget) {
    Semantics(:final properties) =>
      properties.label == section.title && properties.selected != null,
    _ => false,
  },
  skipOffstage: false,
);

/// Presses the name of [section] once it is in view, and waits until the page
/// stands.
Future<void> pressSection(WidgetTester tester, SettingsSection section) async {
  await tester.ensureVisible(sectionName(section));
  await tester.pump();
  await tester.tap(sectionName(section));
  await tester.pumpAndSettle();
}

/// The names of the sections that are marked.
List<String> markedSections(WidgetTester tester) => [
  for (final semantics in tester.widgetList<Semantics>(
    find.descendant(
      of: find.byType(PageTemplate),
      matching: find.byWidgetPredicate(
        (widget) =>
            widget is Semantics && (widget.properties.selected ?? false),
        skipOffstage: false,
      ),
      skipOffstage: false,
    ),
  ))
    semantics.properties.label!,
];

/// How far the heading of [section] is from the top of the window.
double headingTop(WidgetTester tester, SettingsSection section) => tester
    .getTopLeft(
      find.text(section.title.toUpperCase(), skipOffstage: false).last,
    )
    .dy;
