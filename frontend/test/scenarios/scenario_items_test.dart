import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/list_query.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/models/playable_list.dart';
import 'package:frontend/playback/audio_providers.dart';
import 'package:frontend/scenarios/fakes/item_menu_fakes.dart';
import 'package:frontend/scenarios/fakes/sample_library.dart';
import 'package:frontend/services/download_providers.dart';

import '../helpers/test_container.dart';

void main() {
  _summaryTests();
  _playTests();
  _currentTrackTests();
}

/// 'Salt and Signal', of which 'Soft Moon', 'Second Sky', 'Amber Garden' and
/// 'Dust Static' are on the device: 216, 291, 205 and 194 seconds.
const _album = AlbumScope(artistId: 1, albumId: 1);

void _summaryTests() {
  test('the summary of an album has the size and the quality of the downloads '
      'it has now, and neither without one', () async {
    final items = ScenarioItems();
    final [saltLine, _, _, softMoon, ...] = sampleLibrary.tracksOf(
      sampleLibrary.albums.first,
    );
    Future<(int?, String?)> onDevice() async {
      final summary = (await items.library
          .watchAlbumSummary(_album, downloadedArtFirst: false)
          .first)!;
      return (summary.downloadedBytes, summary.downloadedQuality);
    }

    // 24000 bytes a second, at 192 kbps.
    expect(await onDevice(), (906 * 24000, '192'));
    items.deleteDownloads(TrackScope(softMoon));
    expect(await onDevice(), (690 * 24000, '192'));
    items.deleteDownloads(_album);
    expect(await onDevice(), (null, null));
    items.addDownloads(TrackScope(saltLine));
    expect(await onDevice(), (201 * 24000, '192'));
  });
}

void _playTests() {
  test('offline a list offers Play only if it has a track on the device', () {
    final container = testContainer(
      overrides: ScenarioItems(isOffline: true).overrides,
    );
    bool? canPlay(MediaKind kind) =>
        container.read(canPlayListProvider(QueryList(ListQuery(kind: kind))));

    // No single is on the device.
    expect(canPlay(MediaKind.singles), isFalse);
    expect(canPlay(MediaKind.tracks), isTrue);
  });
}

void _currentTrackTests() {
  test('the current track is the one the state of the player has, before and '
      'after another one is played', () async {
    final items = ScenarioItems(playing: sampleLibrary.playing);
    final container = testContainer(overrides: items.overrides);
    final next = sampleLibrary.queue.first;
    final changed = Completer<void>();
    container.listen(
      queuePlayerProvider.select((it) => it.playback.currentTrack?.uuidId),
      (_, uuid) {
        if (uuid == next.uuidId) changed.complete();
      },
    );
    (String?, String?, bool) read() => (
      container.read(currentTrackProvider)?.uuidId,
      container.read(queuePlayerProvider).playback.currentTrack?.uuidId,
      container.read(audioPlayWhenReadyProvider),
    );

    final first = sampleLibrary.playing.uuidId;
    expect(read(), (first, first, true));

    items.play(next);
    await changed.future;

    expect(read(), (next.uuidId, next.uuidId, true));
  });
}
