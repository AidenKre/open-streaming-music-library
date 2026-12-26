import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/library/library_viewmodel.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/destination_payloads.dart';
import 'package:frontend/models/library_sort.dart';
import 'package:frontend/models/media_kind.dart';

import '../../helpers/run_async_until.dart';
import '../../helpers/short_timers.dart';
import 'library_page_harness.dart';

void main() {
  _anewTests();
  _tabTests();
  _filterTests();
  _topTests();
  _lateAnswerTests();
}

void _anewTests() {
  test(
    'opened anew the Library has the tab, filter and mode that are asked for, '
    'no text and no picks, and each tab has its order',
    withoutShortWaits(() async {
      final h = await LibraryPageHarness.create();
      await h.open(MediaKind.albums);
      h.commands
        ..chooseSort(LibrarySort.year)
        ..pressSelect();
      await h.pick(MediaKind.albums, ['Moth']);
      await h.show(MediaKind.tracks);
      h.commands
        ..chooseSort(LibrarySort.title)
        ..submitSearchText('dust');
      await h.showsRows(['Dust']);

      h.commands.openWith(
        const OpenLibrary(tab: MediaKind.singles, pick: PickPurpose.download),
      );
      final pick = await h.showsRows(['Coral', 'Beam']);
      expect(pick.tab, MediaKind.singles);
      expect(pick.mode, const PickMode(PickPurpose.download));
      expect(pick.searchText, '');
      expect(pick.picked.counts, isEmpty);

      h.commands.openWith(
        const OpenLibrary(tab: MediaKind.albums, downloadedOnly: true),
      );
      final albums = await h.showsRows(['Moth']);
      expect(albums.mode, const BrowseMode());
      expect(albums.isDownloadedOnly, isTrue);
      expect(albums.selectedIds, isEmpty);
      expect(albums.sort, LibrarySort.year);
      expect((await h.show(MediaKind.tracks)).sort, LibrarySort.title);
    }),
  );
}

void _tabTests() {
  test('without a named tab a pick opens on the albums and anything else on '
      'the artists', () async {
    final h = await LibraryPageHarness.create();
    await h.open(MediaKind.tracks);
    for (final (library, tab) in const [
      (OpenLibrary(), MediaKind.artists),
      (OpenLibrary(pick: PickPurpose.download), MediaKind.albums),
      (OpenLibrary(downloadedOnly: true), MediaKind.artists),
      (OpenLibrary(pick: PickPurpose.convert), MediaKind.albums),
      (
        OpenLibrary(tab: MediaKind.artists, pick: PickPurpose.convert),
        MediaKind.artists,
      ),
      (OpenLibrary(tab: MediaKind.singles), MediaKind.singles),
    ]) {
      h.commands.openWith(library);
      expect(h.state.tab, tab, reason: '${library.fields}');
    }
  });
}

void _filterTests() {
  test('a Downloaded filter that was asked for stays on when the connection '
      'comes back', () async {
    final h = await LibraryPageHarness.create();
    await h.open();
    h.commands.openWith(const OpenLibrary(downloadedOnly: true));
    expect(h.state.isDownloadedOnly, isTrue);
    h.goOffline();
    await h.shows((state) => !state.canRefresh);
    h.goOnline();
    await h.shows((state) => state.canRefresh);
    expect(h.state.isDownloadedOnly, isTrue);
  });

  test('without one it starts on while offline, whatever was chosen before, '
      'and goes off with the connection', () async {
    final h = await LibraryPageHarness.create(offline: true);
    await h.open();
    // Off, and then on again, as the user's own choice.
    h.commands
      ..pressDownloaded()
      ..pressDownloaded()
      ..openWith(const OpenLibrary());
    expect(h.state.isDownloadedOnly, isTrue);
    h.goOnline();
    await h.shows((state) => state.canRefresh);
    expect(h.state.isDownloadedOnly, isFalse);

    h.commands
      ..pressDownloaded()
      ..openWith(const OpenLibrary());
    expect(h.state.isDownloadedOnly, isFalse);
  });
}

void _topTests() {
  test('opening it again as it is goes to the top, which picking does '
      'not', () async {
    final h = await LibraryPageHarness.create();
    final before = (await h.open()).listValue;
    h.commands
      ..pressSelect()
      ..tapRow(h.id('Ann'));
    expect(h.state.selectedIds, {'4'});
    expect(h.state.listValue, before);
    h.commands.openWith(const OpenLibrary());
    final opened = h.state.listValue;
    expect(opened, isNot(before));
    h.commands.openWith(const OpenLibrary());
    expect(h.state.listValue, isNot(opened));
  });
}

void _lateAnswerTests() {
  test(
    'an action accepted after the Library was opened for a pick does not end '
    'that pick',
    withoutShortWaits(() async {
      final h = await LibraryPageHarness.create();
      await h.open();
      h.commands.pressSelect();
      await h.pick(MediaKind.artists, ['Ann']);
      final gate = Completer<void>();
      h.actions.startGate = gate.future;
      h.commands.pressPlaySelected();
      await turnsUntil(() => h.actions.calls.isNotEmpty, reason: 'the start');
      h.commands.openWith(const OpenLibrary(pick: PickPurpose.convert));
      gate.complete();
      await h.shows((state) => !state.isBusy);
      expect(h.state.mode, const PickMode(PickPurpose.convert));
    }),
  );
}
