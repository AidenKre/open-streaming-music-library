import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/settings/settings_viewmodel.dart';
import 'package:frontend/ui/design/tokens.dart';

import '../../../helpers/app_fonts.dart';
import '../../../helpers/typed_parts.dart';
import 'marked_letters.dart';
import 'settings_page_stage.dart';

void main() {
  setUpAll(loadAppFonts);

  _jumpTests();
  _followTests();
  _searchTests();
  _resultTests();
  _serverTests();
  _serverDuringSearchTests();
}

/// A window of the wide class that is too narrow for two columns of rows.
const _oneColumnWindow = Size(1100, 800);

const _oneColumn = {'compact': compactWindow, 'wide': _oneColumnWindow};

void _jumpTests() {
  for (final MapEntry(key: name, value: window) in _oneColumn.entries) {
    testWidgets('a press on the name of a section brings its heading to where '
        'the first one was, $name', (tester) async {
      await showSettings(
        tester,
        linksIn(sectionsWithoutServer),
        window: window,
      );
      final top = headingTop(tester, .playback);
      expect(markedSections(tester), ['Playback']);

      for (final section in const [
        SettingsSection.appearance,
        SettingsSection.home,
      ]) {
        await pressSection(tester, section);
        expect(headingTop(tester, section), closeTo(top, 1));
        expect(markedSections(tester), [section.title]);
      }
    });

    testWidgets('a section too near the end to come up to the top is marked '
        'when it is pressed, until the page is scrolled, $name', (
      tester,
    ) async {
      await showSettings(
        tester,
        linksIn(sectionsWithoutServer, count: 3),
        window: window,
      );

      await pressSection(tester, .libraryTools);
      expect(settingsScroll(tester).extentAfter, 0);
      expect(markedSections(tester), ['Library tools']);

      settingsScroll(tester).jumpTo(0);
      await tester.pumpAndSettle();
      expect(markedSections(tester), ['Playback']);
    });
  }

  testWidgets('beside each other, two sections as high up are each marked when '
      'they are pressed', (tester) async {
    await showSettings(
      tester,
      linksIn(sectionsWithoutServer),
      window: wideWindow,
    );
    expect(markedSections(tester), ['Playback']);

    await pressSection(tester, .appearance);
    expect(markedSections(tester), ['Appearance']);
    expect(settingsScroll(tester).pixels, 0);

    await pressSection(tester, .playback);
    expect(markedSections(tester), ['Playback']);
  });
}

void _followTests() {
  for (final MapEntry(key: name, value: window) in _oneColumn.entries) {
    testWidgets('while the page scrolls, the section at the top is marked, and '
        'at the end the last one, $name', (tester) async {
      await showSettings(
        tester,
        linksIn(sectionsWithoutServer),
        window: window,
      );
      final top = headingTop(tester, .playback);
      final scroll = settingsScroll(tester);
      final seen = <String>{};

      for (var offset = 0.0; offset < scroll.maxScrollExtent; offset += 90) {
        scroll.jumpTo(offset);
        await tester.pumpAndSettle();
        final atTop = sectionsWithoutServer.lastWhere(
          (section) => headingTop(tester, section) <= top + 1,
        );
        expect(markedSections(tester), [atTop.title], reason: 'at $offset');
        seen.add(atTop.title);
      }
      expect(seen, containsAll(['Playback', 'Downloads', 'Home']));

      scroll.jumpTo(scroll.maxScrollExtent);
      await tester.pumpAndSettle();
      expect(markedSections(tester), ['About']);
    });
  }

  testWidgets('a marked section that goes gives its mark to another one', (
    tester,
  ) async {
    await showSettings(
      tester,
      linksIn(const [.playback, .downloads, .about], count: 2),
      window: compactWindow,
    );
    await pressSection(tester, .about);
    expect(markedSections(tester), ['About']);

    await changeSettings(
      tester,
      linksIn(const [.playback, .downloads], count: 2),
    );
    expect(markedSections(tester), ['Playback']);
  });
}

void _searchTests() {
  for (final MapEntry(key: name, value: window) in _oneColumn.entries) {
    testWidgets('a search begins at the top, and when its field is emptied '
        'every section is back at the place it was left, $name', (
      tester,
    ) async {
      final list = linksIn(sectionsWithoutServer);
      final commands = await showSettings(tester, list, window: window);
      settingsScroll(tester).jumpTo(700);
      await tester.pumpAndSettle();
      final marked = markedSections(tester);
      expect(marked, isNot(['Playback']));

      await tester.enterText(find.byType(EditableText), 'home');
      expect(commands.calls, ['search "home"']);
      SettingsState found(String text) => settingsState({
        SettingsSection.home: list.sections[2].rows,
      }, searchText: text);
      await changeSettings(tester, found('hom'));
      await changeSettings(tester, found('home'));
      expect(settingsScroll(tester).pixels, 0);
      expect(markedSections(tester), isEmpty);

      await tester.tap(spokenPart('Clear'));
      expect(commands.calls.last, 'search ""');
      await changeSettings(tester, list);
      expect(settingsScroll(tester).pixels, 700);
      expect(markedSections(tester), marked);
    });
  }

  testWidgets('spaces alone are no search', (tester) async {
    await showSettings(
      tester,
      linksIn(const [.playback, .home], count: 1).withText('  '),
      window: compactWindow,
    );
    expect(markedSections(tester), ['Playback']);
    expect(find.textContaining('MATCH'), findsNothing);
  });

  testWidgets('on a wide page every section keeps its name during a search, '
      'and a press on one ends the search and goes there', (tester) async {
    final list = linksIn(sectionsWithoutServer);
    final commands = await showSettings(tester, list, window: _oneColumnWindow);
    final top = headingTop(tester, .playback);
    OsmlColor inkOfHome() => OsmlColor.values.firstWhere(
      (ink) =>
          OsmlTokens.dark.color(ink) ==
          textStylesIn(tester, sectionName(.home)).single.color,
    );
    expect(inkOfHome(), OsmlColor.text);
    await changeSettings(tester, settingsState(const {}, searchText: 'echo'));
    expect(inkOfHome(), OsmlColor.textMuted);

    await pressSection(tester, .home);
    expect(commands.calls, ['search ""']);

    await changeSettings(tester, list);
    expect(headingTop(tester, .home), closeTo(top, 1));
    expect(markedSections(tester), ['Home']);
  });
}

extension on SettingsState {
  SettingsState withText(String text) => SettingsState(
    searchText: text,
    sections: sections,
    serverRows: serverRows,
  );
}

void _resultTests() {
  testWidgets('what a search finds stands under the name of its section, below '
      'how much it is', (tester) async {
    final rows = {
      SettingsSection.downloads: [
        settingsRow('a', const LinkControl(), title: 'Download quality'),
        settingsRow('b', const LinkControl(), title: 'Notify about changes'),
      ],
      SettingsSection.libraryTools: [
        settingsRow('c', const LinkControl(), title: 'Downloads'),
      ],
    };
    await showSettings(
      tester,
      settingsState(rows, searchText: ' DOWN '),
      window: compactWindow,
    );
    expect(
      _shownInOrder(tester, const [
        '3 SETTINGS MATCH “DOWN”',
        'DOWNLOADS',
        'Download quality',
        'Notify about changes',
        'LIBRARY TOOLS',
        'Downloads',
      ]),
      const [
        '3 SETTINGS MATCH “DOWN”',
        'DOWNLOADS',
        'Download quality',
        'DOWNLOADS',
        'Notify about changes',
        'LIBRARY TOOLS',
        'Downloads',
      ],
    );

    await changeSettings(
      tester,
      settingsState({
        SettingsSection.downloads: [rows[SettingsSection.downloads]!.first],
      }, searchText: 'quality'),
    );
    expect(find.text('1 SETTING MATCHES “QUALITY”'), findsOneWidget);
  });

  testWidgets('the letters that were searched for are marked, whatever their '
      'case, and signs in them are only signs', (tester) async {
    for (final (searched, marked) in const [
      ('DOWN', ['Down', 'down']),
      ('.', ['.']),
      ('later', <String>[]),
    ]) {
      await showSettings(
        tester,
        settingsState({
          SettingsSection.downloads: [
            settingsRow(
              'a',
              const LinkControl(),
              title: 'Download quality',
              subtitle: 'For new downloads. And others',
            ),
          ],
        }, searchText: searched),
        window: compactWindow,
      );
      expect(markedLetters(tester), marked, reason: searched);
    }
  });

  testWidgets('a search that finds nothing says so and offers to clear it', (
    tester,
  ) async {
    final commands = await showSettings(
      tester,
      settingsState(const {}, searchText: 'echo'),
      window: compactWindow,
    );
    expect(find.text('No setting matches “echo”.'), findsOneWidget);

    await tester.tap(spokenPart('Clear search'));
    expect(commands.calls, ['search ""']);
  });
}

/// The lines on the page that read one of [texts], from the top.
List<String> _shownInOrder(WidgetTester tester, List<String> texts) {
  final lines = [
    for (final text in texts)
      for (final element in find.text(text, findRichText: true).evaluate())
        (text: text, top: tester.getTopLeft(find.byWidget(element.widget)).dy),
  ]..sort((a, b) => a.top.compareTo(b.top));
  return [for (final line in lines) line.text];
}

void _serverTests() {
  final state = linksIn(const [.playback, .serverAndAccount, .about], count: 1);

  testWidgets('on a wide page the rows of Server & account stand under the '
      'names of the sections, and without them there is nothing', (
    tester,
  ) async {
    await showSettings(tester, state, window: wideWindow);
    Finder rowOf(String title) => find.text(title);
    expect(tester.getRect(rowOf('serverAndAccount 1')).right, lessThan(260));
    expect(
      tester.getTopLeft(rowOf('serverAndAccount 1')).dy,
      greaterThan(tester.getBottomLeft(sectionName(.about)).dy),
    );
    expect(tester.getTopLeft(rowOf('about 1')).dx, greaterThan(260));

    await pressSection(tester, .serverAndAccount);
    expect(markedSections(tester), ['Server & account']);

    await changeSettings(tester, linksIn(const [.playback, .about], count: 1));
    expect(rowOf('serverAndAccount 1'), findsNothing);
    expect(sectionName(.serverAndAccount).evaluate(), isEmpty);
  });

  testWidgets('on a compact page they are a section like the others', (
    tester,
  ) async {
    await showSettings(tester, state, window: compactWindow);
    expect(
      headingTop(tester, .serverAndAccount),
      inExclusiveRange(
        headingTop(tester, .playback),
        headingTop(tester, .about),
      ),
    );
  });
}

void _serverDuringSearchTests() {
  testWidgets('on a wide page the rows of Server & account stay during a '
      'search, also of one that finds nothing, and on a compact page not', (
    tester,
  ) async {
    final server = [settingsRow('signOut', const LinkControl())];
    final list = settingsState({
      SettingsSection.serverAndAccount: server,
      SettingsSection.about: [settingsRow('version', const LinkControl())],
    });
    final search = settingsState(
      const {},
      searchText: 'echo',
      serverRows: server,
    );
    final commands = await showSettings(tester, list, window: wideWindow);
    await changeSettings(tester, search);
    expect(find.text('No setting matches “echo”.'), findsOneWidget);
    expect(
      tester.getTopLeft(find.text('signOut')).dy,
      greaterThan(tester.getBottomLeft(sectionName(.about)).dy),
    );
    await tester.tap(spokenPart('Open signOut'));
    expect(commands.calls, ['press signOut']);

    await showSettings(tester, search, window: compactWindow);
    expect(find.text('signOut'), findsNothing);
  });
}
