import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/suggestions/suggestions.dart';
import 'package:frontend/features/suggestions/suggestions_viewmodel.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/suggestions.dart' show SuggestionRail;
import 'package:frontend/models/ui/library_row.dart';
import 'package:frontend/models/ui/row_download.dart';
import 'package:frontend/scenarios/fakes/sample_library.dart';
import 'package:frontend/ui/design/page_spec.dart';
import 'package:frontend/ui/design/page_template.dart';

import '../../../helpers/app_fonts.dart';
import '../../../helpers/mouse.dart';
import '../../../helpers/typed_parts.dart';
import '../../../ui/shell/sample_app_frame.dart';
import 'suggestions_section_stage.dart';

/// The section on the Home tab of the app, under a stand-in for the title of
/// the page, with the sample content of the approved pages.
void main() {
  setUpAll(loadAppFonts);

  _readyTests();
  _statusTests();
}

/// The first track of every third album, whose cover is that of the album.
final _rows = [
  for (var album = 0; album < sampleLibrary.albums.length; album += 3)
    _rowOf(album),
];

/// The first track of the albums of another artist than those.
final _otherRows = [for (var album = 1; album < 23; album += 3) _rowOf(album)];

LibraryTrackRow _rowOf(int album) {
  final track = sampleLibrary.tracksOf(sampleLibrary.albums[album]).first;
  return suggestion(
    track.uuidId,
    track.title!,
    artist: track.artist,
    cover: album,
    download: track.isDownloaded
        ? const DownloadSaved(quality: 'Original')
        : const NotDownloaded(),
  );
}

final _ready = [
  readyRail(.rediscover, _rows),
  readyRail(.moreFromArtists, _otherRows),
];

List<ShownSuggestionRail> _bothWithoutRows(LoadStatus status) => [
  for (final rail in SuggestionRail.values) railWithoutRows(rail, status),
];

Future<void> _draw(
  WidgetTester tester,
  String name,
  List<ShownSuggestionRail> rails, {
  List<Size> windows = const [compactWindow, wideWindow],
  String theme = 'dark',
  double textScale = 1,
  Future<void> Function(Size window)? prepare,
  required List<String> says,
}) => drawInSampleFrame(
  tester,
  const PageTemplate(
    PageSpec(
      title: PageTitle('Home'),
      body: [SliverToBoxAdapter(child: SuggestionsSection())],
    ),
  ),
  page: 'suggestions',
  name: name,
  tab: .home,
  overrides: suggestionsFakes(suggestionsState(rails)),
  windows: windows,
  theme: theme,
  textScale: textScale,
  covers: {
    0,
    for (final rail in rails)
      for (final row in rail.rows) ?row.coverArtId,
  },
  prepare: prepare,
  expectDrawn: (_) {
    final spoken = spokenLabels(tester);
    for (final words in says) {
      expect(spoken, contains(startsWith(words)), reason: name);
    }
  },
);

const _bothHeadings = ['Rediscover', 'More from your artists'];

void _readyTests() {
  for (final theme in ['dark', 'light']) {
    testWidgets('both rails with their tracks, $theme', (tester) async {
      await _draw(
        tester,
        'ready_$theme',
        _ready,
        theme: theme,
        says: [..._bothHeadings, 'Track, '],
      );
    });
  }

  testWidgets('both rails with larger text', (tester) async {
    await _draw(
      tester,
      'ready',
      _ready,
      windows: const [compactWindow],
      textScale: 1.3,
      says: [..._bothHeadings, 'Track, '],
    );
  });

  testWidgets('a rail with nothing to suggest is absent', (tester) async {
    await _draw(
      tester,
      'one_rail',
      [_ready.last],
      windows: const [compactWindow],
      says: ['More from your artists', 'Track, '],
    );
    expect(find.bySemanticsLabel('Rediscover'), findsNothing);
  });

  testWidgets('a card under the pointer has its buttons', (tester) async {
    await _draw(
      tester,
      'hovered',
      _ready,
      windows: const [wideWindow],
      prepare: (_) async {
        final mouse = await mouseAt(
          tester,
          tester.getCenter(find.bySemanticsLabel(RegExp('^Track, ')).at(1)),
        );
        addTearDown(mouse.removePointer);
        await tester.pump();
      },
      says: ['Play next', '+ Queue', 'More'],
    );
  });
}

void _statusTests() {
  for (final (name, status, words) in const [
    ('loading', LoadingStatus(), ['Loading…']),
    ('failed', loadFailed, ["Couldn't load suggestions.", 'Try again']),
    ('emptied', emptiedByFilter, ['No downloaded suggestions']),
  ]) {
    testWidgets('both rails $name', (tester) async {
      await _draw(
        tester,
        name,
        _bothWithoutRows(status),
        says: [..._bothHeadings, ...words],
      );
    });
  }

  testWidgets('a rail that could not be read again keeps its tracks', (
    tester,
  ) async {
    await _draw(
      tester,
      'update_failed',
      [readyRail(.rediscover, _rows, updateStatus: updateFailed), _ready.last],
      windows: const [compactWindow],
      says: ['Track, ', "Couldn't update suggestions.", 'Try again'],
    );
  });
}
