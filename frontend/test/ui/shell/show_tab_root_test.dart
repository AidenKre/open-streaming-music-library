import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/navigation.dart';

import '../../features/get_info/fake_get_info_commands.dart';
import '../../features/get_info/view/get_info_page_stage.dart';
import '../../helpers/album_destination.dart';
import '../../helpers/pump_app.dart';
import 'destination_switch_harness.dart';

/// What becomes of a page with unsaved changes when something in the app shows
/// the root of its tab.
void main() {
  _unsavedTests();
}

final _info = OpenGetInfo(shownTrack);

void _unsavedTests() {
  testWidgets('a tab that is asked for at its root is shown at its topmost '
      'page with unsaved changes, which asks only if it was on top', (
    tester,
  ) async {
    final commands = FakeGetInfoCommands();
    final h = await SwitchHarness.pump(
      tester,
      overrides: infoFakes(
        infoState(edit: {'title': 'Day Drive'}),
        commands: commands,
      ),
    );
    h.navigation
      ..open(albumDestination(1), tab: .search)
      ..open(_info, tab: .library)
      ..open(albumDestination(2))
      ..open(_info)
      ..open(albumDestination(3))
      ..open(albumDestination(4))
      ..open(_info, tab: .home);

    await h.open(const OpenLibrary());
    expect(h.state.tab, ShellTab.library);
    expect(h.state.pages, [_info, albumDestination(2), _info]);
    expect(commands.calls, isEmpty);

    h.navigation.selectTab(.home);
    await h.open(const OpenLibrary());
    expect(h.state.tab, ShellTab.library);
    expect(h.state.pages, [_info, albumDestination(2), _info]);
    expect(commands.calls, ['back']);

    await h.open(const OpenSearch());
    expect(h.state.tab, ShellTab.search);
    expect(h.state.pages, isEmpty, reason: 'the changes are on other tabs');
    expect(h.state.stackOf(.home), [_info]);
    expect(commands.calls, ['back']);
    await teardownTree(tester);
  });
}
