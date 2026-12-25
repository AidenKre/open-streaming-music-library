import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/listen_for_returns.dart';
import 'package:frontend/models/app/navigation.dart';
import 'package:riverpod/riverpod.dart';

import '../../helpers/album_destination.dart';
import '../../helpers/close_top_page.dart';

void main() {
  test('a page that comes to the front again or is opened once more is told, '
      'and neither the first one nor another page', () {
    final container = ProviderContainer.test();
    var returns = 0;
    container.listen(
      Provider((ref) {
        listenForReturns(ref, albumDestination(9), () => returns++);
      }),
      (_, _) {},
    );
    int after(void Function(NavigationCommands navigation) act) {
      act(container.read(navigationCommandsProvider));
      return returns;
    }

    expect(after((n) => n.open(albumDestination(9))), 0);
    expect(after((n) => n.open(albumDestination(7))), 0);
    expect(after((_) => closeTopPage(container)), 1);
    expect(after((n) => n.selectTab(ShellTab.library)), 1);
    expect(after((n) => n.selectTab(ShellTab.home)), 2);
    expect(after((n) => n.open(albumDestination(9))), 3);
    expect(after((n) => n.open(albumDestination(9), tab: ShellTab.library)), 4);
    expect(after((n) => n.popToRoot(ShellTab.library)), 4);
  });
}
