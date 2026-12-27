import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/keep_while_open.dart';
import 'package:frontend/models/app/navigation.dart';
import 'package:frontend/models/app/page_arrivals.dart';
import 'package:riverpod/riverpod.dart';

import '../../helpers/album_destination.dart';
import '../../helpers/close_top_page.dart';

/// How often the page of album 9 has arrived.
class _Arrivals extends Notifier<int> {
  @override
  int build() {
    listenForArrivals(ref, albumDestination(9), () => state++);
    return 0;
  }
}

/// The arrivals that a provider kept while its page is open has heard of.
int _keptArrivals = 0;

final _keptArrivalsProvider = Provider.autoDispose<void>((ref) {
  keepWhileOpen(ref, albumDestination(9));
  listenForArrivals(ref, albumDestination(9), () => _keptArrivals++);
});

final _arrivalsProvider = NotifierProvider<_Arrivals, int>(_Arrivals.new);

late ProviderContainer _container;
late NavigationCommands _navigation;

int _arrivals() => _container.read(_arrivalsProvider);

void main() {
  setUp(() {
    _keptArrivals = 0;
    _container = ProviderContainer.test();
    _navigation = _container.read(navigationCommandsProvider);
  });

  _openedTests();
  _frontTests();
}

void _openedTests() {
  test('the first time a page is opened does not count, and each later one '
      'does, on whatever tab', () {
    _container.listen(_arrivalsProvider, (_, _) {});
    _navigation.open(albumDestination(9));
    expect(_arrivals(), 0);

    _navigation.open(albumDestination(9), tab: ShellTab.search);
    expect(_arrivals(), 1);
    _navigation.open(albumDestination(9));
    expect(_arrivals(), 2, reason: 'twice on one tab');
  });

  test('a page that is opened again after it was closed counts', () {
    _navigation.open(albumDestination(9));
    _container.listen(_arrivalsProvider, (_, _) {});
    closeTopPage(_container);
    expect(_arrivals(), 0);
    _navigation.open(albumDestination(9));
    expect(_arrivals(), 1);
  });
}

void _frontTests() {
  test('a page that comes back counts also when its provider was invalidated '
      'while nothing listened to it', () async {
    final drawn = _container.listen(_keptArrivalsProvider, (_, _) {});
    _navigation
      ..open(albumDestination(9))
      ..open(albumDestination(8));
    drawn.close();
    _container.invalidate(_keptArrivalsProvider);
    await _container.pump();
    closeTopPage(_container);
    _container.listen(_keptArrivalsProvider, (_, _) {});
    await _container.pump();
    expect(_keptArrivals, 1);
  });

  test('a page that comes back to the front counts, and another one does '
      'not', () {
    _navigation.open(albumDestination(9));
    _container.listen(_arrivalsProvider, (_, _) {});
    _navigation.open(albumDestination(7));
    expect(_arrivals(), 0);
    closeTopPage(_container);
    expect(_arrivals(), 1);

    _navigation.selectTab(ShellTab.library);
    expect(_arrivals(), 1);
    _navigation.selectTab(ShellTab.home);
    expect(_arrivals(), 2);
  });

  test('one that came back while nobody listened counts once somebody '
      'does', () {
    _navigation.open(albumDestination(9));
    final view = _container.listen(_arrivalsProvider, (_, _) {})..pause();
    _navigation
      ..selectTab(ShellTab.library)
      ..selectTab(ShellTab.home)
      ..open(albumDestination(7));
    view.resume();
    expect(_arrivals(), 1);
  });
}
