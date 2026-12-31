import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/scenarios/fakes/sample_library.dart';
import 'package:frontend/scenarios/log_lines.dart';

import '../../../../helpers/typed_parts.dart';
import '../../../../scenarios/scenario_harness.dart';
import '../../../app/features/example/example.dart';
import '../../../app/features/example/example_viewmodel.dart';
import '../../../app/scenarios/features/example_scenarios.dart';

void main() {
  testWidgets('the example scenario runs from an album that could not be read '
      'to one of the sample library', (tester) async {
    final spoken = <String>[];
    final offersRetry = <bool>[];
    final probe = ScenarioProbe(tester)
      ..onLine = (_) {
        spoken.add(spokenLabels(tester).join('\n'));
        offersRetry.add(find.byKey(ExamplePage.retryKey).evaluate().isNotEmpty);
      };
    probe.run(['example_retry'], exampleScenarios());
    await probe.pumpToEnd();

    expect(probe.lines, [...probe.shots, scenarioDoneLine]);
    expect(spoken.first, contains(exampleLoadFailedMessage));
    expect(offersRetry.first, isTrue);
    expect(spoken.last, isNot(contains(exampleLoadFailedMessage)));
    expect(offersRetry.last, isFalse);
    expect(
      sampleLibrary.albums.where(
        (album) =>
            spoken.last.contains(album.name!) &&
            spoken.last.contains(album.artist!),
      ),
      hasLength(1),
    );
  });
}
