import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/album/viewmodel/album_state.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/track_names.dart';
import 'package:frontend/models/ui/album_summary.dart';
import 'package:frontend/models/ui/album_ui.dart';
import 'package:frontend/models/ui/artist_ui.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/ui/albums_page.dart';
import 'package:frontend/ui/shell/detail_pages.dart';
import 'package:frontend/ui/tracks_page.dart';

import '../../helpers/test_database.dart';
import '../browse_harness.dart';

late BrowseHarness _h;

void main() {
  // Real I/O: outside the tests' fake clock.
  setUp(() async {
    _h = await BrowseHarness.create(testDatabase(closeAtEnd: false));
  });
  tearDown(() async {
    await _h.db.close();
    await _h.dispose();
  });

  _foundTests();
  _goneTests();
  _failureTests();
}

const _air = AlbumScope(artistId: 4, albumId: 9);
const _ann = ArtistScope(artistId: 4);

AlbumSummary _summary({bool isSingles = false}) => AlbumSummary(
  album: AlbumUI(
    id: 9,
    name: 'Air',
    artist: 'Ann',
    artistId: 4,
    isSingleGrouping: isSingles,
  ),
  trackCount: 1,
  duration: null,
  codec: null,
  sampleRateHz: null,
  downloadedCount: 0,
  downloadedBytes: null,
  downloadedQuality: null,
);

const _artist = (artist: ArtistUI(id: 4, name: 'Ann'), albums: 1, singles: 0);

/// The library's answers about one album or artist, given by the test.
class _Answers<T> {
  var _answers = StreamController<T>();

  /// How often the page has asked.
  int reads = 0;

  Stream<T> read() {
    reads++;
    _answers = StreamController<T>();
    addTearDown(() => unawaited(_answers.close()));
    return _answers.stream;
  }

  Future<void> give(WidgetTester tester, T answer) {
    _answers.add(answer);
    return _draw(tester);
  }

  Future<void> fail(WidgetTester tester) {
    _answers.addError(StateError('no such table'));
    return _draw(tester);
  }

  /// Brings the answer to the page. The clock stands still, so nothing is read
  /// again by itself.
  Future<void> _draw(WidgetTester tester) async {
    await tester.idle();
    await tester.pump();
  }
}

Future<_Answers<AlbumSummary?>> _showAlbum(WidgetTester tester) async {
  final answers = _Answers<AlbumSummary?>();
  await _show(
    tester,
    const AlbumDetailPage(_air),
    albumSummaryProvider(_air).overrideWith((_) => answers.read()),
  );
  return answers;
}

Future<_Answers<ArtistSummary?>> _showArtist(WidgetTester tester) async {
  final answers = _Answers<ArtistSummary?>();
  await _show(
    tester,
    const ArtistDetailPage(_ann),
    artistSummaryProvider(4).overrideWith((_) => answers.read()),
  );
  return answers;
}

typedef ArtistSummary = ({ArtistUI artist, int albums, int singles});

Future<void> _show(WidgetTester tester, Widget page, Override override) =>
    tester.pumpWidget(_h.wrap(page, overrides: [override]));

Finder _inBar(String name) =>
    find.descendant(of: find.byType(AppBar), matching: find.text(name));

void _foundTests() {
  testWidgets('an album opens its old track list under its name', (
    tester,
  ) async {
    final answers = await _showAlbum(tester);
    expect(find.byType(AppBar), findsOneWidget);
    expect(find.byType(TracksPage), findsNothing, reason: 'not read yet');
    expect(find.text(albumGoneMessage), findsNothing);

    await answers.give(tester, _summary());
    expect(_inBar('Air'), findsOneWidget);
    expect(tester.widget<TracksPage>(find.byType(TracksPage)).album, _air);

    await answers.give(tester, _summary(isSingles: true));
    expect(_inBar('Ann - Singles'), findsOneWidget);
    await teardownTree(tester);
  });

  testWidgets('an artist opens their old album grid under their name', (
    tester,
  ) async {
    final answers = await _showArtist(tester);
    expect(find.byType(AppBar), findsOneWidget);
    expect(find.byType(AlbumsPage), findsNothing, reason: 'not read yet');
    expect(find.text(artistGoneMessage), findsNothing);

    await answers.give(tester, _artist);
    expect(_inBar('Ann'), findsOneWidget);
    expect(tester.widget<AlbumsPage>(find.byType(AlbumsPage)).artistId, 4);
    await teardownTree(tester);
  });
}

void _goneTests() {
  testWidgets('an album that leaves the library gives way to a sentence', (
    tester,
  ) async {
    final answers = await _showAlbum(tester);
    await answers.give(tester, _summary());

    await answers.give(tester, null);
    expect(find.text(albumGoneMessage), findsOneWidget);
    expect(find.byType(TracksPage), findsNothing);
    expect(find.byType(AppBar), findsOneWidget);
    await teardownTree(tester);
  });

  testWidgets('an artist that leaves the library gives way to a sentence', (
    tester,
  ) async {
    final answers = await _showArtist(tester);
    await answers.give(tester, _artist);

    await answers.give(tester, null);
    expect(find.text(artistGoneMessage), findsOneWidget);
    expect(find.byType(AlbumsPage), findsNothing);
    expect(find.byType(AppBar), findsOneWidget);
    await teardownTree(tester);
  });
}

void _failureTests() {
  testWidgets('an album that cannot be read is not called gone, and Retry '
      'reads it again', (tester) async {
    final answers = await _showAlbum(tester);
    await answers.fail(tester);
    expect(find.text(albumGoneMessage), findsNothing);
    expect(find.byType(TracksPage), findsNothing);

    await tester.tap(find.text('Retry'));
    await tester.pump();
    expect(answers.reads, 2);
    await answers.give(tester, _summary());
    expect(_inBar('Air'), findsOneWidget);
    expect(find.byType(TracksPage), findsOneWidget);
    await teardownTree(tester);
  });

  testWidgets('an artist that cannot be read is not called gone, and Retry '
      'reads them again', (tester) async {
    final answers = await _showArtist(tester);
    await answers.fail(tester);
    expect(find.text(artistGoneMessage), findsNothing);
    expect(find.byType(AlbumsPage), findsNothing);

    await tester.tap(find.text('Retry'));
    await tester.pump();
    expect(answers.reads, 2);
    await answers.give(tester, _artist);
    expect(_inBar('Ann'), findsOneWidget);
    expect(find.byType(AlbumsPage), findsOneWidget);
    await teardownTree(tester);
  });
}
