import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/navigation.dart';
import 'package:riverpod/riverpod.dart';

import '../../helpers/album_destination.dart';

const _start = ShellTab.home;
const _queue = ShellTab.queue;

void main() {
  _moveTests();
}

void _moveTests() {
  test('the pages of a tab move on top of those of another, each with its '
      'place, and none of them comes to the front by it', () {
    final container = ProviderContainer.test();
    NavigationState state() => container.read(navigationProvider);
    OpenPage pageAt(int place, Destination page) =>
        OpenPage(_start, place, page);
    final [own, lower, upper] = [9, 5, 2].map(albumDestination).toList();
    final commands = container.read(navigationCommandsProvider)
      ..open(own)
      ..setScrollOffset(pageAt(0, own), 90)
      ..setRootScrollOffset(_start, 60)
      ..open(lower, tab: _queue)
      ..setScrollOffset(OpenPage(_queue, 0, lower), 50, listValue: 'title')
      ..open(upper)
      ..setScrollOffset(OpenPage(_queue, 1, upper), 20, listValue: 'year')
      ..setRootScrollOffset(_queue, 10)
      ..selectTab(_start)
      ..selectTab(_queue);
    expect(state().frontCountOf(upper), 1);
    expect(state().frontCountOf(own), 1);

    commands.movePages(from: _queue, to: _start);

    expect(state().tab, _start);
    expect(state().stackOf(_queue), isEmpty);
    expect(state().pages, [own, lower, upper]);
    final places = [
      for (final page in state().openPagesOf(_start))
        (state().offsetOf(page), state().listValueOf(page)),
    ];
    expect(places, [(90, null), (50, 'title'), (20, 'year')]);
    expect(state().rootOffsetOf(_start), 60);
    expect(state().rootOffsetOf(_queue), 10);
    expect(
      [own, lower, upper].map(state().frontCountOf),
      [1, 0, 1],
      reason: 'they were in front before',
    );

    commands.open(lower, tab: _queue);
    final again = OpenPage(_queue, 0, lower);
    expect((state().offsetOf(again), state().listValueOf(again)), (0, null));
  });
}
