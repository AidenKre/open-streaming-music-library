import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/get_info/get_info.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/ui/common/item_cover.dart';
import 'package:frontend/ui/common/tag_form.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/progress_bar.dart';
import 'package:frontend/ui/design/switch.dart';

import '../../../helpers/app_fonts.dart';
import '../../../ui/design/buttons.dart' show buttonNamed;
import 'get_info_collection_stage.dart';
import 'get_info_page_stage.dart' show factsOn;

/// What the page of an album or an artist says, what it offers, and which
/// command each part sends.
void main() {
  setUpAll(loadAppFonts);

  _factTests();
  _convertTests();
  _fileSwitchTests();
  _tagTests();
  _placeTests();
  _serverTests();
}

void _factTests() {
  testWidgets('an album and an artist have their own rows of Info', (
    tester,
  ) async {
    await showCollection(
      tester,
      albumState(facts: albumFacts(format: 'FLAC 9, MP3 2')),
    );
    expect(factsOn(tester), const [
      ('Tracks', '11 on 1 disc'),
      ('Length', '40:37'),
      ('Format', 'FLAC 9, MP3 2'),
      ('Size', '292 MB on the server'),
      ('On this device', '4 of 11 · 192 kbps'),
      ('Added', '14 Mar 2025'),
    ]);

    await showCollection(tester, artistState());
    expect(factsOn(tester), const [
      ('Albums', '5'),
      ('Singles', '7'),
      ('Tracks', '56'),
      ('Length', '3 h 21 m'),
      ('Size', '1.5 GB on the server'),
      ('On this device', '16 of 56 tracks'),
      ('First added', '14 Mar 2025'),
    ]);
  });

  testWidgets('the tracks of an album are said to be on so many discs, or '
      'only counted where the discs are not known', (tester) async {
    for (final (facts, text) in [
      (albumFacts(trackCount: 24, discCount: 2), '24 on 2 discs'),
      (albumFacts(trackCount: 1), '1 on 1 disc'),
      (albumFacts(discCount: null), '11'),
    ]) {
      await showCollection(tester, albumState(facts: facts));
      expect(factsOn(tester).first, ('Tracks', text));
    }
  });

  testWidgets('downloads without one known quality are counted as tracks', (
    tester,
  ) async {
    await showCollection(
      tester,
      albumState(facts: albumFacts(downloadedQuality: null)),
    );
    expect(factsOn(tester), contains(('On this device', '4 of 11 tracks')));
  });

  testWidgets('a total that is not known has no row', (tester) async {
    await showCollection(
      tester,
      albumState(
        facts: albumFacts(length: null, serverBytes: null, format: null),
      ),
    );
    expect(factsOn(tester).map((row) => row.$1), [
      'Tracks',
      'On this device',
      'Added',
    ]);
    expect(find.textContaining('Unknown'), findsNothing);
  });
}

void _convertTests() {
  testWidgets('the sentence of Convert has the number of tracks, also where '
      'fewer files can be written', (tester) async {
    final commands = await showCollection(tester, albumState(fileCount: 9));
    expect(
      find.text('Convert all 11 tracks to another format.'),
      findsOneWidget,
    );
    await tester.tap(buttonNamed('Convert...'));
    expect(commands.calls, ['convert']);

    await showCollection(tester, albumState(facts: albumFacts(trackCount: 1)));
    expect(find.text('Convert this track to another format.'), findsOneWidget);

    await showCollection(tester, albumState(offersConvert: false));
    expect(find.textContaining('to another format'), findsNothing);
    expect(buttonNamed('Convert...'), findsNothing);
  });
}

void _fileSwitchTests() {
  testWidgets('the switch for the files says how many are rewritten, and there '
      'is none where none is', (tester) async {
    await showCollection(tester, albumState(edit: const {}, fileCount: 11));
    expect(find.text('Update master files on server'), findsOneWidget);
    expect(
      find.text(
        'Rewrites the tags in all 11 master files on the server; it may move '
        'them.',
      ),
      findsOneWidget,
    );

    await showCollection(tester, albumState(edit: const {}, fileCount: 9));
    expect(
      find.text(
        'Rewrites the tags in 9 master files on the server; it may move them.',
      ),
      findsOneWidget,
    );

    await showCollection(tester, albumState(edit: const {}, fileCount: 1));
    expect(find.text('Update master file on server'), findsOneWidget);
    expect(
      find.text(
        'Rewrites the tags in the master file on the server; it may move the '
        'file.',
      ),
      findsOneWidget,
    );

    await showCollection(tester, albumState(edit: const {}, fileCount: 0));
    expect(find.byType(Switch), findsNothing);
  });
}

void _tagTests() {
  testWidgets('a tag that differs has its values in the field and a line that '
      'says each track keeps its own', (tester) async {
    await showCollection(
      tester,
      albumState(
        mixed: const {
          'genre': 'Only some tracks have a genre: Ambient',
          'album_artist': 'Tracks have multiple album artists: A, B',
        },
      ),
    );
    final form = tester.widget<TagForm>(find.byType(TagForm));
    expect(form.mixed, const {
      'genre': 'Only some tracks have a genre: Ambient',
      'album_artist': 'Tracks have multiple album artists: A, B',
    });
    expect(form.helpers, const {
      'genre': "Keeps each track's own genre unless you type one here.",
      'album_artist':
          "Keeps each track's own album artist unless you type one here.",
    });
    expect(form.subject, salt);
    expect(form.isReadOnly, isTrue);
  });

  testWidgets('the name of an artist is explained with the stored one, and the '
      'fields are shut while it is saved', (tester) async {
    await showCollection(
      tester,
      artistState(edit: const {'artist': 'Halcyon Pier'}),
    );
    const line =
        'Changes Artist and Album artist wherever they read “Mira Velde”.';
    expect(tester.widget<TagForm>(find.byType(TagForm)).helpers, const {
      'artist': line,
    });
    expect(tester.widget<TagForm>(find.byType(TagForm)).isReadOnly, isFalse);
    expect(find.textContaining('read “Halcyon'), findsNothing);

    await showCollection(
      tester,
      artistState(edit: const {'artist': 'Halcyon Pier'}, isSaving: true),
    );
    expect(tester.widget<TagForm>(find.byType(TagForm)).isReadOnly, isTrue);
  });

  testWidgets('a page that is not read yet shows neither tags nor facts', (
    tester,
  ) async {
    await showCollection(tester, albumState(status: const LoadingStatus()));
    expect(find.byType(TagForm), findsNothing);
    expect(factsOn(tester), isEmpty);
    expect(find.byType(Button), findsNWidgets(1));
  });
}

void _placeTests() {
  testWidgets('a compact page says on how many albums and singles the name '
      'stands, and leaves out what there is none of', (tester) async {
    for (final (places, sentence) in [
      (namePlaces(), 'On 5 albums and 7 singles.'),
      (namePlaces(albums: 1, singles: 0), 'On 1 album.'),
      (namePlaces(albums: 0, singles: 1), 'On 1 single.'),
    ]) {
      await showCollection(tester, artistState(places: places));
      expect(find.text(sentence), findsOneWidget);
      expect(find.byType(ItemCover), findsNothing);
    }
  });

  testWidgets(
    'a wide page lists each album and the singles with their tracks',
    (tester) async {
      await showCollection(tester, artistState(), width: 1280);
      expect(find.textContaining('On 5 albums'), findsNothing);
      expect(find.byType(ItemCover), findsNWidgets(5));
      expect(find.text('2019  ·  11 tracks'), findsOneWidget);
      expect(find.text('Singles'), findsNWidgets(2));
      expect(find.text('7 tracks'), findsOneWidget);
      expect(
        tester.getTopLeft(find.text('Paper Hearts')).dy -
            tester.getTopLeft(find.text('Salt and Signal').last).dy,
        moreOrLessEquals(46, epsilon: 0.1),
      );

      await showCollection(
        tester,
        artistState(places: namePlaces(singles: 0)),
        width: 1280,
      );
      expect(find.text('Singles'), findsOneWidget);
    },
  );
}

void _serverTests() {
  testWidgets('while the server saves, the page says so with a bar, also where '
      'it has not said how far it is', (tester) async {
    for (final (state, part) in [
      (albumState(isServerSaving: true, serverProgress: 0.4), 0.4),
      (artistState(isServerSaving: true), null),
    ]) {
      await showCollection(tester, state);
      expect(find.text('The server is saving the changes.'), findsOneWidget);
      final bar = tester.widget<ProgressBar>(find.byType(ProgressBar));
      expect(bar.value, part);
      expect(bar.label, 'The server is saving the changes.');
      expect(find.byType(GetInfoCollectionPage), findsOneWidget);
    }
    await showCollection(tester, albumState(serverProgress: 0.4));
    expect(find.byType(ProgressBar), findsNothing);
    expect(find.text('The server is saving the changes.'), findsNothing);
  });
}
