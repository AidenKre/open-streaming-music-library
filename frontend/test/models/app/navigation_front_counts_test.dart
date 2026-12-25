import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/navigation.dart';
import 'package:riverpod/riverpod.dart';

import '../../helpers/album_destination.dart';
import '../../helpers/close_top_page.dart';

late ProviderContainer _container;
late NavigationCommands _commands;

NavigationState _state() => _container.read(navigationProvider);

/// The counts that are not 0, of the albums 1 to 3 by their id and of the
/// roots by their tab.
Map<Object, int> _counts() => {
  for (var id = 1; id <= 3; id++)
    if (_state().frontCountOf(albumDestination(id)) case final count
        when count != 0)
      id: count,
  for (final tab in ShellTab.values)
    if (_state().rootFrontCountOf(tab) case final count when count != 0)
      tab: count,
};

void _riseTests() {
  test('a close counts for the page it shows, or for the root', () {
    _commands
      ..open(albumDestination(1))
      ..open(albumDestination(2));
    expect(_counts(), isEmpty);

    closeTopPage(_container);
    expect(_counts(), {1: 1});

    closeTopPage(_container);
    expect(_counts(), {ShellTab.home: 1});
  });

  test('another tab counts for its top page, or for its root', () {
    _commands
      ..open(albumDestination(1), tab: ShellTab.library)
      ..open(albumDestination(2))
      ..selectTab(ShellTab.search);
    expect(_counts(), {ShellTab.search: 1});

    _commands.selectTab(ShellTab.library);
    expect(_counts(), {ShellTab.search: 1, 2: 1});

    _commands
      ..selectTab(ShellTab.search)
      ..selectTab(ShellTab.library);
    expect(_counts(), {ShellTab.search: 2, 2: 2});
  });

  test('the shown tab sent to its root counts once, however many pages '
      'go', () {
    _commands
      ..open(albumDestination(1))
      ..open(albumDestination(2))
      ..popToRoot(ShellTab.home);
    expect(_counts(), {ShellTab.home: 1});

    _commands.popToRoot(ShellTab.home);
    expect(_counts(), {ShellTab.home: 1}, reason: 'it was at its root');
  });
}

void _noRiseTests() {
  test('what does not bring a page to the front does not count', () {
    _commands
      ..open(albumDestination(1), tab: ShellTab.library)
      ..open(albumDestination(2), tab: ShellTab.home)
      ..open(albumDestination(3));
    closeTopPage(_container);
    expect(_counts(), {2: 1});

    for (final (what, change) in <(String, void Function())>[
      (
        'a scroll',
        () => _commands.setScrollOffset(
          OpenPage(ShellTab.home, 0, albumDestination(2)),
          120,
        ),
      ),
      (
        'a scroll of a root',
        () => _commands.setRootScrollOffset(ShellTab.home, 60),
      ),
      ('the shown tab again', () => _commands.selectTab(ShellTab.home)),
      ('a change on another tab', () => _commands.popToRoot(ShellTab.library)),
      ('a new page', () => _commands.open(albumDestination(3))),
      (
        'a new page on another tab',
        () => _commands.open(albumDestination(1), tab: ShellTab.search),
      ),
    ]) {
      change();
      expect(_counts(), {2: 1}, reason: what);
    }
  });
}

void _closeTests() {
  test('closing the top page of a hidden tab counts for nothing and leaves '
      'the shown tab', () {
    final hidden = OpenPage(ShellTab.library, 1, albumDestination(2));
    _commands
      ..open(albumDestination(1), tab: ShellTab.library)
      ..open(albumDestination(2))
      ..setScrollOffset(hidden, 120)
      ..open(albumDestination(3), tab: ShellTab.home)
      ..close(hidden);
    expect(_counts(), isEmpty);
    expect(_state().tab, ShellTab.home);
    expect(_state().pages, [albumDestination(3)]);
    expect(_state().stackOf(ShellTab.library), [albumDestination(1)]);
    expect(_state().offsetOf(hidden), 0);

    _commands.close(OpenPage(ShellTab.library, 0, albumDestination(1)));
    expect(_counts(), isEmpty);
    expect(_state().stackOf(ShellTab.library), isEmpty);
  });

  test('closing the top page of the shown tab counts for the page below; '
      'closing one that is not on top does nothing', () {
    final lower = OpenPage(ShellTab.home, 0, albumDestination(1));
    final upper = OpenPage(ShellTab.home, 1, albumDestination(2));
    _commands
      ..open(albumDestination(1))
      ..open(albumDestination(2))
      ..close(lower);
    expect(_state().pages, [albumDestination(1), albumDestination(2)]);
    expect(_counts(), isEmpty);

    _commands
      ..close(upper)
      ..close(upper);
    expect(_state().pages, [albumDestination(1)]);
    expect(_counts(), {1: 1});
  });
}

void _closeAboveTests() {
  test('closing all above a page of the shown tab counts for it once, and not '
      'when it is on top already', () {
    final lowest = OpenPage(ShellTab.home, 0, albumDestination(1));
    _commands
      ..open(albumDestination(1))
      ..open(albumDestination(2))
      ..open(albumDestination(3))
      ..closeAbove(lowest);
    expect(_state().pages, [albumDestination(1)]);
    expect(_counts(), {1: 1});

    _commands.closeAbove(lowest);
    expect(_state().pages, [albumDestination(1)]);
    expect(_counts(), {1: 1});
  });
}

void _sameDestinationTests() {
  test('a destination has one count over all its places and tabs, until the '
      'last of them closes', () {
    _commands
      ..open(albumDestination(1))
      ..open(albumDestination(1));
    closeTopPage(_container);
    expect(_counts(), {1: 1});

    _commands
      ..open(albumDestination(1), tab: ShellTab.library)
      ..open(albumDestination(2));
    closeTopPage(_container);
    expect(_counts(), {1: 2});

    _commands.popToRoot(ShellTab.library);
    expect(_counts(), {1: 2, ShellTab.library: 1}, reason: 'open on Home');

    _commands.selectTab(ShellTab.home);
    closeTopPage(_container);
    expect(_counts(), {ShellTab.library: 1, ShellTab.home: 1});

    _commands.open(albumDestination(1));
    expect(
      _state().frontCountOf(albumDestination(1)),
      0,
      reason: 'opened anew',
    );
  });
}

/// One random command, and whether it brings something to the front.
bool _step(Random random) {
  final before = _state();
  final tab = ShellTab.values[random.nextInt(ShellTab.values.length)];
  final album = albumDestination(1 + random.nextInt(3));
  switch (random.nextInt(7)) {
    case 0 || 1:
      _commands.open(album);
      return false;
    case 2:
      _commands.open(album, tab: tab);
      return false;
    case 3:
      if (before.pages.isEmpty) return false;
      closeTopPage(_container);
      return true;
    case 4:
      _commands.selectTab(tab);
      return tab != before.tab;
    case 5:
      _commands.popToRoot(tab);
      return tab == before.tab && before.pages.isNotEmpty;
    default:
      final place = random.nextInt(3);
      _commands.setScrollOffset(OpenPage(tab, place, album), 10.0 + place);
      return false;
  }
}

void _manyStepsTests() {
  test('over many steps only what comes to the front rises, by one, and '
      'nothing is kept for a page that is closed', () {
    final random = Random(20);
    for (var step = 0; step < 500; step++) {
      final before = _state();
      final reveals = _step(random);
      final after = _state();

      for (var id = 1; id <= 3; id++) {
        final isInFront = after.pages.lastOrNull == albumDestination(id);
        expect(
          after.frontCountOf(albumDestination(id)),
          after.isOpen(albumDestination(id))
              ? before.frontCountOf(albumDestination(id)) +
                    (reveals && isInFront ? 1 : 0)
              : 0,
          reason: 'album $id at step $step',
        );
      }
      for (final tab in ShellTab.values) {
        final isInFront = after.tab == tab && after.pages.isEmpty;
        expect(
          after.rootFrontCountOf(tab),
          before.rootFrontCountOf(tab) + (reveals && isInFront ? 1 : 0),
          reason: '$tab at step $step',
        );
      }
      expect(
        [
          for (final page in after.offsets.keys)
            if (!after.openPagesOf(page.tab).contains(page)) page,
        ],
        isEmpty,
        reason: 'offsets at step $step',
      );
      expect(after.frontCounts.keys.where((d) => !after.isOpen(d)), isEmpty);
    }
  });
}

void main() {
  setUp(() {
    _container = ProviderContainer.test();
    _commands = _container.read(navigationCommandsProvider);
  });

  _riseTests();
  _noRiseTests();
  _closeTests();
  _closeAboveTests();
  _sameDestinationTests();
  _manyStepsTests();
}
