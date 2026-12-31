// A copy of the pair on screen that the library on this device has at a newer
// revision than the list.
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/dto/library_tools_dtos.dart';
import 'package:frontend/models/track_selection.dart';
import 'package:frontend/providers/providers.dart';

import '../../helpers/run_async_until.dart';
import 'duplicates_harness.dart';

void main() {
  _editTests();
  _syncTests();
  _onceTests();
}

/// The server's pairs, with the copy [uuid] at [revision] and titled 'New'.
List<DuplicatePairDto> _changed(String uuid, {int revision = 2}) {
  final copy = dupTrack(uuid, revision: revision, title: 'New');
  return [
    for (final pair in fivePairs())
      dupPair(
        pair.uuidA,
        pair.uuidB,
        band: pair.band,
        score: pair.score,
        trackA: pair.uuidA == uuid ? copy : null,
        trackB: pair.uuidB == uuid ? copy : null,
      ),
  ];
}

/// Waits until the list was asked for [count] times, and for no more after it.
Future<void> _expectReads(DuplicatesHarness h, int count) async {
  await turnsUntil(() => h.lists.length >= count, reason: '$count reads');
  await pumpEventQueue();
  expect(h.lists, hasLength(count));
}

/// Waits until the page has heard that the library has [uuid] at [revision].
Future<void> _hears(DuplicatesHarness h, String uuid, int revision) =>
    h.offers((state) => state.copies[uuid]?.track?.revision == revision);

void _editTests() {
  test('after the tags of one copy were edited the list is read once more, and '
      'the other copy can be deleted', () async {
    final h = await DuplicatesHarness.opened();
    await h.offers((state) => state.canDelete);
    h.server.pairs = _changed('m2');
    h.library = [libraryTrack('m2', revision: 2)];
    await h.shows((state) => state.pair?.b.title == 'New');
    await _expectReads(h, 2);

    h.copyCommands.pressDelete('m1');
    final request = (h.destinations.single as OpenDeletionReview).request;
    expect(
      request.mustRemain,
      const SelectedTrack(uuid: 'm2', baseRevision: 2),
    );
  });

  test('a newer version that the library has when the copies are drawn has the '
      'list read again', () async {
    final h = await DuplicatesHarness.opened();
    h.hideCopies();
    for (final uuid in ['m1', 'm2']) {
      h.container.listen(libraryTrackProvider(uuid), (_, _) {});
    }
    h.library = [libraryTrack('m1', revision: 2)];
    await h.container.pump();
    await _expectReads(h, 1);

    h.server.pairs = _changed('m1');
    h.drawCopies();
    await h.shows((state) => state.pair?.a.title == 'New');
    await _expectReads(h, 2);
  });
}

void _syncTests() {
  test('a sync reads the list again only when it brings a newer version of a '
      'copy on screen, which stays on screen', () async {
    final h = await DuplicatesHarness.opened();
    await h.goTo('f');
    final read = h.lists.length;

    // Another track, and a copy that is older here than in the list.
    h.library = [
      libraryTrack('q7', revision: 9),
      libraryTrack('f1', revision: 0),
    ];
    h.runSync();
    await _hears(h, 'f1', 0);
    await _expectReads(h, read);
    expect(h.summaries, 2);

    h.server.pairs = _changed('f1');
    h.states.clear();
    h.library = [libraryTrack('f1', revision: 2)];
    h.runSync();
    await h.shows((state) => state.pair?.a.title == 'New');
    expect({for (final state in h.states) state.letter}, {'f'});
    expect(h.lists[read], 'listDuplicates open null');
  });
}

void _onceTests() {
  test('the list is read once for one change while the server still gives the '
      'old version', () async {
    final h = await DuplicatesHarness.opened();
    h.library = [libraryTrack('m1', revision: 2)];
    await _expectReads(h, 2);
    h.library = [libraryTrack('m1', revision: 2, size: 5)];
    await h.offers((state) => state.copies['m1']?.track?.masterSizeBytes == 5);
    await _expectReads(h, 2);

    h.library = [libraryTrack('m1', revision: 3)];
    await _expectReads(h, 3);
  });

  test('two copies that changed while the list was read have it read once more '
      'while the server still gives the old versions', () async {
    final h = await DuplicatesHarness.opened();
    h.server.held.add(DuplicatesCall.list);
    h
      ..coverWith(const OpenStats())
      ..goBack();
    h.library = [
      libraryTrack('m1', revision: 2),
      libraryTrack('m2', revision: 2),
    ];
    await _hears(h, 'm1', 2);
    await _hears(h, 'm2', 2);
    await _expectReads(h, 2);

    await h.release(DuplicatesCall.list);
    await h.release(DuplicatesCall.list);
    await _expectReads(h, 3);
  });

  test('a change that comes while the list is read is asked for after that '
      'read', () async {
    final h = await DuplicatesHarness.opened();
    h.server.held.add(DuplicatesCall.list);
    h
      ..coverWith(const OpenStats())
      ..goBack();
    h.server.pairs = _changed('m2');
    h.library = [libraryTrack('m2', revision: 2)];
    await _hears(h, 'm2', 2);
    await _expectReads(h, 2);

    // The answer from before the change.
    await h.release(DuplicatesCall.list);
    await h.release(DuplicatesCall.list);
    await h.shows((state) => state.pair?.b.title == 'New');
    await _expectReads(h, 3);
  });

  test('offline a newer version reads nothing, and the list is read for it '
      'once online', () async {
    final h = await DuplicatesHarness.opened();
    h.goOffline();
    h.library = [libraryTrack('m1', revision: 2)];
    await _hears(h, 'm1', 2);
    await _expectReads(h, 1);
    h.goOnline();
    await _expectReads(h, 3);
  });
}
