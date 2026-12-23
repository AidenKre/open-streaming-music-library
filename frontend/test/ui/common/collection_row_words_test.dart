import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/ui/collection_download.dart';
import 'package:frontend/ui/common/album_row.dart';
import 'package:frontend/ui/common/artist_row.dart';
import 'package:frontend/ui/common/cover.dart' show CoverShape;
import 'package:frontend/ui/common/item_cover.dart';
import 'package:frontend/ui/common/playing_bars.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/mouse.dart';
import '../../helpers/typed_parts.dart';
import 'collection_row_samples.dart';
import 'track_row_stage.dart';

const _threeOfTwelve = CollectionDownloading(counts: (saved: 3, total: 12));

/// Facts that do not fit beside anything on a compact row.
const _longFacts = ['The Orchestra of the Northern Harbour Town Hall, 1977'];

void main() {
  setUpAll(loadAppFonts);

  _spokenTests();
  _detailTests();
  _unknownTests();
  _hoveredDownloadTests();
  _lastLineTests();
  for (final kind in RowKind.values) {
    _downloadTests(kind);
    _playingTests(kind);
  }
}

void _spokenTests() {
  testWidgets('a screen reader hears an album as one item with its kind, its '
      'title and all that is known of it', (tester) async {
    await showRow(
      tester,
      AlbumRow(
        id: 'c9',
        cover: const Text('A cover'),
        title: 'White Room',
        facts: const ['Mira Velde', '2025', '11 tracks'],
        detail: 'Added today',
        isPlaying: true,
        download: _threeOfTwelve,
        canPlay: false,
        onTap: (_) {},
      ),
    );

    expect(spokenLabels(tester), [
      'Album, White Room, Mira Velde, 2025, 11 tracks, Added today, Playing, '
          'Downloading, 3 of 12, Can’t play now',
    ]);
  });

  testWidgets('a screen reader hears an artist as one item with the kind, the '
      'name and all that is known of them', (tester) async {
    await showRow(
      tester,
      ArtistRow(
        id: 'c9',
        cover: const Text('A picture'),
        name: 'Mira Velde',
        factLines: const ['5 albums · 7 singles', '56 tracks · 202 min'],
        isPlaying: true,
        download: const CollectionDownloaded(),
        onTap: (_) {},
      ),
    );

    expect(spokenLabels(tester), [
      'Artist, Mira Velde, 5 albums · 7 singles, 56 tracks · 202 min, '
          'Playing, Downloaded',
    ]);
  });
}

void _detailTests() {
  testWidgets('what the page says of an album stands at the right of a wide '
      'row and after the facts of a compact one', (tester) async {
    final row = AlbumRow(
      id: 'c9',
      cover: const SizedBox.expand(),
      title: 'White Room',
      facts: const ['Mira Velde'],
      detail: 'today',
      onTap: (_) {},
    );

    await showRow(tester, row, screen: .compact);
    expect(typedOnRow(tester), 'White Room Mira Velde · today');

    await showRow(tester, row);
    final detail = placeOf(tester, 'today');
    expect(detail.left, greaterThan(rowPlace(tester).center.dx));
    expect(
      detail.center.dy,
      moreOrLessEquals(rowPlace(tester).center.dy, epsilon: 3),
    );
  });
}

void _unknownTests() {
  testWidgets('a row says nothing of what is not known, and nothing of a '
      'download that is not whole', (tester) async {
    for (final (row, name) in [
      (
        AlbumRow(
          id: 'c9',
          cover: const SizedBox.expand(),
          title: 'White Room',
          onTap: (_) {},
        ),
        'White Room',
      ),
      (
        ArtistRow(
          id: 'c9',
          cover: const SizedBox.expand(),
          name: 'Mira Velde',
          onTap: (_) {},
        ),
        'Mira Velde',
      ),
    ]) {
      for (final screen in RowScreen.values) {
        await showRow(tester, row, screen: screen);
        expect(typedOnRow(tester), name);
      }
    }
    expect(spokenLabels(tester), ['Artist, Mira Velde']);
  });
}

void _hoveredDownloadTests() {
  testWidgets('a hovered album row never cuts the count of its download beside '
      'the moving bars and the actions, however narrow it is on a wide '
      'layout', (tester) async {
    final mouse = await mouseAt(tester, const Offset(0, 399));
    addTearDown(mouse.removePointer);
    for (final textScale in [1.0, 1.3]) {
      setTextScale(tester, textScale);
      for (var width = 320.0; width <= 500; width += 10) {
        await showRowIn(
          tester,
          sampleRow(
            .album,
            RowReports(),
            isPlaying: true,
            download: _threeOfTwelve,
          ),
          width: width,
          screenWidth: 1280,
        );
        await mouse.moveTo(rowPlace(tester).center);
        await tester.pump();

        expect(
          typedOnRow(tester),
          allOf(contains('3/12'), contains('PLAY NEXT')),
          reason: '$width pixels wide at $textScale',
        );
        await mouse.moveTo(const Offset(0, 399));
        await tester.pump();
      }
    }
  });
}

void _lastLineTests() {
  testWidgets('the state of the download of an artist stands after the last '
      'line of facts', (tester) async {
    for (final screen in RowScreen.values) {
      await showRow(
        tester,
        ArtistRow(
          id: 'c9',
          cover: const SizedBox.expand(),
          name: 'Mira Velde',
          factLines: const ['5 albums', '56 tracks'],
          download: _threeOfTwelve,
          onTap: (_) {},
        ),
        screen: screen,
      );
      expect(
        typedOnRow(tester),
        endsWith('5 albums 56 tracks · 3/12'),
        reason: screen.name,
      );
    }
  });
}

void _downloadTests(RowKind kind) {
  for (final (download, :compact, :wide, :spoken) in const [
    (
      CollectionDownloaded(),
      compact: 'Saved',
      wide: 'Downloaded',
      spoken: 'Downloaded',
    ),
    (
      _threeOfTwelve,
      compact: '3/12',
      wide: '3/12',
      spoken: 'Downloading, 3 of 12',
    ),
    (
      CollectionDownloading(counts: (saved: 0, total: 12)),
      compact: '0/12',
      wide: '0/12',
      spoken: 'Downloading, 0 of 12',
    ),
    (
      CollectionDownloading(counts: null),
      compact: 'Downloading',
      wide: 'Downloading',
      spoken: 'Downloading',
    ),
  ]) {
    testWidgets('the ${kind.name} row shows "$compact", on a wide layout '
        '"$wide", and never cuts it for long facts', (tester) async {
      for (final textScale in [1.0, 1.3]) {
        setTextScale(tester, textScale);
        for (final (screen, words) in [
          (RowScreen.compact, compact),
          (RowScreen.wide, wide),
        ]) {
          await showRow(
            tester,
            sampleRow(
              kind,
              RowReports(),
              facts: _longFacts,
              download: download,
            ),
            screen: screen,
          );
          expect(
            typedOnRow(tester),
            contains(words),
            reason: '${screen.name} at $textScale',
          );
          expect(
            spokenRow(tester, kind.sampleName).label,
            endsWith(', $spoken'),
          );
        }
      }
    });
  }
}

void _playingTests(RowKind kind) {
  testWidgets('only the ${kind.name} row that is playing has moving bars and '
      'its cover held as playing, and is spoken so', (tester) async {
    for (final screen in RowScreen.values) {
      for (final isPlaying in [false, true]) {
        await showRow(
          tester,
          sampleRow(kind, RowReports(), isPlaying: isPlaying),
          screen: screen,
        );
        expect(
          find.byType(PlayingBars),
          isPlaying ? findsOneWidget : findsNothing,
          reason: screen.name,
        );
        expect(
          spokenRow(tester, kind.sampleName).label.endsWith(', Playing'),
          isPlaying,
        );
        final cover = tester.widget<ItemCover>(find.byType(ItemCover));
        expect(cover.isPlaying, isPlaying);
        expect(cover.shape, switch (kind) {
          .album => CoverShape.square,
          .artist => CoverShape.round,
        });
      }
    }
  });
}
