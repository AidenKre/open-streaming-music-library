import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/library/library_viewmodel.dart';
import 'package:frontend/features/library/view/library_albums.dart';
import 'package:frontend/models/ui/collection_download.dart';
import 'package:frontend/ui/common/cover.dart';

import '../../../helpers/app_fonts.dart';
import '../../../helpers/mouse.dart';
import '../../../helpers/typed_parts.dart';
import '../../../ui/design/print_piece.dart' show expectLinesFit, targetsOf;
import '../../player/view/player_stage.dart' show longArtist, longTitle;
import '../fake_library_commands.dart';
import 'library_page_stage.dart';

void main() {
  setUpAll(loadAppFonts);

  _factTests();
  _buttonTests();
  _largeTextTests();
}

Future<FakeLibraryCommands> _showAlbums(
  WidgetTester tester,
  LibraryState state, {
  required Size window,
}) async {
  final commands = FakeLibraryCommands();
  await showLibrarySliver(
    tester,
    LibraryAlbums(state, commands),
    window: window,
  );
  return commands;
}

void _factTests() {
  testWidgets('an album has its cover, title and artist, and the marks of its '
      'state', (tester) async {
    await _showAlbums(
      tester,
      libraryState(
        tab: .albums,
        rows: [
          albumRow('b', 'Birch', cover: 17, isPlaying: true),
          albumRow('a', 'Air', artist: null, canPlay: false),
          albumRow(
            'c',
            'Cedar',
            artist: 'Oda Brink',
            download: const CollectionDownloaded(),
          ),
          albumRow('d', 'Dune', download: null),
        ],
      ),
      window: compactWindow,
    );

    final spoken = [
      for (final label in spokenLabels(tester))
        if (label.startsWith('Album')) label,
    ];
    expect(spoken, [
      'Album, Birch, Mira Velde, Playing',
      startsWith('Album, Air, '),
      'Album, Cedar, Oda Brink, Downloaded',
      'Album, Dune, Mira Velde',
    ]);
    expect(spoken[1], isNot(contains('null')));
    expect(
      tester.widget<Cover>(inLibraryRow('b', find.byType(Cover))).coverArtId,
      17,
    );
  });
}

void _buttonTests() {
  for (final (window, buttons) in [
    (compactWindow, ['button More']),
    (wideWindow, ['button Play next', 'button + Queue', 'button More']),
  ]) {
    testWidgets(
      'a cover has no button that plays it, also not while a mouse is '
      'over it, ${window.width} wide',
      (tester) async {
        await _showAlbums(tester, libraryState(tab: .albums), window: window);
        List<String> shown() => [
          for (final (:name, rect: _) in targetsOf(tester, libraryRowOf('b')))
            if (name.startsWith('button')) name,
        ];
        expect(shown(), ['button More']);

        final mouse = await mouseAt(
          tester,
          tester.getCenter(libraryRowOf('b')),
        );
        addTearDown(mouse.removePointer);
        await tester.pump();
        expect(shown(), unorderedEquals(buttons));
      },
    );
  }
}

void _largeTextTests() {
  testWidgets('long titles and artists stay in their album at every size of '
      'text', (tester) async {
    for (final scale in [1.0, 1.3, 2.0]) {
      setTextScale(tester, scale);
      for (final window in [compactWindow, wideWindow]) {
        await _showAlbums(
          tester,
          libraryState(
            tab: .albums,
            rows: [
              albumRow('b', longTitle, artist: longArtist),
              albumRow('a', 'Supercalifragilisticexpialidocious'),
              albumRow('c', 'Air'),
            ],
          ),
          window: window,
        );
        expect(tester.takeException(), isNull);
        for (final id in ['b', 'a', 'c']) {
          expectLinesFit(tester, libraryRowOf(id), name: id);
        }
      }
    }
  });
}
