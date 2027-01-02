// Duration, sample rate and channels are nullable end to end (wire DTO -> Drift
// -> TrackUI -> views / OS media item). Unknown is shown as "—" or "Unknown",
// never as 0.
import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/features/get_info/get_info.dart';
import 'package:frontend/models/dto/client_track_dto.dart';
import 'package:frontend/models/dto/track_metadata_dto.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/playback/audio_dependencies.dart';
import 'package:frontend/playback/audio_service_bridge.dart';
import 'package:frontend/providers/cover_art_cache_manager.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/services/app_info_service.dart';
import 'package:frontend/ui/common/value_line.dart';
import 'package:frontend/ui/widgets/track_tile.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import '../helpers/osml_app.dart';
import '../helpers/pump_app.dart';
import '../helpers/test_database.dart';
import '../helpers/test_offline.dart';

const _knownJson = {
  'title': 't',
  'codec': 'flac',
  'duration': 61.5,
  'bitrate_kbps': 900.0,
  'sample_rate_hz': 48000,
  'channels': 2,
  'has_album_art': false,
};

Map<String, dynamic> _unknownJson() => {
  ..._knownJson,
  'duration': null,
  'sample_rate_hz': null,
  'channels': null,
};

const _track = Track(
  uuidId: 'u-unknown',
  filePath: null,
  createdAt: 1,
  lastUpdated: 2,
  revision: 1,
);

const _meta = TrackmetadataData(
  uuidId: 'u-unknown',
  title: 'Unknown Props',
  artist: 'A',
  codec: 'flac',
  duration: 61.5,
  bitrateKbps: 900,
  sampleRateHz: 48000,
  channels: 2,
  hasAlbumArt: false,
);

Future<void> _insertUnknown(AppDatabase db, {String? album}) async {
  await db.into(db.tracks).insert(_track.toCompanion(true));
  await db
      .into(db.trackmetadata)
      .insert(
        _meta
            .copyWith(
              duration: const Value(null),
              sampleRateHz: const Value(null),
              channels: const Value(null),
              album: Value(album),
            )
            .toCompanion(true),
      );
}

/// [_track] with [_meta], its audio properties unknown (or [duration]).
TrackUI _unknownTrack({double? duration, String? album}) => TrackUI(
  uuidId: _track.uuidId,
  createdAt: _track.createdAt,
  lastUpdated: _track.lastUpdated,
  revision: 1,
  title: _meta.title,
  artist: _meta.artist,
  album: album,
  codec: _meta.codec,
  duration: duration,
  bitrateKbps: _meta.bitrateKbps,
  sampleRateHz: null,
  channels: null,
  hasAlbumArt: _meta.hasAlbumArt,
);

void main() {
  group('wire DTO', () {
    test('null audio properties parse as null', () {
      final dto = TrackMetadataDto.fromJson(_unknownJson());
      expect(dto.duration, isNull);
      expect(dto.sampleRateHz, isNull);
      expect(dto.channels, isNull);
    });

    // A pre-v10 server sends 0 as its "unknown" stand-in, and its later v10
    // upgrade bumps no revision, so the client would keep the 0 forever. None
    // of these can really be 0.
    test("a legacy server's 0 stand-in parses as unknown", () {
      final dto = TrackMetadataDto.fromJson({
        ..._knownJson,
        'duration': 0,
        'sample_rate_hz': 0,
        'channels': 0,
      });
      expect(dto.duration, isNull);
      expect(dto.sampleRateHz, isNull);
      expect(dto.channels, isNull);
    });

    test('known values still parse', () {
      final dto = TrackMetadataDto.fromJson(Map.of(_knownJson));
      expect(dto.duration, 61.5);
      expect(dto.sampleRateHz, 48000);
      expect(dto.channels, 2);
    });

    test('a synced unknown track is stored as NULL, not 0', () async {
      final db = testDatabase();
      final dto = ClientTrackDto.fromJson({
        'uuid_id': 'u1',
        'metadata': _unknownJson(),
        'created_at': 1,
        'last_updated': 2,
        'revision': 3,
      });
      await db.into(db.tracks).insert(tracksCompanionFromDto(dto));
      await db
          .into(db.trackmetadata)
          .insert(trackmetadataCompanionFromDto(dto));
      final row = await db
          .customSelect(
            'SELECT duration, sample_rate_hz, channels FROM trackmetadata',
          )
          .getSingle();
      expect(row.data, {
        'duration': null,
        'sample_rate_hz': null,
        'channels': null,
      });
    });
  });

  group('TrackUI', () {
    test('fromQueryRow keeps unknown as null', () async {
      final db = testDatabase();
      await _insertUnknown(db);
      final row = await db
          .customSelect(
            'SELECT t.*, tm.* FROM tracks t '
            'JOIN trackmetadata tm ON tm.uuid_id = t.uuid_id',
          )
          .getSingle();
      final ui = TrackUI.fromQueryRow(row);
      expect(ui.duration, isNull);
      expect(ui.sampleRateHz, isNull);
      expect(ui.channels, isNull);
    });

    test('formattedDuration shows an em dash for unknown', () {
      expect(_unknownTrack().formattedDuration, '—');
    });

    test('a real zero duration is still formatted as 0:00', () {
      final ui = _unknownTrack(duration: 0.0);
      expect(ui.formattedDuration, '0:00');
    });
  });

  _getInfo();

  testWidgets('TrackTile shows an unknown duration as —', (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          coverArtCacheProvider.overrideWithValue(
            CoverArtCacheManager.noop(
              api: testApiClient(
                'http://localhost:8000',
                MockClient((_) async => http.Response('', 404)),
              ),
            ),
          ),
        ],
        child: MaterialApp(
          home: Scaffold(body: TrackTile(track: _unknownTrack())),
        ),
      ),
    );
    expect(find.text('—'), findsOneWidget);
    expect(find.text('0:00'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  test('OS media item duration is null when unknown', () async {
    final bridge = AudioServiceBridge();
    bridge.updateNowPlaying(_unknownTrack());
    expect(bridge.mediaItem.value?.id, 'u-unknown');
    expect(bridge.mediaItem.value?.duration, isNull);
  });
}

void _getInfo() {
  for (final album in ['An album', null]) {
    testWidgets('Get info says of unknown properties that they are unknown, '
        '${album == null ? 'for a single' : 'on an album'}', (tester) async {
      final db = testDatabase();
      await _insertUnknown(db, album: album);
      await pumpApp(
        tester,
        GetInfoPage(track: TrackScope(_unknownTrack(album: album))),
        surface: const Size(1200, 4000),
        overrides: [
          databaseProvider.overrideWithValue(db),
          appInfoProvider.overrideWith((ref) async => defaultAppInfo()),
          offlineModeProvider.overrideWith(() => TestOffline(true)),
        ],
        wrap: (page, overrides) =>
            ProviderScope(overrides: overrides, child: osmlApp(.dark, page)),
      );
      await tester.pumpAndSettle();

      final values = {
        for (final line in tester.widgetList<ValueLine>(find.byType(ValueLine)))
          line.label: line.value,
      };
      expect(values['Duration'], 'Unknown');
      if (album == null) {
        // A single has its audio in one line, which leaves out what is unknown.
        expect(values['Quality'], 'FLAC · 900 kbps');
      } else {
        expect(values['Sample rate'], 'Unknown');
      }
      expect(values['Channels'], 'Unknown');
      expect(find.textContaining('null', findRichText: true), findsNothing);
      expect(find.text('0 Hz', findRichText: true), findsNothing);
      await teardownTree(tester);
    });
  }
}
