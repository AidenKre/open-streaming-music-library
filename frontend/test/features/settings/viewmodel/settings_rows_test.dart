// Which rows the Settings page has, in which section, and what a search finds.
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/settings/settings_viewmodel.dart';
import 'package:frontend/features/settings/viewmodel/settings_rows.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/library_tool.dart';
import 'package:frontend/models/downloads_usage.dart';
import 'package:frontend/services/activity/activity_registration.dart';
import 'package:frontend/services/app_settings.dart';
import 'package:frontend/services/device_storage.dart';
import 'package:frontend/services/download_providers.dart';
import 'package:frontend/services/duplicates/duplicates_review.dart';
import 'package:frontend/services/feature_providers.dart';
import 'package:frontend/ui/shell/settings_rows.dart';
import 'package:riverpod/riverpod.dart';

import '../../../helpers/activity_fakes.dart';
import '../../../helpers/test_container.dart';
import '../settings_harness.dart';

LinkRow _link(String title, {List<String> keywords = const []}) => LinkRow(
  id: 'link.$title',
  title: title,
  keywords: keywords,
  destination: const OpenDownloads(),
);

void main() {
  // What may move is asked of the platform.
  TestWidgetsFlutterBinding.ensureInitialized();

  _sectionTests();
  _toolTests();
  _contributedRowTests();
  _searchTests();
  _shownWordTests();
  _appRowTests();
}

void _sectionTests() {
  test('the sections have one order, whatever the order of the features', () {
    final page = SettingsHarness(
      rows: {
        for (final section in SettingsSection.values.reversed)
          section: [_link('Zebra of ${section.name}'), _link(section.name)],
      },
    );

    expect(
      [for (final section in page.state.sections) section.section.title],
      [
        'Playback',
        'Downloads',
        'Home',
        'Appearance',
        'Sync & storage',
        'Library tools',
        'Server & account',
        'About',
      ],
    );
    expect(
      [for (final row in page.state.sections[1].rows) row.title],
      ['Zebra of downloads', 'downloads'],
    );
  });

  test('a section without a row to show is absent', () {
    final page = SettingsHarness(
      rows: {
        SettingsSection.playback: const [],
        SettingsSection.about: [_link('Privacy policy')],
      },
    );

    expect(
      [for (final section in page.state.sections) section.section],
      [SettingsSection.about],
    );
  });

  test('every row of the app has its own id and a title', () {
    final container = _appContainer();
    final rows = container
        .listen(settingsRowsProvider, (_, _) {})
        .read()
        .values
        .expand((rows) => rows)
        .expand((row) => [row, if (row case ValueRow(:final link?)) link])
        .toList();

    expect([for (final row in rows) row.title], contains('Manage downloads'));
    expect({for (final row in rows) row.id}, hasLength(rows.length));
    expect([
      for (final row in rows)
        if (row.title.trim().isEmpty) row.id,
    ], isEmpty);
  });
}

void _toolTests() {
  test('Library tools links to each tool the server offers, as it changes', () {
    final manageLibrary = testValue(false);
    final container = testContainer(
      overrides: [
        libraryToolsAdvertisedProvider.overrideWith(
          (ref) => ref.watch(manageLibrary),
        ),
        duplicateReviewAdvertisedProvider.overrideWithValue(false),
        uploadsAdvertisedProvider.overrideWithValue(true),
      ],
    );
    final page = container.listen(settingsStateProvider, (_, _) {});
    List<String> tools() => [
      for (final row
          in page
              .read()
              .sections
              .singleWhere((s) => s.section == SettingsSection.libraryTools)
              .rows)
        row.title,
    ];

    expect(tools(), ['Conversions', 'Uploads', 'Downloads', 'Listening stats']);

    container.read(manageLibrary.notifier).set(true);

    expect(tools(), [
      'Conversions',
      'Manage library',
      'Uploads',
      'Downloads',
      'Listening stats',
    ]);
  });
}

void _contributedRowTests() {
  test("a feature's row is in its section, is found, and goes when the "
      'feature leaves it out', () {
    final page = SettingsHarness(
      tools: [LibraryTool.conversions],
      rows: {
        SettingsSection.libraryTools: [
          _link('Tidy up', keywords: ['broom']),
        ],
      },
    );
    expect(page.state.sections.single.section, SettingsSection.libraryTools);
    expect(page.shownTitles, ['Conversions', 'Tidy up']);

    page.commands.search('broom');
    expect(page.shownTitles, ['Tidy up']);

    page.rows = const {SettingsSection.libraryTools: []};
    expect(page.state.sections, isEmpty);

    page.commands.search('');
    expect(page.shownTitles, ['Conversions']);
  });
}

void _searchTests() {
  final rows = {
    SettingsSection.downloads: [
      _link('Download quality', keywords: ['Bitrate', 'kbps']),
      _link('Manage downloads'),
    ],
    SettingsSection.appearance: [
      _link('Theme', keywords: ['Dark', 'light']),
    ],
  };
  const all = ['Download quality', 'Manage downloads', 'Theme'];

  for (final (what, text, found) in const [
    (
      'a title in another case',
      'DOWNLOAD',
      ['Download quality', 'Manage downloads'],
    ),
    ('a title with spaces around it', '  theme \n', ['Theme']),
    ('a keyword in another case', 'bitRATE', ['Download quality']),
    ('a keyword written with a capital', 'dark', ['Theme']),
    ('a part of two words', 'load q', ['Download quality']),
    ('the title of a row that is not available', 'changed', <String>[]),
    ('a word of no row', 'rain', <String>[]),
    ('nothing', '', all),
    ('only spaces', '   ', all),
  ]) {
    test('a search for $what finds ${found.length} of the rows', () {
      final page = SettingsHarness(rows: rows);

      page.commands.search('some earlier text');
      expect(page.state.sections, isEmpty);
      page.commands.search(text);

      expect(page.shownTitles, found);
      expect(page.state.searchText, text);
    });
  }
}

/// Every feature's rows, with all that the server can offer.
ProviderContainer _appContainer() => testContainer(
  settings: const AppSettings(),
  overrides: [
    settingsRowsOverride,
    activitySourcesProvider.overrideWithValue(const []),
    downloadedStatsProvider.overrideWithValue(
      const AsyncData(DownloadsUsage(trackCount: 1, bytes: 900, quality: null)),
    ),
    downloadsVolumeBytesProvider.overrideWithValue(const AsyncData(null)),
    libraryToolsAdvertisedProvider.overrideWithValue(true),
    duplicateReviewAdvertisedProvider.overrideWithValue(true),
    uploadsAdvertisedProvider.overrideWithValue(true),
  ],
);

void _shownWordTests() {
  test('a search for the name of a section finds all of its rows and no '
      'others', () {
    final page = SettingsHarness(
      rows: {
        for (final section in SettingsSection.values)
          section: [
            _link('First ${section.index}'),
            _link('Second ${section.index}'),
          ],
      },
    );

    for (final section in SettingsSection.values) {
      page.commands.search(section.title.toUpperCase());

      expect(page.shownTitles, [
        'First ${section.index}',
        'Second ${section.index}',
      ], reason: section.title);
    }
  });

  test('a search finds a row by the words under its title and under its '
      "link's", () {
    final page = SettingsHarness(
      rows: {
        SettingsSection.about: const [
          LinkRow(
            id: 'wide',
            title: 'Wide',
            subtitle: 'Zebra stripes',
            destination: OpenDownloads(),
          ),
          LinkRow(
            id: 'compact',
            title: 'Compact',
            compactSubtitle: 'Okapi',
            destination: OpenDownloads(),
          ),
          ValueRow(
            id: 'value',
            title: 'Value',
            value: '1',
            link: LinkRow(
              id: 'link',
              title: 'More',
              subtitle: 'Quagga',
              destination: OpenDownloads(),
            ),
          ),
        ],
      },
    );

    for (final (word, title) in const [
      ('zebra', 'Wide'),
      ('okapi', 'Compact'),
      ('quagga', 'Value'),
    ]) {
      page.commands.search(word);

      expect(page.shownTitles, [title], reason: word);
    }
  });
}

void _appRowTests() {
  test('the words for each library tool and for the licences find their '
      'rows', () {
    final container = _appContainer();
    final page = container.listen(settingsStateProvider, (_, _) {});

    for (final (word, title) in const [
      ('convert', 'Conversions'),
      ('format', 'Conversions'),
      ('delete', 'Manage library'),
      ('remove', 'Manage library'),
      ('import', 'Uploads'),
      ('add music', 'Uploads'),
      ('statistics', 'Listening stats'),
      ('plays', 'Listening stats'),
      ('license', 'Licences'),
      ('licenses', 'Licences'),
    ]) {
      container.read(settingsCommandsProvider).search(word);

      expect(
        [
          for (final section in page.read().sections)
            for (final row in section.rows) row.title,
        ],
        contains(title),
        reason: word,
      );
    }
  });
}
