import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/destination_payloads.dart';
import 'package:frontend/models/app/navigation.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:riverpod/riverpod.dart';

import '../../helpers/album_destination.dart';
import '../../helpers/close_top_page.dart';

// Nothing below is const: a canonical instance would equal itself by identity.

late ProviderContainer _container;
late NavigationCommands _commands;

NavigationState _state() => _container.read(navigationProvider);

OpenArtist _artist(int id) => OpenArtist(ArtistScope(artistId: id));

OpenPage _onHome(int place, Destination destination) =>
    OpenPage(ShellTab.home, place, destination);

OpenPage _onLibrary(int place, Destination destination) =>
    OpenPage(ShellTab.library, place, destination);

void _tabTests() {
  test('starts on Home with every tab at its root', () {
    expect(ShellTab.values.map((tab) => tab.name), [
      'home',
      'library',
      'search',
      'queue',
    ]);
    expect(_state().tab, ShellTab.home);
    expect(_state().pages, isEmpty);
    for (final tab in ShellTab.values) {
      expect(_state().stackOf(tab), isEmpty);
      expect(_state().rootOffsetOf(tab), 0);
    }
  });

  test('a destination opens on the current tab, on top', () {
    _commands.selectTab(ShellTab.library);
    _commands.open(_artist(4));
    _commands.open(albumDestination(2));

    expect(_state().tab, ShellTab.library);
    expect(_state().pages, [_artist(4), albumDestination(2)]);
    expect(_state().stackOf(ShellTab.library), [
      _artist(4),
      albumDestination(2),
    ]);
    expect(_state().stackOf(ShellTab.home), isEmpty);
  });

  test('a destination that names a tab opens there and shows it', () {
    _commands.open(_artist(4), tab: ShellTab.search);

    expect(_state().tab, ShellTab.search);
    expect(_state().pages, [_artist(4)]);
    expect(_state().stackOf(ShellTab.home), isEmpty);
  });

  test('every tab keeps its pages across tab switches', () {
    _commands.open(albumDestination(1));
    _commands.selectTab(ShellTab.library);
    _commands.open(_artist(4));
    _commands.open(albumDestination(2));
    _commands.selectTab(ShellTab.queue);
    _commands.selectTab(ShellTab.home);

    expect(_state().pages, [albumDestination(1)]);
    expect(_state().stackOf(ShellTab.library), [
      _artist(4),
      albumDestination(2),
    ]);
    _commands.selectTab(ShellTab.library);
    expect(_state().pages, [_artist(4), albumDestination(2)]);
  });

  test('only the current tab has pages to build', () {
    _commands.open(albumDestination(1));
    _commands.selectTab(ShellTab.search);

    expect(_state().pages, isEmpty);
    expect(_state().stackOf(ShellTab.home), [albumDestination(1)]);
  });
}

void _closeTests() {
  test('closing the top page of the shown tab removes that page only', () {
    _commands.open(albumDestination(1));
    _commands.open(_artist(4), tab: ShellTab.library);
    _commands.open(albumDestination(2));

    closeTopPage(_container);
    expect(_state().pages, [_artist(4)]);
    expect(_state().tab, ShellTab.library);
    expect(_state().stackOf(ShellTab.home), [albumDestination(1)]);
  });

  test('closing a page that is open on another tab only does nothing', () {
    _commands.open(albumDestination(1), tab: ShellTab.library);
    _commands.selectTab(ShellTab.home);

    _commands.close(_onHome(0, albumDestination(1)));
    expect(_state().tab, ShellTab.home);
    expect(_state().stackOf(ShellTab.library), [albumDestination(1)]);
  });

  test('a state already read does not change under the reader', () {
    _commands.open(albumDestination(1));
    _commands.setScrollOffset(_onHome(0, albumDestination(1)), 120);
    final before = _state();

    _commands.setScrollOffset(_onHome(0, albumDestination(1)), 480);
    _commands.open(albumDestination(2));
    _commands.setRootScrollOffset(ShellTab.home, 60);

    expect(before.pages, [albumDestination(1)]);
    expect(before.offsetOf(_onHome(0, albumDestination(1))), 120);
    expect(before.rootOffsetOf(ShellTab.home), 0);
    expect(before.pages.clear, throwsUnsupportedError);
    expect(_state().pages.clear, throwsUnsupportedError);
  });

  test('a listener is told about a change', () async {
    final seen = <List<Destination>>[];
    _container.listen(navigationProvider, (_, next) => seen.add(next.pages));

    _commands.open(albumDestination(1));
    await _container.pump();
    closeTopPage(_container);
    await _container.pump();

    expect(seen, [
      [albumDestination(1)],
      <Destination>[],
    ]);
  });
}

void _offsetTests() {
  test('a scroll offset is read back by an equal destination', () {
    final samples = <(Destination Function(), Destination)>[
      (() => albumDestination(2), albumDestination(3)),
      (() => _artist(4), _artist(5)),
      (
        () => OpenSeeAll(SearchSeeAll(MediaKind.albums, query: 'q')),
        OpenSeeAll(SearchSeeAll(MediaKind.albums, query: 'r')),
      ),
      (
        () => OpenUploadChildren(batchUuid: 'b', itemUuid: 'i'),
        OpenUploadChildren(batchUuid: 'b', itemUuid: 'j'),
      ),
    ];
    for (final (index, (make, other)) in samples.indexed) {
      OpenPage page() => _onHome(2 * index, make());
      _commands.open(make());
      _commands.open(other);
      expect(_state().offsetOf(page()), 0);

      _commands.setScrollOffset(page(), 100.0 + index);

      expect(_state().offsetOf(page()), 100.0 + index);
      expect(_state().offsetOf(_onHome(2 * index + 1, other)), 0);
    }
  });

  test('each tab root has its own scroll offset', () {
    _commands.setRootScrollOffset(ShellTab.home, 240);
    _commands.setRootScrollOffset(ShellTab.library, 96);
    _commands.selectTab(ShellTab.queue);

    expect(_state().rootOffsetOf(ShellTab.home), 240);
    expect(_state().rootOffsetOf(ShellTab.library), 96);
    expect(_state().rootOffsetOf(ShellTab.search), 0);
    expect(_state().rootOffsetOf(ShellTab.queue), 0);
  });

  test('a closed page opens at the top again', () {
    _commands.open(albumDestination(1));
    _commands.setScrollOffset(_onHome(0, albumDestination(1)), 320);
    closeTopPage(_container);
    _commands.open(albumDestination(1));

    expect(_state().offsetOf(_onHome(0, albumDestination(1))), 0);
  });

  test('closing a page keeps the offset of its equal on another tab', () {
    _commands.open(albumDestination(1));
    _commands.setScrollOffset(_onHome(0, albumDestination(1)), 320);
    _commands.open(albumDestination(1), tab: ShellTab.library);
    _commands.setScrollOffset(_onLibrary(0, albumDestination(1)), 96);
    closeTopPage(_container);

    expect(_state().offsetOf(_onHome(0, albumDestination(1))), 320);
    expect(_state().offsetOf(_onLibrary(0, albumDestination(1))), 0);
  });

  test('the same page twice in a tab has two offsets, and closing the '
      'upper one drops its own', () {
    _commands
      ..open(albumDestination(1))
      ..open(albumDestination(2))
      ..open(albumDestination(1))
      ..setScrollOffset(_onHome(0, albumDestination(1)), 120)
      ..setScrollOffset(_onHome(2, albumDestination(1)), 480);
    expect(_state().openPagesOf(ShellTab.home), [
      _onHome(0, albumDestination(1)),
      _onHome(1, albumDestination(2)),
      _onHome(2, albumDestination(1)),
    ]);
    expect(_state().offsetOf(_onHome(0, albumDestination(1))), 120);
    expect(_state().offsetOf(_onHome(2, albumDestination(1))), 480);

    closeTopPage(_container);

    expect(_state().offsetOf(_onHome(0, albumDestination(1))), 120);
    expect(_state().offsetOf(_onHome(2, albumDestination(1))), 0);
  });

  test('an offset reported for a closed page is not kept', () {
    _commands.open(albumDestination(1));
    closeTopPage(_container);
    _commands.setScrollOffset(_onHome(0, albumDestination(1)), 320);
    _commands.open(albumDestination(1));

    expect(_state().offsetOf(_onHome(0, albumDestination(1))), 0);
  });

  test('an offset is kept only for the tab, the place and the destination '
      'that are open together, shown or not', () {
    _commands
      ..open(albumDestination(1), tab: ShellTab.library)
      ..open(albumDestination(2))
      ..selectTab(ShellTab.home)
      ..setScrollOffset(_onHome(0, albumDestination(1)), 10)
      ..setScrollOffset(_onLibrary(1, albumDestination(1)), 20)
      ..setScrollOffset(_onLibrary(2, albumDestination(2)), 30)
      ..setScrollOffset(_onLibrary(1, albumDestination(2)), 40);

    expect(_state().places, {
      _onLibrary(1, albumDestination(2)): (offset: 40.0, listValue: null),
    });
  });
}

void _popToRootTests() {
  test('it empties one tab with its offsets, and leaves its root offset, the '
      'other tabs and the shown tab', () {
    _commands
      ..open(albumDestination(1))
      ..setScrollOffset(_onHome(0, albumDestination(1)), 120)
      ..setRootScrollOffset(ShellTab.library, 60)
      ..open(albumDestination(1), tab: ShellTab.library)
      ..open(_artist(4))
      ..setScrollOffset(_onLibrary(0, albumDestination(1)), 240)
      ..setScrollOffset(_onLibrary(1, _artist(4)), 360)
      ..selectTab(ShellTab.search)
      ..popToRoot(ShellTab.library);

    expect(_state().tab, ShellTab.search);
    expect(_state().stackOf(ShellTab.library), isEmpty);
    expect(_state().stackOf(ShellTab.home), [albumDestination(1)]);
    expect(_state().places, {
      _onHome(0, albumDestination(1)): (offset: 120.0, listValue: null),
    });
    expect(_state().rootOffsetOf(ShellTab.library), 60);
  });

  test('a page opened again after it starts at its top', () {
    _commands
      ..open(albumDestination(1))
      ..setScrollOffset(_onHome(0, albumDestination(1)), 120)
      ..popToRoot(ShellTab.home)
      ..popToRoot(ShellTab.home)
      ..open(albumDestination(1));

    expect(_state().pages, [albumDestination(1)]);
    expect(_state().offsetOf(_onHome(0, albumDestination(1))), 0);
  });
}

void _closeAboveTests() {
  test('it closes all that lies above one page of a hidden tab, with the '
      'offsets, and keeps the rest', () {
    final kept = _onLibrary(1, _artist(4));
    _commands
      ..open(albumDestination(1), tab: ShellTab.library)
      ..open(_artist(4))
      ..open(albumDestination(2))
      ..open(_artist(4))
      ..setScrollOffset(kept, 240)
      ..setScrollOffset(_onLibrary(3, _artist(4)), 360)
      ..open(albumDestination(3), tab: ShellTab.home)
      ..closeAbove(kept);

    expect(_state().tab, ShellTab.home);
    expect(_state().pages, [albumDestination(3)]);
    expect(_state().stackOf(ShellTab.library), [
      albumDestination(1),
      _artist(4),
    ]);
    expect(_state().places, {kept: (offset: 240.0, listValue: null)});
  });

  test('a page that is not open closes nothing', () {
    _commands
      ..open(albumDestination(1))
      ..open(albumDestination(2))
      ..closeAbove(_onHome(0, albumDestination(2)))
      ..closeAbove(_onLibrary(0, albumDestination(1)));

    expect(_state().pages, [albumDestination(1), albumDestination(2)]);
  });
}

void main() {
  setUp(() {
    _container = ProviderContainer.test();
    _commands = _container.read(navigationCommandsProvider);
  });

  group('tabs', _tabTests);
  group('close', _closeTests);
  group('scroll offsets', _offsetTests);
  group('pop to the root', _popToRootTests);
  group('close above a page', _closeAboveTests);
}
