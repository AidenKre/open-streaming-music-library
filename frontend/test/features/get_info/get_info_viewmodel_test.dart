// What the Get info page of a track shows, and what it offers.
import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/features/get_info/get_info_viewmodel.dart';
import 'package:frontend/features/get_info/viewmodel/build_get_info_state.dart';
import 'package:frontend/features/get_info/viewmodel/get_info_reading.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/app/navigation.dart';
import 'package:frontend/models/app_info.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/metadata_edit.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers/library_seed.dart';
import '../../helpers/short_timers.dart';
import 'get_info_harness.dart';

void main() {
  _tagTests();
  _factTests();
  _totalTests();
  _convertTests();
  _goneTests();
  _notDrawnTests();
  _suggestionTests();
  _singleTests();
}

void _tagTests() {
  test('the page opens view-only, with the tags the server lists, in its order '
      'and under its names, also one the app does not know', () async {
    const composer = FieldDescriptor(
      key: 'composer',
      label: 'Composer',
      valueType: 'text',
    );
    const number = FieldDescriptor(
      key: 'track_number',
      label: 'No.',
      valueType: 'int',
    );
    const title = FieldDescriptor(
      key: 'title',
      label: 'Song',
      valueType: 'text',
    );
    final h = await GetInfoHarness.create(
      info: const AppInfo(
        entities: {
          'track': EntityInfo(fields: [composer, number, title]),
        },
      ),
    );
    final state = await h.open();
    expect(state.tags, [composer, number, title]);
    expect(state.stored, {
      'composer': null,
      'track_number': 1,
      'title': 'Noon',
    });
    expect(state.title, 'Noon');
    expect(state.tabName, 'Home');
    expect(state.isEditing, isFalse);
    expect(state.offersEdit, isTrue);
    expect(state.writesFile, isFalse);
  });

  test('a server that lists no tags leaves the page view-only', () async {
    final h = await GetInfoHarness.create(info: const AppInfo());
    final state = await h.open();
    expect(state.offersEdit, isFalse);
    h.commands.pressEdit();
    expect(h.state.isEditing, isFalse);
  });

  test('the page loads until the server has said what can be edited', () async {
    final answer = Completer<AppInfo>();
    final h = await GetInfoHarness.create(info: answer.future);
    final ready = h.open();
    expect(h.state.status, const LoadingStatus());
    expect(h.state.offersEdit, isFalse);
    answer.complete(editingServer);
    expect((await ready).offersEdit, isTrue);
  });

  test(
    'offline from the start, the tags are those the app has built in',
    () async {
      SharedPreferences.setMockInitialValues({});
      final h = await GetInfoHarness.create(offline: true, info: null);
      final state = await h.open();
      expect(
        [for (final tag in state.tags) tag.label],
        [
          'Title',
          'Artist',
          'Album',
          'Album artist',
          'Year',
          'Release date',
          'Genre',
          'Track number',
          'Disc number',
        ],
      );
      expect(state.offersEdit, isTrue);
    },
  );
}

void _factTests() {
  test('the facts are those of the file on the server and of the download, '
      'each in its place', () async {
    final h = await GetInfoHarness.create();
    await h.open();
    await (h.db.update(h.db.tracks)..where((t) => t.uuidId.equals('a'))).write(
      const TracksCompanion(
        masterSizeBytes: Value(9000),
        bitDepth: Value(24),
        filePath: Value('/local/a.opus'),
        fileSizeBytes: Value(400),
        downloadedQuality: Value('128'),
        downloadedBitrateKbps: Value(127),
      ),
    );
    final state = await h.shows((state) => state.facts.isOnDevice);
    expect(
      state.facts,
      const GetInfoFacts(
        codec: 'FLAC',
        bitrateKbps: 900,
        sampleRateHz: 44100,
        bitDepth: 24,
        length: Duration(minutes: 1),
        channels: 2,
        serverBytes: 9000,
        isOnDevice: true,
        deviceBytes: 400,
        deviceQuality: '128 kbps',
        path: '/local/a.opus',
      ),
    );
  });

  test('a download that turned out damaged is named as such, beside the path '
      'of its file', () async {
    final h = await GetInfoHarness.create();
    await h.open();
    await (h.db.update(h.db.tracks)..where((t) => t.uuidId.equals('a'))).write(
      const TracksCompanion(
        filePath: Value('/local/a.opus'),
        damagedFilePath: Value('/local/a.opus'),
      ),
    );
    final state = await h.shows((state) => state.facts.isDownloadDamaged);
    expect(state.facts.isOnDevice, isFalse);
    expect(state.facts.path, '/local/a.opus');
  });

  test('what is not known is null, and a track without a title or a download '
      'has what stands for them', () async {
    final h = await GetInfoHarness.create();
    await h.open();
    await h.writeMetadata(
      'a',
      const TrackmetadataCompanion(
        title: Value(null),
        codec: Value(null),
        bitrateKbps: Value(null),
        sampleRateHz: Value(null),
        duration: Value(null),
        channels: Value(null),
      ),
    );
    final state = await h.shows((state) => state.stored['title'] == null);
    expect(state.title, 'Unknown track');
    expect(
      state.facts,
      const GetInfoFacts(
        codec: null,
        bitrateKbps: null,
        sampleRateHz: null,
        bitDepth: null,
        length: null,
        channels: null,
        serverBytes: null,
        isOnDevice: false,
        deviceBytes: null,
        deviceQuality: null,
        path: null,
      ),
    );
  });
}

/// A track of the album 'Double', which has the ID 20.
SeedTrack _onDouble(String uuid, {required int number, required int? disc}) =>
    SeedTrack(
      uuid: uuid,
      title: uuid,
      artistId: 7,
      artist: 'The Band',
      albumId: 20,
      album: 'Double',
      trackNumber: number,
      discNumber: disc,
    );

void _totalTests() {
  Future<GetInfoState> opened(
    String uuid,
    List<SeedTrack> tracks,
    bool Function(GetInfoState state) isRead,
  ) async {
    final h = await GetInfoHarness.create(uuid: uuid, otherTracks: tracks);
    await h.open();
    final state = await h.shows(isRead);
    // Before Edit, Cancel and the switch can be pressed and change nothing.
    h.commands
      ..pressCancel()
      ..setWritesFile(writesFile: true);
    expect(h.state, state);
    return state;
  }

  test('the total of a track number counts the tracks of its disc, and that '
      'of a disc number the discs of the album', () async {
    final tracks = [
      _onDouble('one', number: 1, disc: 1),
      _onDouble('two', number: 2, disc: 1),
      _onDouble('three', number: 3, disc: 1),
      _onDouble('four', number: 1, disc: 2),
      _onDouble('five', number: 2, disc: 2),
    ];
    for (final (uuid, trackTotal) in [('two', 3), ('five', 2)]) {
      final state = await opened(uuid, tracks, (s) => s.trackTotal != null);
      expect((state.trackTotal, state.discTotal), (trackTotal, 2));
    }
  });

  test('a total that is not known, or is below the number, is none', () async {
    final unknownDisc = await opened('two', [
      _onDouble('one', number: 1, disc: null),
      _onDouble('two', number: 2, disc: 1),
    ], (s) => s.trackTotal != null);
    expect((unknownDisc.trackTotal, unknownDisc.discTotal), (2, null));

    final beyond = await opened('far', [
      _onDouble('far', number: 9, disc: 1),
      _onDouble('near', number: 1, disc: 1),
    ], (s) => s.discTotal != null);
    expect((beyond.trackTotal, beyond.discTotal), (null, 1));
  });

  test(
    'a track that arrives on the disc raises the total of an open page',
    () async {
      final h = await GetInfoHarness.create(
        uuid: 'one',
        otherTracks: [_onDouble('one', number: 1, disc: 1)],
      );
      await h.open();
      await h.shows((s) => s.trackTotal == 1);

      await h.syncNew(_onDouble('two', number: 2, disc: 1), revision: 100);

      expect((await h.shows((s) => s.trackTotal != 1)).trackTotal, 2);
    },
  );

  test('a stored disc number that the library does not have yet decides which '
      'tracks are counted', () async {
    final h = await GetInfoHarness.create(
      uuid: 'two',
      otherTracks: [
        _onDouble('one', number: 1, disc: 1),
        _onDouble('two', number: 2, disc: 1),
        _onDouble('three', number: 3, disc: 1),
        _onDouble('four', number: 1, disc: 2),
        _onDouble('five', number: 2, disc: 2),
      ],
    );
    await h.open();
    await h.shows((s) => s.trackTotal != null);

    final state =
        buildGetInfoState(h.container.read(getInfoReadingProvider(h.opened)), (
          isEditing: false,
          edit: const MetadataEdit.empty(),
          justSaved: const MetadataEdit.empty().set('disc_number', 2),
          writesFile: null,
          isSaving: false,
          suggestions: null,
        ));

    expect(state.trackTotal, 2);
  });
}

void _convertTests() {
  test('Convert opens the choice of a format for the track, and is not offered '
      'offline', () async {
    final h = await GetInfoHarness.create();
    expect((await h.open()).offersConvert, isTrue);
    h.commands.pressConvert();
    expect(h.destinations, [OpenConvert(h.opened)]);

    h.goOffline();
    await h.shows((state) => !state.offersConvert);
    h.commands.pressConvert();
    expect(h.destinations, hasLength(1));
  });
}

void _goneTests() {
  test('a track that a sync removes is said to be gone, and nothing can be '
      'done with it', () async {
    final h = await GetInfoHarness.create();
    await h.open();
    await h.removeFromLibrary(['a']);
    final state = await h.shows(
      (state) =>
          state.status ==
          const EmptyStatus(
            message: 'This track is no longer in your library.',
          ),
    );
    expect(state.offersEdit, isFalse);
    expect(state.offersConvert, isFalse);
    h.commands
      ..pressEdit()
      ..pressConvert();
    expect(h.state.isEditing, isFalse);
    expect(h.destinations, isEmpty);
  });
}

void _notDrawnTests() {
  test('an open page that is not drawn keeps what was typed', () async {
    final h = await GetInfoHarness.create();
    h.container
        .read(navigationCommandsProvider)
        .open(OpenGetInfo(TrackScope(h.opened.track)));
    await h.edit({'title': 'Midday'});
    h.leave();
    await h.container.pump();
    h.goOffline();
    await h.container.pump();

    final state = await h.open();
    expect(state.isEditing, isTrue);
    expect(state.edit.values, {'title': 'Midday'});
  });
}

void _suggestionTests() {
  test(
    'the library suggests names for the tag that is typed in, until editing '
    'ends',
    withoutShortWaits(() async {
      final h = await GetInfoHarness.create();
      await h.edit({'album': 'eve'});
      final state = await h.shows((state) => state.suggestions != null);
      expect(state.suggestions?.key, 'album');
      expect(state.suggestions?.texts, ['Evening']);
      h.commands.pressCancel();
      expect(h.state.suggestions, isNull);
    }),
  );
}

void _singleTests() {
  test('a track on no album is a single, and one on an album is not', () async {
    for (final (uuid, isSingle) in [('s', true), ('a', false)]) {
      final h = await GetInfoHarness.create(uuid: uuid);
      expect((await h.open()).isSingle, isSingle, reason: uuid);
    }
  });
}
