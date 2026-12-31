import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/destination.dart';

import '../../helpers/short_timers.dart';
import 'home_harness.dart';

void main() {
  _destinationTests();
}

void _destinationTests() {
  group('destinations', () {
    test(
      'search, settings and each shortcut open their page',
      withoutShortWaits(() async {
        final h = await HomeHarness.create();
        expect(h.state.shortcuts, shortcuts);
        h.commands
          ..pressSearch()
          ..pressSettings();
        h.state.shortcuts.forEach(h.commands.pressShortcut);
        expect(h.destinations, const [
          OpenSearch(),
          OpenSettings(),
          OpenStats(),
          OpenLibrary(downloadedOnly: true),
          OpenUploads(),
        ]);
      }),
    );
  });
}
