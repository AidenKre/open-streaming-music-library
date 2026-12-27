import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/keep_while_open.dart';
import 'package:frontend/models/app/navigation.dart';
import 'package:riverpod/riverpod.dart';

import '../../helpers/activity_fakes.dart';
import '../../helpers/album_destination.dart';
import '../../helpers/close_top_page.dart';

/// What the page of album 9 watches.
final _watched = testValue(0);

/// Counts its builds.
class _Page extends Notifier<int> {
  int _builds = 0;

  @override
  int build() {
    ref.watch(_watched);
    keepWhileOpen(ref, albumDestination(9));
    return ++_builds;
  }
}

final _pageProvider = NotifierProvider.autoDispose<_Page, int>(_Page.new);

/// Kept for the session, whatever is open.
class _Section extends Notifier<int> {
  @override
  int build() {
    keepForSession(ref);
    return ref.watch(_watched);
  }
}

final _sectionProvider = NotifierProvider.autoDispose<_Section, int>(
  _Section.new,
);

late ProviderContainer _container;
late NavigationCommands _navigation;

/// Listens to the page's provider, as a view does, from its first build on.
ProviderSubscription<int> _draw() {
  final view = _container.listen(_pageProvider, (_, _) {});
  expect(view.read(), 1);
  return view;
}

/// Whether the page's provider is there once all that ends has ended.
Future<bool> _isKept() async {
  await _container.pump();
  return _container.exists(_pageProvider);
}

void main() {
  setUp(() {
    _container = ProviderContainer.test();
    _navigation = _container.read(navigationCommandsProvider);
  });

  _openTests();
  _notOpenTests();
  _buildTests();
  _sessionTests();
}

void _openTests() {
  test('it is kept while its page is open and nobody listens, and ends with '
      'the last such page', () async {
    _navigation
      ..open(albumDestination(9))
      ..open(albumDestination(7))
      ..open(albumDestination(9));
    _draw().close();
    expect(await _isKept(), isTrue);

    closeTopPage(_container);
    expect(await _isKept(), isTrue, reason: 'the first page is open');
    closeTopPage(_container);
    expect(await _isKept(), isTrue, reason: 'another page closed');
    expect(_container.read(_pageProvider), 1, reason: 'the same as before');

    closeTopPage(_container);
    expect(await _isKept(), isFalse);
  });

  test('a page open on two tabs keeps it until it is closed on both', () async {
    _navigation
      ..open(albumDestination(9))
      ..open(albumDestination(9), tab: ShellTab.library);
    _draw().close();

    closeTopPage(_container);
    expect(await _isKept(), isTrue);
    _navigation.selectTab(ShellTab.home);
    expect(await _isKept(), isTrue);

    closeTopPage(_container);
    expect(await _isKept(), isFalse);
  });
}

void _notOpenTests() {
  test(
    'while its page is open nowhere it ends with its last listener',
    () async {
      _navigation.open(albumDestination(7));
      final first = _draw();
      final second = _draw();

      first.close();
      expect(await _isKept(), isTrue);
      second.close();
      expect(await _isKept(), isFalse);
    },
  );

  test('a page that closes while it is listened to ends it with its last '
      'listener', () async {
    _navigation.open(albumDestination(9));
    final view = _draw();
    closeTopPage(_container);
    expect(await _isKept(), isTrue);

    view.close();
    expect(await _isKept(), isFalse);
  });

  test('a page that opens, also again, while it is listened to keeps it '
      'afterwards', () async {
    final view = _draw();
    _navigation.open(albumDestination(9));
    closeTopPage(_container);
    await _container.pump();
    _navigation.open(albumDestination(9));
    await _container.pump();

    view.close();
    expect(await _isKept(), isTrue);
    closeTopPage(_container);
    expect(await _isKept(), isFalse);
  });
}

void _buildTests() {
  test(
    'it is kept after it was built again, and still ends with its page',
    () async {
      _navigation.open(albumDestination(9));
      final view = _draw();
      _container.read(_watched.notifier).set(1);
      await _container.pump();
      expect(view.read(), 2);

      view.close();
      expect(await _isKept(), isTrue);
      closeTopPage(_container);
      expect(await _isKept(), isFalse);
    },
  );

  test(
    'it is kept when what it watches changes while nobody listens',
    () async {
      _navigation.open(albumDestination(9));
      _draw().close();
      expect(await _isKept(), isTrue);

      _container.read(_watched.notifier).set(1);
      expect(await _isKept(), isTrue);
      expect(_container.read(_pageProvider), 2);

      closeTopPage(_container);
      expect(await _isKept(), isFalse);
    },
  );

  test('pages that open, close and scroll do not build it again', () async {
    _navigation.open(albumDestination(9));
    final view = _draw();

    _navigation
      ..setScrollOffset(OpenPage(ShellTab.home, 0, albumDestination(9)), 120)
      ..open(albumDestination(7));
    await _container.pump();
    closeTopPage(_container);
    _navigation.selectTab(ShellTab.search);
    await _container.pump();
    _navigation.selectTab(ShellTab.home);
    closeTopPage(_container);
    await _container.pump();
    expect(view.read(), 1);
  });
}

void _sessionTests() {
  test('what is kept for the session is there without a listener, also after '
      'what it watches has changed', () async {
    _container.listen(_sectionProvider, (_, _) {}).close();
    for (final value in [1, 2]) {
      _container.read(_watched.notifier).set(value);
      await _container.pump();
      expect(_container.exists(_sectionProvider), isTrue);
    }
    expect(_container.read(_sectionProvider), 2);
  });
}
