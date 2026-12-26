import 'dart:async';

import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:frontend/api/library_tools_api.dart';
import 'package:frontend/models/dto/library_tools_dtos.dart';
import 'package:frontend/models/feature_blocks.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/playback/audio_dependencies.dart';
import 'package:frontend/playback/audio_focus.dart';
import 'package:frontend/playback/media_token_binding.dart';
import 'package:frontend/playback/playback_engine.dart';
import 'package:frontend/playback/preview_engine.dart';
import 'package:frontend/playback/preview_player.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/scenarios/fakes/sample_library.dart';
import 'package:frontend/services/clock.dart';
import 'package:frontend/services/feature_providers.dart';
import 'package:frontend/services/session_service.dart';

TrackUI _first(bool Function(TrackUI) test) =>
    sampleLibrary.tracks.firstWhere(test);

final _harbour = _first((track) => track.title == 'Glass Harbour');
final _harbourCopy = _first(
  (track) =>
      track.artistId == _harbour.artistId && track.uuidId != _harbour.uuidId,
);
final _coast = _first((track) => track.artist == 'Lantern Coast');
final _coastCopy = _first(
  (track) => track.artist == 'Lantern Coast' && track.uuidId != _coast.uuidId,
);

/// The copy [of] a track, with what the server says of its own file.
DuplicatePairTrackDto _copy(
  TrackUI copy, {
  required TrackUI of,
  required String codec,
  required double bitrateKbps,
}) => DuplicatePairTrackDto(
  uuidId: copy.uuidId,
  revision: copy.revision,
  title: of.title,
  artist: of.artist,
  album: of.album,
  codec: codec,
  bitrateKbps: bitrateKbps,
  sampleRateHz: 44100,
  channels: 2,
  durationS: of.duration,
  addedAt: of.createdAt,
  masterPresent: true,
);

DuplicatePairDto _pair(TrackUI a, TrackUI b) => DuplicatePairDto(
  uuidA: a.uuidId,
  uuidB: b.uuidId,
  kind: 'fingerprint',
  band: 'strong',
  score: 0.9,
  status: 'open',
  trackA: _copy(a, of: a, codec: 'flac', bitrateKbps: 900),
  trackB: _copy(b, of: a, codec: 'mp3', bitrateKbps: 320),
);

/// Two open pairs of the sample library, in memory.
class ScenarioDuplicates implements DuplicatePairsApi {
  var _pairs = [_pair(_harbour, _harbourCopy), _pair(_coast, _coastCopy)];

  List<Override> get overrides => [
    duplicatePairsApiProvider.overrideWithValue(this),
    offlineModeProvider.overrideWithBuild((_, _) => false),
    serverBlockedProvider.overrideWithValue(ServerBlockedReason.none),
    zoneOffsetProvider.overrideWithValue((_) => Duration.zero),
    streamsUnavailableNowProvider.overrideWithValue(false),
    libraryTrackProvider.overrideWith(
      (ref, uuid) => Stream.value(
        sampleLibrary.tracks.where((it) => it.uuidId == uuid).firstOrNull,
      ),
    ),
    libraryToolsFeatureProvider.overrideWith(
      (ref) async => const AdvertisedFeature(
        LibraryToolsFeature(
          version: 1,
          serverDelete: true,
          duplicateReview: true,
        ),
        fromCache: false,
      ),
    ),
    previewEngineFactoryProvider.overrideWithValue(_SilentEngine.new),
    previewSourceUrisProvider.overrideWithValue(
      PreviewSourceUris(
        baseUrl: 'http://scenario.invalid',
        mediaToken: 'scenario',
        mayAttachToken: () async => true,
        isOffline: () => false,
      ),
    ),
    audioSessionPortProvider.overrideWithValue(const _NoSessionEvents()),
  ];

  @override
  Future<void> whenVerified() async {}

  @override
  Future<DuplicatePairPageDto> listDuplicates({
    String? status,
    String? after,
    int? limit,
    bool waitForBinding = true,
  }) async => DuplicatePairPageDto(
    pairs: [..._pairs.where((pair) => pair.status == status)],
    nextAfter: null,
  );

  @override
  Future<DuplicateSummaryDto> duplicateSummary({
    bool waitForBinding = true,
  }) async {
    final checked = sampleLibrary.tracks.length;
    DuplicateBandCountsDto counts({required bool isUsed}) =>
        DuplicateBandCountsDto(
          open: isUsed ? _countOn('open') : 0,
          dismissed: isUsed ? _countOn('dismissed') : 0,
        );
    return DuplicateSummaryDto(
      exact: counts(isUsed: false),
      strong: counts(isUsed: true),
      possible: counts(isUsed: false),
      exactCoverage: ExactCoverageDto(
        pending: 0,
        current: checked,
        failed: 0,
        unsupported: 0,
      ),
      fingerprintCoverage: FingerprintCoverageDto(
        pending: 0,
        current: checked,
        unavailable: 0,
        tooShort: 0,
        lowInformation: 0,
        failed: 0,
      ),
      matchCoverage: MatchCoverageDto(pending: 0, current: checked),
      fingerprinter: 'fpcalc',
    );
  }

  int _countOn(String status) =>
      _pairs.where((pair) => pair.status == status).length;

  @override
  Future<DuplicatePairStatusDto> dismissPair(String uuidA, String uuidB) =>
      _move(uuidA, uuidB, 'dismissed');

  @override
  Future<DuplicatePairStatusDto> restorePair(String uuidA, String uuidB) =>
      _move(uuidA, uuidB, 'open');

  Future<DuplicatePairStatusDto> _move(
    String a,
    String b,
    String status,
  ) async {
    _pairs = [
      for (final pair in _pairs)
        pair.uuidA == a && pair.uuidB == b
            ? DuplicatePairDto(
                uuidA: a,
                uuidB: b,
                kind: pair.kind,
                band: pair.band,
                score: pair.score,
                status: status,
                trackA: pair.trackA,
                trackB: pair.trackB,
              )
            : pair,
    ];
    return DuplicatePairStatusDto(uuidA: a, uuidB: b, status: status);
  }

  /// The copy of the first pair that a scripted deletion is of.
  TrackUI get deletedCopy => _harbour;
}

/// Loads any file at once and plays it without a sound and without moving on.
class _SilentEngine implements PreviewEngine {
  final _transport = StreamController<EngineTransportState>.broadcast();
  final _positions = StreamController<Duration>.broadcast();

  @override
  Future<Duration?> load(Uri uri) async => _harbour.duration == null
      ? null
      : Duration(seconds: _harbour.duration!.toInt());

  @override
  Future<void> play() async {}

  @override
  Future<void> pause() async {}

  @override
  Future<void> seek(Duration position) async => _positions.add(position);

  @override
  Future<void> stop() async {}

  @override
  Stream<EngineTransportState> get transportStates => _transport.stream;

  @override
  Stream<Duration> get positions => _positions.stream;

  @override
  void dispose() {
    unawaited(_transport.close());
    unawaited(_positions.close());
  }
}

class _NoSessionEvents implements AudioSessionPort {
  const _NoSessionEvents();

  @override
  Stream<AudioSessionEvent> get events => const Stream.empty();
}
