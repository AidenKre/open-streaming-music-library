import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show EditableText;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/library/library_viewmodel.dart';
import 'package:frontend/features/library/view/library_head_buttons.dart';
import 'package:frontend/features/library/view/library_search.dart';
import 'package:frontend/features/library/view/library_sort_and_filter.dart';
import 'package:frontend/models/library_shuffle.dart';
import 'package:frontend/models/library_sort.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/models/ui/library_row.dart';
import 'package:frontend/ui/design/chip.dart';
import 'package:frontend/ui/design/menu.dart';
import 'package:frontend/ui/design/text_field.dart';

import '../../../helpers/app_fonts.dart';
import '../../../helpers/text_fields.dart' show clearIn, shownIn, typeIn;
import '../../../helpers/typed_parts.dart';
import '../../../ui/design/buttons.dart' show buttonNamed;
import '../../../ui/design/print_piece.dart' show targetsOf;
import '../fake_library_commands.dart';
import 'library_page_stage.dart';

void main() {
  setUpAll(loadAppFonts);

  _searchTests();
  _openingTests();
  _sortMenuTests();
  _sortButtonTests();
  _filterTests();
  _shuffleTests();
  _settingsTests();
}

final _field = find.byType(TextField);

/// Shows the search field with [searchText] in its state, in the place of the
/// one before.
Future<void> _showSearch(
  WidgetTester tester,
  LibraryCommands commands, {
  MediaKind tab = .albums,
  String searchText = '',
}) => showLibraryPart(
  tester,
  LibrarySearch(
    tab: tab,
    searchText: searchText,
    isWide: false,
    commands: commands,
  ),
  window: compactWindow,
);

void _searchTests() {
  testWidgets('what is typed stays as it is typed while the search follows '
      'behind, also the space after a word', (tester) async {
    final commands = FakeLibraryCommands();
    await _showSearch(tester, commands);
    await tester.tap(_field);
    await tester.pump();
    await typeIn(tester, _field, 'grey');
    await typeIn(tester, _field, ' ');
    expect(commands.calls, [
      'change search text grey',
      'change search text grey ',
    ]);

    // The answer to the pause after 'grey ', without the space.
    await _showSearch(tester, commands, searchText: 'grey');
    expect(shownIn(tester, _field), 'grey ');

    await typeIn(tester, _field, 'w');
    // The page is drawn again for another reason.
    await _showSearch(tester, commands, searchText: 'grey');
    expect(shownIn(tester, _field), 'grey w');
    expect(commands.calls.last, 'change search text grey w');

    // Deleting the last letter leaves the space before it.
    tester.testTextInput.updateEditingValue(
      const TextEditingValue(
        text: 'grey ',
        selection: TextSelection.collapsed(offset: 5),
      ),
    );
    await tester.pump();
    expect(shownIn(tester, _field), 'grey ');
    expect(commands.calls.last, 'change search text grey ');
  });

  testWidgets('the field begins with the search text, and a later one does '
      'not change what stands in it', (tester) async {
    final commands = FakeLibraryCommands();
    await _showSearch(tester, commands, searchText: 'grey');
    expect(shownIn(tester, _field), 'grey');

    await _showSearch(tester, commands, searchText: 'lamp');
    expect(shownIn(tester, _field), 'grey');
    expect(commands.calls, isEmpty);
  });

  testWidgets('the action key searches at once, and the clear button ends the '
      'search at once', (tester) async {
    final commands = FakeLibraryCommands();
    await _showSearch(tester, commands);
    await tester.tap(_field);
    await tester.pump();
    await typeIn(tester, _field, 'lamp');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pump();
    expect(commands.calls, [
      'change search text lamp',
      'submit search text lamp',
    ]);

    await _showSearch(tester, commands, searchText: 'lamp');
    commands.calls.clear();
    await tester.tap(clearIn(_field));
    await tester.pump();
    expect(shownIn(tester, _field), isEmpty);
    expect(commands.calls.last, 'clear search text');
  });

  testWidgets('the field names the list it searches, and keeps its text on '
      'another tab', (tester) async {
    final commands = FakeLibraryCommands();
    await _showSearch(tester, commands, searchText: 'grey');
    expect(find.bySemanticsLabel('Search albums'), findsWidgets);

    await _showSearch(tester, commands, tab: .artists, searchText: 'grey');
    expect(find.bySemanticsLabel('Search artists'), findsWidgets);
    expect(find.bySemanticsLabel('Search albums'), findsNothing);
    expect(shownIn(tester, _field), 'grey');
  });
}

void _openingTests() {
  testWidgets('each opening of the page has an empty field, also for a text '
      'that no search has yet, and answers leave it as it is', (tester) async {
    final commands = await showLibrary(
      tester,
      libraryState(tab: .albums),
      window: compactWindow,
    );
    await tester.tap(_field);
    await tester.pump();
    await typeIn(tester, _field, 'moth');

    // Opened anew before the pause that makes 'moth' the search text.
    await changeLibrary(tester, libraryState(tab: .albums, openings: 1));
    expect(shownIn(tester, _field), isEmpty);
    expect(commands.calls, ['change search text moth']);
    for (final row in threeAlbums) {
      expect(find.text((row as LibraryAlbumRow).title), findsOneWidget);
    }

    await tester.tap(_field);
    await tester.pump();
    await typeIn(tester, _field, 'ai');
    await typeIn(tester, _field, 'air');
    await changeLibrary(
      tester,
      libraryState(tab: .albums, openings: 1, searchText: 'ai'),
    );

    expect(shownIn(tester, _field), 'air');
    final typing = find.descendant(
      of: _field,
      matching: find.byType(EditableText),
    );
    expect(tester.widget<EditableText>(typing).focusNode.hasFocus, isTrue);
  });
}

Future<FakeLibraryCommands> _showSort(
  WidgetTester tester, {
  MediaKind tab = .albums,
  LibrarySort? sort,
  bool isDownloadedOnly = false,
  required Size window,
}) async {
  final commands = FakeLibraryCommands();
  await showLibraryPart(
    tester,
    LibrarySortAndFilter(
      libraryState(tab: tab, sort: sort, isDownloadedOnly: isDownloadedOnly),
      commands,
      isWide: window == wideWindow,
    ),
    window: window,
  );
  return commands;
}

final _menu = find.byType(Menu);

/// The menu on the screen: its captions, and its choices with the ticked one
/// marked.
List<String> _menuLines(WidgetTester tester) => [
  for (final item in tester.widget<Menu>(_menu).items)
    switch (item) {
      MenuCaption(:final words) => words,
      MenuChoice(:final label, isChosen: true) => '$label, chosen',
      MenuChoice(:final label) => label,
      _ => '$item',
    },
];

Finder _choice(String label) =>
    find.descendant(of: _menu, matching: find.bySemanticsLabel(label)).first;

void _sortMenuTests() {
  for (final window in [compactWindow, wideWindow]) {
    testWidgets('the menu below the order button has the orders of the tab, '
        'and a press on one orders by it, ${window.width} wide', (
      tester,
    ) async {
      final commands = await _showSort(tester, sort: .year, window: window);
      final button = buttonNamed('Year');
      await tester.tap(button);
      await tester.pumpAndSettle();

      expect(_menuLines(tester), [
        'Sort by',
        'Recently added',
        'Title',
        'Artist',
        'Year, chosen',
        'Recently played',
      ]);
      final (menu, below) = (tester.getRect(_menu), tester.getRect(button));
      expect(menu.top, greaterThanOrEqualTo(below.bottom));
      expect(menu.left, closeTo(below.left, 3));

      await tester.tap(_choice('Recently played'));
      await tester.pumpAndSettle();
      expect(commands.calls, ['sort recentlyPlayed']);
      expect(_menu, findsNothing);
    });
  }

  testWidgets('the menu of the artists has their orders', (tester) async {
    await _showSort(tester, tab: .artists, window: compactWindow);
    await tester.tap(buttonNamed('Name A–Z'));
    await tester.pumpAndSettle();

    expect(_menuLines(tester), [
      'Sort by',
      'Name A–Z, chosen',
      'Recently added',
      'Recently played',
    ]);
  });
}

void _sortButtonTests() {
  testWidgets('the order button is as wide for every order, and the chip stays '
      'where it is', (tester) async {
    for (final window in [compactWindow, wideWindow]) {
      final places = <(Rect, Rect)>{};
      for (final (sort, label) in const [
        (LibrarySort.year, 'Year'),
        (LibrarySort.recentlyPlayed, 'Recently played'),
      ]) {
        await _showSort(tester, sort: sort, window: window);
        places.add((
          tester.getRect(buttonNamed(label)),
          tester.getRect(find.byType(Chip)),
        ));
      }
      expect(places, hasLength(1), reason: '${window.width} wide');
    }
  });

  testWidgets('only on a wide page the order and the filter have their names '
      'before them', (tester) async {
    for (final (window, names) in [
      (compactWindow, findsNothing),
      (wideWindow, findsWidgets),
    ]) {
      await _showSort(tester, window: window);

      expect(find.bySemanticsLabel('Sort'), names);
      expect(find.bySemanticsLabel('Filter'), names);
      expect(buttonNamed('Recently added'), findsOneWidget);
    }
  });
}

void _filterTests() {
  testWidgets('the Downloaded chip is ticked as the state says, and a press '
      'only reports', (tester) async {
    for (final isOn in [false, true]) {
      final commands = await _showSort(
        tester,
        isDownloadedOnly: isOn,
        window: compactWindow,
      );

      final chip = find.byType(Chip);
      expect(tester.widget<Chip>(chip).isChosen, isOn);
      await tester.tap(chip);
      await tester.pump();
      expect(commands.calls, ['downloaded']);
      expect(tester.widget<Chip>(chip).isChosen, isOn);
    }
  });

  testWidgets('where both have no room on one line the chip stands below', (
    tester,
  ) async {
    await _showSort(tester, window: compactWindow);
    final order = buttonNamed('Recently added');
    final chip = find.byType(Chip);
    expect(tester.getCenter(chip).dy, closeTo(tester.getCenter(order).dy, 1));

    await _showSort(tester, window: const Size(280, 844));
    expect(
      tester.getRect(chip).top,
      greaterThanOrEqualTo(tester.getRect(order).bottom),
    );
    expect(tester.getRect(chip).right, lessThanOrEqualTo(264.1));
  });
}

Future<List<String>> _showShuffle(
  WidgetTester tester,
  LibraryShuffle shuffle, {
  required bool showsWord,
}) async {
  final presses = <String>[];
  await showLibraryPart(
    tester,
    CompactShuffleButton(
      shuffle,
      showsWord: showsWord,
      onTap: () => presses.add('shuffle'),
    ),
    window: compactWindow,
  );
  return presses;
}

void _shuffleTests() {
  for (final showsWord in [true, false]) {
    final look = showsWord ? 'with its word' : 'with only its sign';

    testWidgets('the button that shuffles the library, $look, is spoken whole '
        'and works', (tester) async {
      final presses = await _showShuffle(
        tester,
        const LibraryShuffle(label: 'Shuffle downloaded'),
        showsWord: showsWord,
      );

      final part = find.byType(CompactShuffleButton);
      expect(
        typedIn(tester, part).contains('SHUFFLE'),
        showsWord,
        reason: typedIn(tester, part),
      );
      await tester.tap(spokenPart('Shuffle downloaded'));
      expect(presses, ['shuffle']);
    });

    testWidgets('the button that shuffles the library, $look, says why it is '
        'off and takes no press', (tester) async {
      const reason = 'Nothing here plays offline.';
      final presses = await _showShuffle(
        tester,
        const LibraryShuffle(label: 'Shuffle downloaded', offReason: reason),
        showsWord: showsWord,
      );

      final spoken = spokenLabels(tester).join('\n');
      expect(spoken, contains('Shuffle downloaded'));
      expect(spoken, contains(reason));
      await tester.tap(find.byType(CompactShuffleButton), warnIfMissed: false);
      expect(presses, isEmpty);

      final busy = await _showShuffle(
        tester,
        const LibraryShuffle(label: 'Shuffle library', isBusy: true),
        showsWord: showsWord,
      );
      await tester.tap(find.byType(CompactShuffleButton), warnIfMissed: false);
      expect(busy, isEmpty);
    });
  }
}

void _settingsTests() {
  testWidgets('the sign of the settings is spoken and can be pressed over 44 '
      'pixels', (tester) async {
    final presses = <String>[];
    await showLibraryPart(
      tester,
      SettingsSignButton(onTap: () => presses.add('settings')),
      window: compactWindow,
    );

    final target = targetsOf(tester, find.byType(SettingsSignButton)).single;
    expect(target.name, 'button Settings');
    expect(target.rect.width, greaterThanOrEqualTo(44));
    expect(target.rect.height, greaterThanOrEqualTo(44));
    await tester.tap(spokenPart('Settings'));
    expect(presses, ['settings']);
  });
}
