import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/ui/collection_download.dart';
import 'package:frontend/ui/common/artist_card.dart';
import 'package:frontend/ui/common/card.dart';
import 'package:frontend/ui/common/cover.dart' show CoverShape;
import 'package:frontend/ui/common/item_cover.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/typed_parts.dart';
import 'card_samples.dart';
import 'collection_row_samples.dart';
import 'track_row_stage.dart';

void main() {
  setUpAll(loadAppFonts);

  _spokenTests();
  _unknownTests();
  _playingLabelTests();
  for (final kind in TileKind.values) {
    _downloadTests(kind);
    _hoveredDownloadTests(kind);
    _playingTests(kind);
  }
}

void _spokenTests() {
  for (final (tile, spoken) in [
    (
      Card(
        id: 'c9',
        kind: .track,
        cover: const Text('A cover'),
        title: 'Night Drive',
        factLines: const ['Mira Velde'],
        download: const CollectionDownloaded(),
        onTap: (_) {},
      ),
      'Track, Night Drive, Mira Velde, Downloaded',
    ),
    (
      Card(
        id: 'c9',
        kind: .album,
        cover: const Text('A cover'),
        title: 'White Room',
        factLines: const ['Mira Velde', 'Added today'],
        isPlaying: true,
        download: threeOfTwelve,
        canPlay: false,
        onTap: (_) {},
      ),
      'Album, White Room, Mira Velde, Added today, Playing, Downloading, 3 of '
          '12, Can’t play now',
    ),
    (
      Card(
        id: 'c9',
        kind: .artist,
        cover: const Text('A picture'),
        title: 'Mira Velde',
        factLines: const ['5 albums · 7 singles', '56 tracks'],
        onTap: (_) {},
      ),
      'Artist, Mira Velde, 5 albums · 7 singles, 56 tracks',
    ),
    (
      ArtistCard(
        id: 'c9',
        cover: const Text('A picture'),
        name: 'Mira Velde',
        factLines: const ['5 albums · 56 tracks', '202 min'],
        albumCovers: const [Text('A small cover')],
        albumCount: 5,
        isPlaying: true,
        canPlay: false,
        onTap: (_) {},
      ),
      'Artist, Mira Velde, 5 albums · 56 tracks, 202 min, Playing, Can’t play '
          'now',
    ),
  ]) {
    testWidgets('a screen reader hears a card as the one item "$spoken"', (
      tester,
    ) async {
      await showRow(tester, tile, width: 376);

      expect(spokenLabels(tester), [spoken]);
    });
  }
}

void _unknownTests() {
  testWidgets('a card says nothing of what is not known, and nothing of a '
      'download that is not whole', (tester) async {
    for (final screen in RowScreen.values) {
      await showRow(
        tester,
        Card(
          id: 'c9',
          kind: .album,
          cover: const SizedBox.expand(),
          title: 'White Room',
          onTap: (_) {},
        ),
        screen: screen,
        width: 180,
      );
      expect(typedOnRow(tester), 'White Room');
      expect(spokenLabels(tester), ['Album, White Room']);
    }

    await showRow(
      tester,
      ArtistCard(
        id: 'c9',
        cover: const SizedBox.expand(),
        name: 'Mira Velde',
        onTap: (_) {},
      ),
      width: 376,
    );
    expect(typedOnRow(tester), 'Mira Velde');
    expect(spokenLabels(tester), ['Artist, Mira Velde']);
  });
}

void _playingLabelTests() {
  for (final kind in const <TileKind>[.track, .album]) {
    testWidgets('the label "Playing" on the cover of a wide ${kind.name} card '
        'gives way to the actions and comes back after them', (tester) async {
      await showTile(
        tester,
        kind,
        sampleTile(kind, RowReports(), isPlaying: true),
      );
      expect(typedOnRow(tester), contains('PLAYING'));

      final mouse = await hoverOver(tester, kind.sampleName);
      expect(
        typedOnRow(tester),
        allOf(contains('PLAY NEXT'), isNot(contains('PLAYING'))),
      );

      await mouse.moveTo(Offset.zero);
      await tester.pump();
      expect(typedOnRow(tester), contains('PLAYING'));
    });

    testWidgets('the label "Playing" stays on a hovered ${kind.name} card that '
        'shows no actions', (tester) async {
      await showTile(
        tester,
        kind,
        sampleTile(kind, RowReports(), isPlaying: true, hasActions: false),
      );
      final mouse = await hoverOver(tester, kind.sampleName);
      expect(typedOnRow(tester), contains('PLAYING'));

      await showTile(
        tester,
        kind,
        sampleTile(kind, RowReports(), isPlaying: true),
        screen: .compact,
      );
      await mouse.moveTo(placeOf(tester, kind.sampleName).center);
      await tester.pump();
      expect(typedOnRow(tester), contains('PLAYING'));
    });
  }
}

/// The layouts that have a card of [kind].
List<RowScreen> _screensOf(TileKind kind) => [
  if (kind != .framedArtist) .compact,
  .wide,
];

void _downloadTests(TileKind kind) {
  for (final (download, :compact, :wide) in const [
    (CollectionDownloaded(), compact: 'Saved', wide: 'Downloaded'),
    (threeOfTwelve, compact: '3/12', wide: '3/12'),
    (
      CollectionDownloading(counts: null),
      compact: 'Downloading',
      wide: 'Downloading',
    ),
  ]) {
    testWidgets('the ${kind.name} card shows "$compact", on a wide layout '
        '"$wide", after its last line of facts, and never cuts it for long '
        'ones', (tester) async {
      for (final textScale in [1.0, 1.3]) {
        setTextScale(tester, textScale);
        for (final screen in _screensOf(kind)) {
          await showTile(
            tester,
            kind,
            sampleTile(
              kind,
              RowReports(),
              facts: [
                'One line',
                'The Orchestra of the Northern Harbour Town Hall, 1977',
              ],
              download: download,
            ),
            screen: screen,
          );
          expect(
            typedOnRow(tester),
            matches(
              RegExp('One line (.* )?${screen == .wide ? wide : compact}\$'),
            ),
            reason: '${screen.name} at $textScale',
          );
        }
      }
    });
  }
}

void _hoveredDownloadTests(TileKind kind) {
  testWidgets('the count of a download is whole on a hovered ${kind.name} card '
      'too, at both text sizes', (tester) async {
    await showTile(tester, kind, sampleTile(kind, RowReports()));
    await hoverOver(tester, kind.sampleName);
    for (final textScale in [1.0, 1.3]) {
      setTextScale(tester, textScale);
      await showTile(
        tester,
        kind,
        sampleTile(kind, RowReports(), download: threeOfTwelve),
      );
      expect(
        typedOnRow(tester),
        allOf(contains('PLAY NEXT'), contains('3/12')),
        reason: 'at $textScale',
      );
    }
  });
}

void _playingTests(TileKind kind) {
  testWidgets('only the ${kind.name} card that is playing has its cover held '
      'as playing', (tester) async {
    for (final screen in _screensOf(kind)) {
      for (final isPlaying in [false, true]) {
        await showTile(
          tester,
          kind,
          sampleTile(kind, RowReports(), isPlaying: isPlaying),
          screen: screen,
        );
        final cover = tester.widget<ItemCover>(find.byType(ItemCover));
        expect(cover.isPlaying, isPlaying, reason: screen.name);
        expect(cover.shape, switch (kind) {
          .track || .album => CoverShape.square,
          .artist || .framedArtist => CoverShape.round,
        });
      }
    }
  });
}
