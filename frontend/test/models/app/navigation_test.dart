import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/destination_payloads.dart';
import 'package:frontend/models/app/navigation.dart';
import 'package:frontend/models/app/shell_tab.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:riverpod/riverpod.dart';

// Nothing below is const: a canonical instance would equal itself by identity.

late ProviderContainer _container;
late NavigationCommands _commands;

NavigationState _state() => _container.read(navigationProvider);

OpenAlbum _album(int id) => OpenAlbum(AlbumScope(artistId: 1, albumId: id));

OpenArtist _artist(int id) => OpenArtist(ArtistScope(artistId: id));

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
    _commands.open(_album(2));

    expect(_state().tab, ShellTab.library);
    expect(_state().pages, [_artist(4), _album(2)]);
    expect(_state().stackOf(ShellTab.library), [_artist(4), _album(2)]);
    expect(_state().stackOf(ShellTab.home), isEmpty);
  });

  test('a destination that names a tab opens there and shows it', () {
    _commands.open(_artist(4), tab: ShellTab.search);

    expect(_state().tab, ShellTab.search);
    expect(_state().pages, [_artist(4)]);
    expect(_state().stackOf(ShellTab.home), isEmpty);
  });

  test('every tab keeps its pages across tab switches', () {
    _commands.open(_album(1));
    _commands.selectTab(ShellTab.library);
    _commands.open(_artist(4));
    _commands.open(_album(2));
    _commands.selectTab(ShellTab.queue);
    _commands.selectTab(ShellTab.home);

    expect(_state().pages, [_album(1)]);
    expect(_state().stackOf(ShellTab.library), [_artist(4), _album(2)]);
    _commands.selectTab(ShellTab.library);
    expect(_state().pages, [_artist(4), _album(2)]);
  });

  test('only the current tab has pages to build', () {
    _commands.open(_album(1));
    _commands.selectTab(ShellTab.search);

    expect(_state().pages, isEmpty);
    expect(_state().stackOf(ShellTab.home), [_album(1)]);
  });
}

void _popTests() {
  test('pop removes the current tab\'s top page only', () {
    _commands.open(_album(1));
    _commands.open(_artist(4), tab: ShellTab.library);
    _commands.open(_album(2));

    expect(_commands.pop(), isTrue);
    expect(_state().pages, [_artist(4)]);
    expect(_state().tab, ShellTab.library);
    expect(_state().stackOf(ShellTab.home), [_album(1)]);
  });

  test('pop at a root does nothing', () {
    _commands.open(_album(1), tab: ShellTab.library);
    _commands.selectTab(ShellTab.home);

    expect(_commands.pop(), isFalse);
    expect(_state().tab, ShellTab.home);
    expect(_state().stackOf(ShellTab.library), [_album(1)]);
  });

  test('a state already read does not change under the reader', () {
    _commands.open(_album(1));
    _commands.setScrollOffset(_album(1), 120);
    final before = _state();

    _commands.setScrollOffset(_album(1), 480);
    _commands.open(_album(2));
    _commands.setRootScrollOffset(ShellTab.home, 60);

    expect(before.pages, [_album(1)]);
    expect(before.offsetOf(_album(1)), 120);
    expect(before.rootOffsetOf(ShellTab.home), 0);
    expect(before.pages.clear, throwsUnsupportedError);
    expect(_state().pages.clear, throwsUnsupportedError);
  });

  test('a listener is told about a change', () async {
    final seen = <List<Destination>>[];
    _container.listen(navigationProvider, (_, next) => seen.add(next.pages));

    _commands.open(_album(1));
    await _container.pump();
    _commands.pop();
    await _container.pump();

    expect(seen, [
      [_album(1)],
      <Destination>[],
    ]);
  });
}

void _offsetTests() {
  test('a scroll offset is read back by an equal destination', () {
    final samples = <(Destination Function(), Destination)>[
      (() => _album(2), _album(3)),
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
      _commands.open(make());
      _commands.open(other);
      expect(_state().offsetOf(make()), 0);

      _commands.setScrollOffset(make(), 100.0 + index);

      expect(_state().offsetOf(make()), 100.0 + index);
      expect(_state().offsetOf(other), 0);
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

  test('a popped page opens at the top again', () {
    _commands.open(_album(1));
    _commands.setScrollOffset(_album(1), 320);
    _commands.pop();
    _commands.open(_album(1));

    expect(_state().offsetOf(_album(1)), 0);
  });

  test('a pop keeps the offset of a page another tab still has open', () {
    _commands.open(_album(1));
    _commands.open(_album(1), tab: ShellTab.library);
    _commands.setScrollOffset(_album(1), 320);
    _commands.pop();

    expect(_state().offsetOf(_album(1)), 320);
  });

  test('an offset reported for a closed page is not kept', () {
    _commands.open(_album(1));
    _commands.pop();
    _commands.setScrollOffset(_album(1), 320);
    _commands.open(_album(1));

    expect(_state().offsetOf(_album(1)), 0);
  });
}

void main() {
  setUp(() {
    _container = ProviderContainer.test();
    _commands = _container.read(navigationCommandsProvider);
  });

  group('tabs', _tabTests);
  group('pop', _popTests);
  group('scroll offsets', _offsetTests);
}
