// What the rows of the suggestion rails start and open.
import 'dart:async';
import 'dart:ui' show Rect;

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/item_menu/item_menu_viewmodel.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/destination_payloads.dart';

import 'suggestions_harness.dart';

const _anchor = Rect.fromLTWH(1, 2, 3, 4);

void main() {
  _tapTests();
  _offTests();
  _menuTests();
  _filteredMenuTests();
  _rowActionTests();
}

void _tapTests() {
  test('a tap plays that one track; while it starts the rails are busy and '
      'queue nothing, another tap counts, and a failure is told', () async {
    final h = await SuggestionsHarness.opened();
    final gate = Completer<void>();
    h.actions.startGate = gate.future;
    h.commands.tapRow(rediscover, oldId(3));
    await h.shows((state) => state.isBusy);
    h.commands
      ..pressRowAction(moreFromArtists, 'm9', .playNext)
      ..tapRow(moreFromArtists, 'm9');
    expect(h.actions.calls, [
      'playFromList ${oldId(3)} @0 suggestions',
      'playFromList m9 @0 suggestions',
    ]);

    gate.completeError(StateError('no queue'));
    await h.shows((state) => !state.isBusy);
    expect(h.toasts, List.filled(2, "Couldn't start playback."));
  });

  test('a track that the rail does not show starts nothing and opens '
      'nothing', () async {
    final h = await SuggestionsHarness.opened();
    h.commands
      ..tapRow(moreFromArtists, oldId(3))
      ..tapRow(rediscover, oldId(21))
      ..pressRowAction(rediscover, 'm9', .addToQueue)
      ..pressRowMore(rediscover, 'm9', _anchor);
    expect(h.actions.calls, isEmpty);
    expect(h.destinations, isEmpty);
  });
}

void _offTests() {
  test('a row that cannot play now says why and starts nothing', () async {
    final h = await SuggestionsHarness.opened(onDevice: {oldId(2)});
    Future<List<String?>> reasons() async {
      final state = await h.shows(
        (state) => !state.of(rediscover)!.rows.first.track.canPlay,
      );
      return [
        for (final row in state.of(rediscover)!.rows.take(2)) row.playOffReason,
      ];
    }

    h.isServerBlocked = true;
    expect(await reasons(), ['Unavailable until the server answers', null]);
    h.goOffline();
    await h.shows(
      (state) =>
          state.of(rediscover)!.rows.first.playOffReason ==
          'Nothing here plays offline.',
    );
    h.commands
      ..tapRow(rediscover, oldId(1))
      ..pressRowAction(rediscover, oldId(1), .playNext);
    expect(h.actions.calls, isEmpty);
    h.commands.tapRow(rediscover, oldId(2));
    expect(h.actions.calls, ['playFromList ${oldId(2)} @0 suggestions']);
  });
}

void _menuTests() {
  test('a long press, a right click and More each open the menu of the row '
      'where it stands', () async {
    final h = await SuggestionsHarness.opened();
    final track = await h.track('m8');
    h.commands
      ..longPressRow(moreFromArtists, 'm8', _anchor)
      ..rightClickRow(moreFromArtists, 'm8', _anchor)
      ..pressRowMore(moreFromArtists, 'm8', _anchor);
    expect(
      h.destinations,
      List.filled(3, OpenItemMenu(LibraryItemSubject(track), _anchor)),
    );
  });
}

void _filteredMenuTests() {
  test('with the filter on the menu is for what is on this device', () async {
    final h = await SuggestionsHarness.opened(onDevice: {oldId(3)});
    h.commands.setDownloadedOnly(true);
    await h.shows((state) => '${state.names[rediscover]}' == '[Old 03]');
    h.commands.pressRowMore(rediscover, oldId(3), _anchor);
    final subject = LibraryItemSubject(
      await h.track(oldId(3)),
      downloadedOnly: true,
    );
    expect(h.destinations, [OpenItemMenu(subject, _anchor)]);
  });
}

void _rowActionTests() {
  test('Play next and Add to queue take the row, and no other action does '
      'anything', () async {
    final h = await SuggestionsHarness.opened();
    for (final action in ItemActionKind.values) {
      h.commands.pressRowAction(rediscover, oldId(3), action);
      await h.shows((state) => !state.isBusy);
    }
    expect(h.actions.calls, [
      'playNext track(${oldId(3)})',
      'addToQueue track(${oldId(3)})',
    ]);
  });

  test('with the filter on they take only what is on this device', () async {
    final h = await SuggestionsHarness.opened(onDevice: {oldId(3)});
    h.commands.setDownloadedOnly(true);
    await h.shows((state) => '${state.names[rediscover]}' == '[Old 03]');
    h.commands.pressRowAction(rediscover, oldId(3), .playNext);
    expect(h.actions.calls, ['playNext track(${oldId(3)}) downloaded']);
  });
}
