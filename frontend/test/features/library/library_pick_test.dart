import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/features/library/library_viewmodel.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/destination_payloads.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/condition_texts.dart';
import 'package:frontend/models/media_kind.dart';

import '../../helpers/short_timers.dart';
import 'library_page_harness.dart';

/// The page in a pick for [purpose], on [tab].
Future<LibraryPageHarness> _picking(
  PickPurpose purpose, {
  MediaKind tab = MediaKind.albums,
  Set<String> onDevice = const {'m2'},
}) async {
  final h = await LibraryPageHarness.create(onDevice: onDevice);
  await h.open(tab);
  h.commands.openWith(OpenLibrary(tab: tab, pick: purpose));
  return h;
}

extension on LibraryPageHarness {
  Future<void> writeCodec(String uuid, String? codec) =>
      writeMetadata(uuid, TrackmetadataCompanion(codec: Value(codec)));

  /// Waits until the bar of the pick says [size] for so many [tracks].
  Future<void> showsSize(String? size, {required int tracks}) => shows(
    (state) => state.pickedSize == size && state.picked.trackCount == tracks,
  );

  Future<void> showsBadges(Map<String, String> badges) => shows(
    (state) =>
        state.badges.length == badges.length &&
        badges.entries.every((badge) => state.badges[badge.key] == badge.value),
  );
}

void main() {
  _filterTests();
  _nothingPassesTests();
  _connectionTests();
  _deviceBadgeTests();
  _fileBadgeTests();
  _refusedTests();
  _downloadSizeTests();
  _originalSizeTests();
  _convertSizeTests();
  _offerTests();
}

const _everyTrack = ['Dust', 'Ember', 'Glow', 'Beam', 'Fog', 'Coral'];

void _filterTests() {
  for (final (purpose, title, label, kept) in const [
    (
      PickPurpose.download,
      'Download',
      'Not on device',
      ['Ember', 'Glow', 'Beam', 'Fog', 'Coral'],
    ),
    (
      PickPurpose.convert,
      'Convert',
      'FLAC only',
      ['Dust', 'Glow', 'Beam', 'Fog', 'Coral'],
    ),
  ]) {
    test(
      'a pick to ${purpose.name} has a filter of its own, off at first, and '
      'with it on a picked album is only its tracks that pass',
      withoutShortWaits(() async {
        final h = await _picking(purpose);
        await h.writeCodec('m1', 'mp3');
        await h.pick(MediaKind.albums, ['Moth']);
        await h.show(MediaKind.tracks);
        final off = await h.showsRows(_everyTrack);
        expect(off.mode, PickMode(purpose));
        expect(off.picked.trackCount, 2);

        h.commands
          ..pressDownloaded()
          ..pressPickFilter();
        final on = await h.showsRows(kept);
        expect(on.mode, PickMode(purpose, isFilterOn: true));
        expect(on.picked.trackCount, 1);
        expect(on.isDownloadedOnly, isFalse);
        expect(on.picked.counts, {MediaKind.albums: 1});
        final mode = on.mode as PickMode;
        expect((mode.title, mode.filterLabel), (title, label));

        h.commands.openWith(OpenLibrary(pick: purpose));
        expect(h.state.mode, PickMode(purpose));
      }),
    );
  }
}

void _nothingPassesTests() {
  for (final (purpose, message) in const [
    (PickPurpose.download, 'Everything here is already on this device.'),
    (PickPurpose.convert, 'There are no FLAC files here.'),
  ]) {
    test(
      'a pick to ${purpose.name} whose filter leaves nothing says why, and of '
      'a search that there are no results',
      withoutShortWaits(() async {
        final h = await _picking(
          purpose,
          tab: MediaKind.singles,
          onDevice: const {'s2', 's3'},
        );
        await h.writeCodec('s2', 'mp3');
        await h.writeCodec('s3', 'mp3');
        await h.showsRows(['Coral', 'Beam']);

        h.commands.pressPickFilter();
        await h.shows((state) => state.status == EmptyStatus(message: message));

        h.commands.changeSearchText('cor');
        await h.shows(
          (state) =>
              state.status == EmptyStatus(message: noResultsMessage('cor')),
        );
      }),
    );
  }
}

void _connectionTests() {
  test(
    'a connection that goes while picking changes no list of the pick, but '
    'turns the Downloaded filter on for afterwards',
    withoutShortWaits(() async {
      final h = await _picking(PickPurpose.convert, tab: MediaKind.artists);
      h.goOffline();
      await h.shows((state) => !state.canRefresh);
      await h.showsRows(['Ann', 'Bo', 'Cy', 'Di']);
      h.commands.pressCancelPick();
      expect((await h.showsRows(['Ann'])).isDownloadedOnly, isTrue);
    }),
  );
}

void _deviceBadgeTests() {
  test(
    'in a pick for downloads an album says how much of it is on the device, '
    'and nothing when that is none',
    withoutShortWaits(() async {
      final h = await _picking(PickPurpose.download);
      await h.showsBadges({'23': '1 of 2'});
      await h.finishDownload('m1');
      await h.showsBadges({'23': 'On device'});
      await h.finishDownload('z1');
      await h.showsBadges({'23': 'On device', '21': 'On device'});
      h.commands.pressCancelPick();
      expect(h.state.badges, isEmpty);
    }),
  );
}

void _fileBadgeTests() {
  test(
    'in a pick to convert an album says the format its tracks share and the '
    'size of its files, and leaves out what is not known',
    withoutShortWaits(() async {
      final h = await _picking(PickPurpose.convert);
      await h.showsBadges({
        '23': 'FLAC · 50 MB',
        '22': 'FLAC',
        '21': 'FLAC · 41 MB',
      });
      await h.writeCodec('m1', 'mp3');
      await h.writeCodec('a1', null);
      await h.showsBadges({'23': '50 MB', '21': 'FLAC · 41 MB'});
    }),
  );
}

void _refusedTests() {
  test(
    'a track on the device cannot be picked for a download, and one whose '
    'download ends is no longer picked',
    withoutShortWaits(() async {
      final h = await _picking(PickPurpose.download, tab: MediaKind.tracks);
      await h.pick(MediaKind.tracks, ['Dust', 'Ember', 'Glow']);
      expect(h.state.onDeviceIds, {'m2'});
      expect(h.state.selectedIds, {'m1', 'z1'});
      await h.finishDownload('m1');
      final state = await h.shows((state) => state.onDeviceIds.length == 2);
      expect(state.onDeviceIds, {'m2', 'm1'});
      await h.showsSize('about 4.3 MB', tracks: 1);
      expect(h.state.selectedIds, {'z1'});
    }),
  );

  test(
    'a track on the device can be picked to convert, also after a pick for '
    'downloads',
    withoutShortWaits(() async {
      final h = await _picking(PickPurpose.download, tab: MediaKind.tracks);
      h.commands.openWith(
        const OpenLibrary(tab: MediaKind.tracks, pick: PickPurpose.convert),
      );
      await h.pick(MediaKind.tracks, ['Dust']);
      expect(h.state.onDeviceIds, isEmpty);
      expect(h.state.selectedIds, {'m2'});
    }),
  );
}

void _downloadSizeTests() {
  test(
    'the size of a download comes from the lengths and the quality that is '
    'set, and is unknown with a track of unknown length',
    withoutShortWaits(() async {
      final h = await _picking(PickPurpose.download);
      expect(h.state.pickedSize, isNull);
      await h.pick(MediaKind.albums, ['Moth', 'Air']);
      // Of the 3 tracks 'Dust' is on the device: 2 of 180 seconds at 192 kbps.
      await h.showsSize('about 8.6 MB', tracks: 3);
      h.commands.pressPickFilter();
      await h.showsSize('about 8.6 MB', tracks: 2);

      await h.setDownloadQuality('320');
      await h.showsSize('about 14 MB', tracks: 2);
      await h.pick(MediaKind.singles, ['Beam']);
      await h.showsSize(null, tracks: 3);
      await h.pick(MediaKind.singles, ['Beam']);
      await h.showsSize('about 14 MB', tracks: 2);
    }),
  );
}

void _originalSizeTests() {
  test(
    'the size of a download of the originals is that of the files on the '
    'server, and is unknown when one of them is',
    withoutShortWaits(() async {
      final h = await _picking(PickPurpose.download, onDevice: const {});
      await h.setDownloadQuality('original');
      await h.pick(MediaKind.singles, ['Beam']);
      await h.showsSize('12 MB', tracks: 1);
      await h.pick(MediaKind.albums, ['Moth']);
      await h.showsSize('62 MB', tracks: 3);
      await h.pick(MediaKind.albums, ['Air']);
      await h.showsSize(null, tracks: 4);
    }),
  );
}

void _convertSizeTests() {
  test(
    'the size of a pick to convert is that of the files on the server, each '
    'counted once',
    withoutShortWaits(() async {
      final h = await _picking(PickPurpose.convert);
      await h.pick(MediaKind.albums, ['Moth']);
      await h.pick(MediaKind.tracks, ['Dust', 'Beam']);
      await h.showsSize('62 MB', tracks: 3);
      await h.pick(MediaKind.tracks, ['Fog']);
      await h.showsSize(null, tracks: 4);
    }),
  );

  test(
    'a pick for downloads has no size when none of its tracks is left to '
    'fetch, or passes the filter',
    withoutShortWaits(() async {
      final h = await _picking(PickPurpose.download);
      await h.pick(MediaKind.albums, ['Zinc']);
      await h.showsSize('about 4.3 MB', tracks: 1);
      await h.finishDownload('z1');
      await h.showsSize(null, tracks: 1);
      h.commands.pressPickFilter();
      await h.showsSize(null, tracks: 0);
    }),
  );
}

void _offerTests() {
  test(
    'Convert is there only while the server converts',
    withoutShortWaits(() async {
      final h = await _picking(PickPurpose.convert);
      await h.pick(MediaKind.albums, ['Moth']);
      h.offersConvert = false;
      await h.shows((state) => !state.offersPickAction);
      h.commands.pressConvertPicked();
      await h.container.pump();
      expect(h.destinations, isEmpty);
      expect(h.state.isBusy, isFalse);
      h.offersConvert = true;
      await h.shows((state) => state.offersPickAction);
    }),
  );

  test(
    'Download is there only online, and never what the other pick is for',
    withoutShortWaits(() async {
      final h = await _picking(PickPurpose.download);
      await h.pick(MediaKind.albums, ['Zinc']);
      expect(h.state.offersPickAction, isTrue);
      h.commands
        ..pressConvertPicked()
        ..pressPlaySelected();
      expect(h.state.isBusy, isFalse);
      h.goOffline();
      await h.shows((state) => !state.offersPickAction);
      h.commands
        ..pressDownloadPicked()
        ..pressDownloadPickedQuality();
      await h.container.pump();
      expect(h.state.isBusy, isFalse);
      expect(h.actions.calls, isEmpty);
    }),
  );
}
