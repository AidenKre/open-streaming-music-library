// What the Get info page of an album or an artist shows, and what it offers.
import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/features/get_info/viewmodel/build_get_info_collection_state.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/app_info.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/metadata_edit.dart';
import 'package:frontend/models/ui/album_ui.dart';
import 'package:frontend/models/ui/collection_facts.dart';
import 'package:frontend/models/ui/collection_info.dart';

import '../../helpers/edit_outbox_harness.dart';
import '../../helpers/library_seed.dart';
import '../../helpers/short_timers.dart';
import 'get_info_harness.dart';

void main() {
  _tagTests();
  _noNamedTrackTest();
  _mixedTagTests();
  _convertTests();
  _whereaboutsTests();
  _drawnFactTests();
}

FieldDescriptor _text(String key, String label) =>
    FieldDescriptor(key: key, label: label, valueType: 'text');

void _tagTests() {
  test('an album has those of its tags that the server lists, in its order, '
      'and says how many tracks an edit reaches', () async {
    final h = await GetInfoCollectionHarness.create(
      firstAlbum,
      info: AppInfo(
        entities: {
          'track': EntityInfo(
            fields: [
              _text('genre', 'Style'),
              _text('title', 'Title'),
              _text('artist', 'Artist'),
              _text('disc_number', 'Disc'),
              _text('album', 'Record'),
            ],
          ),
        },
      ),
    );
    final state = await h.open();
    expect([for (final tag in state.tags) tag.label], ['Style', 'Record']);
    expect(state.stored, {'genre': null, 'album': 'Morning'});
    expect(state.title, 'Morning');
    expect(state.reach, 'Applies to all 2 tracks');
    expect(state.namePlaces, isNull);
    expect(state.facts?.trackCount, 2);
    expect(state.writesFile, isFalse);
  });

  test('an artist has a name alone, and the places where it stands', () async {
    final h = await GetInfoCollectionHarness.create(theBand);
    final state = await h.open();
    expect(
      [for (final tag in state.tags) (tag.key, tag.label)],
      [('artist', 'Name')],
    );
    expect(state.stored, {'artist': 'The Band'});
    expect(state.title, 'The Band');
    expect(state.reach, 'Renames the artist on 4 tracks');
    expect(
      [for (final album in state.namePlaces!.albums) album.title],
      ['Morning', 'Evening'],
    );
    expect(state.namePlaces?.singleCount, 1);
    expect(state.facts, isA<ArtistInfoFacts>());
  });

  test(
    'a single has the tags of a track but its track and disc number',
    () async {
      final h = await GetInfoHarness.create(uuid: 's');
      expect(
        [for (final tag in (await h.open()).tags) tag.key],
        ['title', 'artist', 'album', 'album_artist', 'year', 'date', 'genre'],
      );
    },
  );
}

void _noNamedTrackTest() {
  test('an artist whose name is on no track any more does not offer to edit '
      'it', () async {
    final h = await GetInfoCollectionHarness.create(theBand);
    for (final uuid in const ['a', 'b', 'c', 's']) {
      await h.writeMetadata(
        uuid,
        const TrackmetadataCompanion(
          artist: Value('Trio'),
          albumArtist: Value('Trio'),
        ),
      );
    }
    final state = await h.open();
    expect(state.reach, 'Renames the artist on 0 tracks');
    expect(state.offersEdit, isFalse);
    h.commands.pressEdit();
    expect(h.state.isEditing, isFalse);
  });
}

void _mixedTagTests() {
  test('a tag that differs among the tracks has no value but a line that names '
      'them, which is back once a typed value is emptied', () async {
    final h = await GetInfoCollectionHarness.create(firstAlbum);
    await h.giveGenres({'a': 'Folk', 'b': 'Ambient'});
    await h.writeMetadata('a', const TrackmetadataCompanion(year: Value(1970)));
    await h.edit();
    expect(h.state.mixed, {
      'genre': 'Tracks have multiple genres: Ambient, Folk',
      'year': 'Only some tracks have a year: 1970',
    });
    expect(h.state.stored, {
      'album': 'Morning',
      'album_artist': 'The Band',
      'date': null,
    });

    h.type({'genre': 'J'});
    expect(h.state.hasUnsavedChanges, isTrue);
    h.type({'genre': null});
    expect(h.state.edit, const MetadataEdit.empty());
    expect(h.state.hasUnsavedChanges, isFalse);
  });
}

void _convertTests() {
  test('Convert opens the choice of a format for the album, and is not offered '
      'offline', () async {
    final h = await GetInfoCollectionHarness.create(firstAlbum);
    expect((await h.open()).offersConvert, isTrue);
    h.commands.pressConvert();
    expect(h.destinations, [const OpenConvert(firstAlbum)]);

    h.goOffline();
    await h.shows((state) => !state.offersConvert);
    h.commands.pressConvert();
    expect(h.destinations, hasLength(1));
  });
}

void _whereaboutsTests() {
  test('an album that could not be read says so and offers nothing', () async {
    final h = await GetInfoCollectionHarness.create(firstAlbum);
    h.reads.areMembersFailing = true;
    final state = await h.shows((state) => state.status is ErrorStatus);
    expect(
      state.status,
      const ErrorStatus(message: "Couldn't load the info.", canRetry: false),
    );
    expect(state.title, isNull);
    expect(state.offersEdit, isFalse);
    expect(state.offersConvert, isFalse);
  });

  test(
    'an album or an artist that a sync removes is said to be gone, and the '
    'unsaved changes go with it',
    withoutShortWaits(() async {
      for (final (opened, typed, gone, message) in const [
        (
          firstAlbum,
          {'genre': 'Jazz'},
          ['a', 'b'],
          'This album is no longer in your library.',
        ),
        (
          theBand,
          {'artist': 'Trio'},
          ['a', 'b', 'c', 's'],
          'This artist is no longer in your library.',
        ),
      ]) {
        final h = await GetInfoCollectionHarness.create(opened);
        await h.edit(typed);
        await h.removeFromLibrary(gone);
        final state = await h.shows((state) => state.status is EmptyStatus);
        expect(state.status, EmptyStatus(message: message));
        expect(state.isEditing, isFalse);
        expect(state.offersEdit, isFalse);
        expect(state.offersConvert, isFalse);
        expect(h.commands.pressBack(), isFalse);
        h.commands
          ..pressSave()
          ..pressConvert();
        expect(await h.queued(), isEmpty);
        expect(h.destinations, isEmpty);
      }
    }),
  );

  test(
    'after an album was given the name or the artist of another one, the '
    'page shows and edits the album its tracks are on',
    withoutShortWaits(() async {
      const other = (artist: (20, 'Trio'), album: (30, 'Night'));
      for (final (typed, title, artist, moved) in const [
        (
          {'album': 'Evening'},
          'Evening',
          'The Band',
          AlbumScope(artistId: 7, albumId: 2),
        ),
        (
          {'album': 'Night', 'album_artist': 'Trio'},
          'Night',
          'Trio',
          AlbumScope(artistId: 20, albumId: 30),
        ),
      ]) {
        final h = await GetInfoCollectionHarness.create(
          firstAlbum,
          otherTracks: [placedTrack('x', other.artist, other.album)],
        );
        await h.edit(typed);
        await h.save();
        expect(await h.told(1), ['Saved']);
        expect(h.state.artist, artist);
        await h.syncFromServer();
        final state = await h.shows((state) => state.facts?.trackCount == 3);
        expect(state.status, const ReadyStatus());
        expect(state.title, title);
        h.commands.pressConvert();
        expect(h.destinations, [OpenConvert(moved)]);
      }
    }),
  );
}

void _drawnFactTests() {
  test('an album names its artist, and counts the files that a save can '
      'rewrite, which the question says too', () async {
    final h = await GetInfoCollectionHarness.create(firstAlbum);
    await h.writeMetadata(
      'a',
      const TrackmetadataCompanion(codec: Value('pcm_s16le')),
    );
    final opened = await h.open();
    expect((opened.artist, opened.fileCount), ('The Band', 1));

    h.commands.pressEdit();
    h.type({'album_artist': 'Trio'});
    h.commands.setWritesFile(writesFile: true);
    final question = await h.save();
    expect(question?.body, contains(' 1 file '));
    h.answer(yes: false);
  });

  test('an album artist that was just saved is named before the album is read '
      'again', () {
    final state = buildGetInfoCollectionState(
      (
        status: const ReadyStatus(),
        tabName: 'Library',
        info: AlbumInfo(
          album: const AlbumUI(id: 1, artist: 'The Band', artistId: 7),
          editedTracks: const [],
          facts: const AlbumInfoFacts(
            trackCount: 0,
            length: null,
            serverBytes: null,
            downloadedCount: 0,
            addedAt: 0,
            format: null,
            discCount: null,
            downloadedQuality: null,
          ),
        ),
        tags: const [],
        offersConvert: false,
        serverSave: null,
      ),
      (
        isEditing: false,
        edit: const MetadataEdit.empty(),
        justSaved: const MetadataEdit.empty().set('album_artist', 'Trio'),
        writesFile: null,
        isSaving: false,
        suggestions: null,
      ),
    );
    expect(state.artist, 'Trio');
  });

  test('an artist has no artist of its own to name', () async {
    final h = await GetInfoCollectionHarness.create(theBand);
    final state = await h.open();
    expect((state.artist, state.fileCount), (null, 4));
  });
}
