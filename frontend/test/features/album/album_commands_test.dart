import 'dart:async';
import 'dart:ui' show Rect;

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/album/album_viewmodel.dart';
import 'package:frontend/features/item_menu/item_menu_viewmodel.dart';
import 'package:frontend/models/app/confirm_prompt.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/destination_payloads.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/list_query.dart';
import 'package:frontend/models/playable_list.dart';
import 'package:frontend/playback/playback_requests.dart';

import '../../helpers/run_async_until.dart';
import '../../helpers/short_timers.dart';
import 'album_harness.dart';

typedef _Press = void Function(AlbumCommands commands);

const _refused = 'Nothing to play here right now.';

/// The commands that act on the album or on the selected tracks, with what
/// each is called on the model.
const _onSelected = <(String, _Press)>[
  ('play', _pressPlay),
  ('playNext', _pressPlayNext),
  ('addToQueue', _pressAddToQueue),
];
void _pressPlay(AlbumCommands commands) => commands.pressPlay();
void _pressShuffle(AlbumCommands commands) => commands.pressShuffle();
void _pressPlayNext(AlbumCommands commands) => commands.pressPlayNext();
void _pressAddToQueue(AlbumCommands commands) => commands.pressAddToQueue();

/// Starts select mode and taps the rows [ids].
Future<void> _select(AlbumHarness h, List<String> ids) async {
  h.commands().pressSelect();
  ids.forEach(h.commands().tapRow);
  await h.shows((state) => state.selected.length == ids.length);
}

final _albumList = QueryList(
  ListQuery.album(const AlbumScope(artistId: 4, albumId: 9)),
);

void main() {
  _startTests();
  _offlineTests();
  _busyTests();
  _rowTests();
  _downloadTests();
  _questionTests();
  _destinationTests();
  _selectionTests();
  _selectModeEndTests();
  _selectedTrackTests();
  _longAlbumSelectionTests();
}

void _startTests() {
  for (final (call, press) in const [
    ..._onSelected,
    ('shuffle', _pressShuffle),
  ]) {
    test('the album is asked to $call, and a refusal is told once', () async {
      final h = await AlbumHarness.create();
      await h.open();
      h.actions.scopeOutcome = const RejectedEmpty();
      await h.run(press);
      expect(h.actions.calls, ['$call album(4,9)']);
      expect([for (final toast in h.toasts) toast.message], [_refused]);
    });
  }

  test('a tap on the third row plays the album from there, whole', () async {
    final h = await AlbumHarness.create();
    await h.open();
    await h.run((commands) => commands.tapRow('g'));
    expect(h.actions.calls, ['playFrom g']);
    expect(h.actions.lists, [_albumList]);
  });
}

void _offlineTests() {
  test('offline with nothing on the device the album cannot be started, which '
      'one track on the device changes', () async {
    final h = await AlbumHarness.create(offline: true, onDevice: 0);
    final state = await h.open();
    expect(state.canPlay, isFalse);
    expect(state.playOffReason, 'Nothing here plays offline.');
    h.commands()
      ..pressPlay()
      ..pressShuffle()
      ..pressPlayNext()
      ..pressAddToQueue();
    await h.container.pump();
    expect(h.actions.calls, isEmpty);
    expect(h.toasts, isEmpty);

    await h.finishDownload('a');
    final playable = await h.shows((state) => state.canPlay);
    expect(playable.playOffReason, isNull);
    for (final (_, press) in _onSelected) {
      await h.run(press);
    }
    await h.run(_pressShuffle);
    expect(h.actions.calls, [
      'play album(4,9)',
      'playNext album(4,9)',
      'addToQueue album(4,9)',
      'shuffle album(4,9)',
    ]);
  });

  test('offline a tap on a row that is not on the device does nothing, and one '
      'on a row that is plays from it', () async {
    final h = await AlbumHarness.create(offline: true);
    await h.open();
    h.commands()
      ..tapRow('f')
      ..pressRowAction('f', ItemActionKind.playNext)
      ..tapRow('g');
    await turnsUntil(() => h.actions.calls.isNotEmpty, reason: 'the start');
    expect(h.actions.calls, ['playFrom g']);
    expect(h.actions.lists, [_albumList]);
  });
}

void _busyTests() {
  for (final (name, answer) in <(String, void Function(Completer<void>))>[
    ('an answer', (gate) => gate.complete()),
    ('an error', (gate) => gate.completeError(StateError('no queue'))),
  ]) {
    test('while a start is out the page is busy and starts nothing else, '
        'until $name', () async {
      final h = await AlbumHarness.create();
      await h.open();
      final gate = Completer<void>();
      h.actions.startGate = gate.future;
      h.commands().pressPlay();
      await h.shows((state) => state.isBusy);

      h.commands()
        ..pressPlay()
        ..pressShuffle()
        ..tapRow('g')
        ..pressRowAction('g', ItemActionKind.playNext)
        ..pressDownload()
        ..pressRowDownload('f')
        ..pressDeleteDownloads();
      h.goOffline();
      final offline = await h.shows((state) => !state.canRefresh);
      expect(offline.isBusy, isTrue, reason: 'the start is still out');
      expect(h.actions.calls, ['play album(4,9)']);
      expect(h.container.read(activePromptProvider), isNull);

      answer(gate);
      await h.shows((state) => !state.isBusy);
      h.actions.startGate = null;
      await h.run((commands) => commands.tapRow('g'));
      expect(h.actions.calls, ['play album(4,9)', 'playFrom g']);
      expect(h.actions.lists, [_albumList]);
    });
  }
}

void _rowTests() {
  test('a row can be played next or added to the queue; every other action, '
      'and a row that is not there, does nothing', () async {
    final h = await AlbumHarness.create();
    await h.open();
    final offered = [for (final action in hoverActions) action.kind];
    for (final kind in ItemActionKind.values) {
      if (!offered.contains(kind)) h.commands().pressRowAction('f', kind);
    }
    h.commands()
      ..tapRow('m1')
      ..pressRowDownload('m1')
      ..pressRowAction('m1', ItemActionKind.playNext);
    for (final kind in offered) {
      await h.run((commands) => commands.pressRowAction('f', kind));
    }
    expect(h.actions.calls, ['playNext track(f)', 'addToQueue track(f)']);
    expect(h.destinations, isEmpty);
  });
}

void _downloadTests() {
  test('Download asks for the album while a track of it is missing', () async {
    for (final (onDevice, calls) in [
      (3, ['download album(4,9)', 'play album(4,9)']),
      (9, ['play album(4,9)']),
    ]) {
      final h = await AlbumHarness.create(onDevice: onDevice);
      await h.open();
      h.commands().pressDownload();
      await h.shows((state) => !state.isBusy);
      await h.run(_pressPlay);
      expect(h.actions.calls, calls, reason: '$onDevice on the device');
    }
  });

  test('a download or a delete that did not go through is told', () async {
    for (final (press, message) in <(_Press, String)>[
      ((c) => c.pressDownload(), "Couldn't queue the downloads."),
      ((c) => c.pressRowDownload('f'), "Couldn't queue the download."),
      ((c) => c.pressDeleteDownloads(), "Couldn't delete the downloads."),
    ]) {
      final h = await AlbumHarness.create();
      await h.open();
      h.actions.downloadError = StateError('disk');
      await h.run((commands) {
        press(commands);
        if (h.container.read(activePromptProvider) case final question?) {
          h.container.read(promptCommandsProvider).confirm(question);
        }
      });
      expect([for (final toast in h.toasts) toast.message], [message]);
    }
  });
}

void _questionTests() {
  /// The question of Delete downloads, once that was pressed.
  ConfirmPrompt? ask(AlbumHarness h) {
    h.commands().pressDeleteDownloads();
    final question = h.container.read(activePromptProvider);
    return question;
  }

  test('Delete downloads asks first, with the number on the device, and only '
      'where there is one', () async {
    for (final (onDevice, title) in [
      (0, null),
      (1, 'Delete 1 download?'),
      (3, 'Delete 3 downloads?'),
    ]) {
      final h = await AlbumHarness.create(onDevice: onDevice);
      await h.open();
      expect(ask(h)?.title, title);
      expect(h.actions.calls, isEmpty);
    }
  });

  test('Cancel deletes nothing, and Delete deletes the downloads of the album '
      'once', () async {
    final h = await AlbumHarness.create();
    await h.open();
    final prompts = h.container.read(promptCommandsProvider);

    prompts.cancel(ask(h)!);
    await h.container.pump();
    expect(h.actions.calls, isEmpty);

    final question = ask(h)!;
    await h.run(
      (_) => prompts
        ..confirm(question)
        ..confirm(question),
    );
    expect(h.actions.calls, ['deleteDownloads album(4,9)']);
  });

  test('a question that is answered after the page has gone still '
      'deletes', () async {
    final h = await AlbumHarness.create();
    await h.open();
    final question = ask(h)!;
    h.leave();
    await h.container.pump();

    h.container.read(promptCommandsProvider).confirm(question);
    await turnsUntil(() => h.actions.calls.isNotEmpty, reason: 'the delete');
    expect(h.actions.calls, ['deleteDownloads album(4,9)']);
  });
}

void _destinationTests() {
  test('a long press, a right click and More open the menu of that row or of '
      'the album where it was pressed', () async {
    final h = await AlbumHarness.create();
    await h.open();
    Rect at(double top) => Rect.fromLTWH(8, top, 300, 44);
    h.commands()
      ..longPressRow('i', at(100))
      ..rightClickRow('f', at(200))
      ..pressRowMore('g', at(300))
      ..pressRowMore('m1', at(350))
      ..pressMore(at(400));
    expect(h.destinations, [
      OpenItemMenu(LibraryItemSubject(await h.track('i')), at(100)),
      OpenItemMenu(LibraryItemSubject(await h.track('f')), at(200)),
      OpenItemMenu(LibraryItemSubject(await h.track('g')), at(300)),
      OpenItemMenu(const LibraryItemSubject(air), at(400)),
    ]);
    expect(h.actions.calls, isEmpty);
  });

  test('the artist and the settings open their pages', () async {
    final h = await AlbumHarness.create();
    await h.open();
    h.commands()
      ..pressArtist()
      ..pressSettings();
    expect(h.destinations, const [OpenArtist(ann), OpenSettings()]);
  });
}

void _selectionTests() {
  test('the tracks selected are taken in the order of the album, whatever '
      'order they were tapped in', () async {
    final h = await AlbumHarness.create();
    await h.open();
    for (final (call, press) in _onSelected) {
      h.actions.calls.clear();
      await _select(h, ['a', 'h', 'e']);
      await h.run(press);
      expect(h.actions.calls, ['$call tracks(h,e,a)']);
      await h.shows((state) => !state.isSelecting);
    }
  });

  test(
    'with nothing selected, and for Shuffle, nothing is asked for',
    () async {
      final h = await AlbumHarness.create();
      await h.open();
      h.commands().pressSelect();
      for (final (_, press) in _onSelected) {
        press(h.commands());
      }
      h.commands()
        ..tapRow('g')
        ..pressShuffle();
      await h.run(_pressPlay);
      expect(h.actions.calls, ['play tracks(g)']);
    },
  );

  test('a tap selects and a second one unselects, also a track that cannot '
      'play now', () async {
    final h = await AlbumHarness.create(offline: true);
    await h.open();
    await _select(h, ['f', 'g']);
    h.commands().tapRow('g');
    final state = await h.shows((state) => !state.row('g').isSelected);
    expect(state.selected, ['f']);
    expect(state.isSelecting, isTrue);
    expect(h.actions.calls, isEmpty);
  });
}

void _selectModeEndTests() {
  test('select pressed again ends the mode, and the next one starts with '
      'nothing selected', () async {
    final h = await AlbumHarness.create();
    await h.open();
    await _select(h, ['a', 'h']);
    h.commands().pressSelect();
    final ended = await h.shows((state) => !state.isSelecting);
    expect(ended.selected, isEmpty);

    h.commands().pressSelect();
    final again = await h.shows((state) => state.isSelecting);
    expect(again.selected, isEmpty);
  });

  test('select mode stays as it is after a refused and after a failed action, '
      'and is over after an accepted one', () async {
    final h = await AlbumHarness.create();
    await h.open();
    await _select(h, ['a', 'h', 'e']);
    for (final outcome in const [
      RejectedEmpty(),
      RejectedUnplayableOffline(),
      Failed('no sound'),
    ]) {
      h.actions.scopeOutcome = outcome;
      await h.run(_pressPlayNext);
      expect(h.state().isSelecting, isTrue, reason: '$outcome');
      expect(h.state().selected, ['h', 'e', 'a'], reason: '$outcome');
    }

    h.actions.scopeOutcome = const Accepted(1);
    await h.run(_pressPlayNext);
    final over = await h.shows((state) => !state.isSelecting);
    expect(over.selected, isEmpty);
    expect(h.actions.calls, [
      for (var i = 0; i < 4; i++) 'playNext tracks(h,e,a)',
    ]);
  });
}

void _selectedTrackTests() {
  test(
    'a selected track that leaves the album is out of the selection, also '
    'when it comes back, and one whose title changes stays in it',
    withoutShortWaits(() async {
      final h = await AlbumHarness.create();
      await h.open();
      await _select(h, ['a', 'h', 'e']);

      await h.retitle('h', 'Night Drive');
      final renamed = await h.shows(
        (state) => state.row('h').title == 'Night Drive',
      );
      expect(renamed.selected, ['h', 'e', 'a']);

      await h.moveTo(moth, 'e');
      final left = await h.shows((state) => state.rowOrNull('e') == null);
      expect(left.selected, ['h', 'a']);
      expect(left.isSelecting, isTrue);

      await h.moveTo(air, 'e');
      final back = await h.shows((state) => state.rowOrNull('e') != null);
      expect(back.selected, ['h', 'a']);
      await h.run(_pressPlay);
      expect(h.actions.calls, ['play tracks(h,a)']);
    }),
  );
}

/// An album of 600 tracks, 'long-599' first, of which the page has read the
/// first 550, down to 'long-50', with the rows [ticked] selected.
Future<AlbumHarness> _longAlbum({required List<String> ticked}) async {
  final h = await AlbumHarness.create();
  await h.seedLongAlbum(tracks: 600);
  await h.open(long);
  for (var read = 100; read <= 550; read += 50) {
    h.commands(long).loadMore();
    await h.shows((state) => state.rows.length == read, album: long);
  }
  h.commands(long).pressSelect();
  ticked.forEach(h.commands(long).tapRow);
  await h.shows((state) => state.selected.length == ticked.length, album: long);
  return h;
}

/// A sync that puts the track [uuid], not read yet, first in the album, so that
/// the last row read is out of what the page has read.
Future<void> _syncToFront(AlbumHarness h, String uuid) async {
  await h.renumber(uuid, 0);
  await h.shows((state) => state.rows.first.id == uuid, album: long);
}

void _longAlbumSelectionTests() {
  test(
    'in an album of 600 tracks the ticks hold after a sync that changes one of '
    'them, also on a row that this pushes out of what is read',
    withoutShortWaits(() async {
      final h = await _longAlbum(ticked: ['long-50', 'long-599']);
      await _syncToFront(h, 'long-7');
      expect(h.state(long).rowOrNull('long-50'), isNull);

      await h.run(_pressPlayNext, album: long);
      expect(h.actions.calls, ['playNext tracks(long-599,long-50)']);
    }),
  );

  test(
    'a tick on a row that is not read any more is there once it is read again, '
    'also after a failed read',
    withoutShortWaits(() async {
      final h = await _longAlbum(ticked: ['long-50']);
      await _syncToFront(h, 'long-7');

      h.reads.areTracksFailing = true;
      h.commands(long).loadMore();
      await h.shows((state) => state.moreStatus is ErrorStatus, album: long);
      h.reads.areTracksFailing = false;
      h.commands(long).retry();
      final read = await h.shows(
        (state) => state.rows.length == 600,
        album: long,
      );
      expect(read.selected, ['long-50']);
    }),
  );

  test(
    'a selected track that leaves the album while its row is not read is '
    'neither played nor selected when it comes back',
    withoutShortWaits(() async {
      final h = await _longAlbum(ticked: ['long-50', 'long-51']);
      await _syncToFront(h, 'long-7');
      await _syncToFront(h, 'long-8');
      await h.moveTo(air, 'long-51');
      h.actions.scopeOutcome = const RejectedEmpty();
      await h.run(_pressPlay, album: long);
      expect(h.actions.calls, ['play tracks(long-50)']);

      h.commands(long).loadMore();
      final read = await h.shows(
        (state) => state.rows.length == 599,
        album: long,
      );
      expect(read.selected, ['long-50']);
      await h.moveTo(long, 'long-51');
      final back = await h.shows(
        (state) => state.rowOrNull('long-51') != null,
        album: long,
      );
      expect(back.selected, ['long-50']);
    }),
  );
}
