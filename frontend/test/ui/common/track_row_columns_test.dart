import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/ui/row_download.dart';
import 'package:frontend/ui/common/track_row.dart';
import 'package:frontend/ui/design/tick_box.dart';

import '../../helpers/app_fonts.dart';
import 'track_row_stage.dart';

const _saved = DownloadSaved(quality: '192 kbps');

TrackRow _row({
  required Set<TrackColumn> columns,
  String title = 'Salt Line',
  String? artist,
  String? album,
  RowDownload download = const NotDownloaded(),
  bool isPlaying = false,
  TickBoxLook? tickBox,
}) => TrackRow(
  id: 't7',
  number: 7,
  title: title,
  artist: artist,
  album: album,
  columns: columns,
  length: const Duration(minutes: 3, seconds: 21),
  isPlaying: isPlaying,
  download: download,
  tickBox: tickBox,
  onTap: (_) {},
  onMore: (_, _) {},
);

/// Where [words] begin on [row], as wide as the album page has its rows.
Future<double> _leftOf(WidgetTester tester, String words, TrackRow row) async {
  await showRow(tester, row);
  return placeOf(tester, words).left;
}

void main() {
  setUpAll(loadAppFonts);

  _stateColumnTest();
  _nameColumnTests();
  _emptyCellTest();
  _missingColumnTests();
  _pickingTest();
}

void _stateColumnTest() {
  testWidgets('of an album with one guest artist, "Saved" begins at the same '
      'place in every row', (tester) async {
    const columns = {TrackColumn.artist, TrackColumn.state};
    final withGuest = await _leftOf(
      tester,
      'Saved',
      _row(columns: columns, artist: 'Oda Brink', download: _saved),
    );
    final others = await _leftOf(
      tester,
      'Saved',
      _row(columns: columns, download: _saved),
    );
    expect(others, moreOrLessEquals(withGuest, epsilon: 0.1));

    // It is not the place of a list without a column for the artists.
    final withoutColumn = await _leftOf(
      tester,
      'Saved',
      _row(columns: const {.state}, download: _saved),
    );
    expect(withoutColumn, lessThan(withGuest - 100));
  });
}

void _nameColumnTests() {
  testWidgets('no name moves when a track without a state is saved or starts '
      'to play', (tester) async {
    for (final (columns, album) in const [
      ({TrackColumn.artist, TrackColumn.state}, null),
      (
        {TrackColumn.artist, TrackColumn.album, TrackColumn.state},
        'Paper Hearts',
      ),
    ]) {
      for (final name in ['Mira Velde', ?album]) {
        final [without, saved, playing] = [
          for (final (download, isPlaying) in const [
            (NotDownloaded(), false),
            (_saved, false),
            (NotDownloaded(), true),
          ])
            await _leftOf(
              tester,
              name,
              _row(
                columns: columns,
                artist: 'Mira Velde',
                album: album,
                download: download,
                isPlaying: isPlaying,
              ),
            ),
        ];
        expect(saved, moreOrLessEquals(without, epsilon: 0.1), reason: name);
        expect(playing, moreOrLessEquals(without, epsilon: 0.1), reason: name);
      }
    }
  });
}

void _emptyCellTest() {
  testWidgets('the album stays in its column where the artist is not known', (
    tester,
  ) async {
    const columns = {TrackColumn.state, TrackColumn.album, TrackColumn.artist};
    final whole = _row(
      columns: columns,
      artist: 'Mira Velde',
      album: 'Paper Hearts',
    );
    final album = await _leftOf(tester, 'Paper Hearts', whole);
    expect(placeOf(tester, 'Mira Velde').right, lessThan(album));

    final alone = _row(columns: columns, album: 'Paper Hearts');
    expect(
      await _leftOf(tester, 'Paper Hearts', alone),
      moreOrLessEquals(album, epsilon: 0.1),
    );
  });
}

void _missingColumnTests() {
  testWidgets('without a column for the states the titles have their room, and '
      'a saved track is only spoken as saved', (tester) async {
    const title = 'Symphony No. 5 in C Minor, Op. 67';
    await showRow(
      tester,
      _row(columns: const {.state}, title: title, download: _saved),
    );
    expect(typedOnRow(tester), isNot(contains(title)));

    await showRow(
      tester,
      _row(columns: const {}, title: title, download: _saved),
    );
    expect(typedOnRow(tester), '07 $title 3:21 [...]');
    expect(spokenRow(tester, title).label, contains('Saved'));
  });

  testWidgets('an artist in a list without a column for artists is a mistake '
      'of the page', (tester) async {
    await showRow(
      tester,
      _row(columns: const {.album, .state}, artist: 'Mira Velde'),
    );
    expect(tester.takeException(), isAssertionError);
  });
}

void _pickingTest() {
  testWidgets(
    'while tracks are picked a saved one is only spoken as saved, and '
    'a damaged one still typed as damaged',
    (tester) async {
      for (final look in TickBoxLook.values) {
        await showRow(
          tester,
          _row(columns: const {.state}, download: _saved, tickBox: look),
        );
        expect(typedOnRow(tester), isNot(contains('Saved')), reason: '$look');
        expect(spokenRow(tester, 'Salt Line').label, contains('Saved'));
      }

      await showRow(
        tester,
        _row(
          columns: const {.state},
          download: const DownloadDamaged(),
          tickBox: .empty,
        ),
      );
      expect(typedOnRow(tester), contains('Damaged'));
    },
  );
}
