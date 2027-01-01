import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/scenarios/fakes/sample_library.dart';

import '../../../../helpers/typed_parts.dart';
import '../../../../scenarios/scenario_harness.dart';
import '../../../app/features/example/example.dart';
import '../../../app/features/example/example_viewmodel.dart';
import '../../../app/scenarios/features/example_scenarios.dart';

void main() {
  testWidgets('the example scenario runs from an album that could not be read '
      'to one of the sample library', (tester) async {
    final shots = await shotsOfRun(
      tester,
      'example_retry',
      () => (
        spoken: spokenLabels(tester).join('\n'),
        offersRetry: find.byKey(ExamplePage.retryKey).evaluate().isNotEmpty,
      ),
      scenarios: exampleScenarios(),
    );

    expect(shots.first.spoken, contains(exampleLoadFailedMessage));
    expect(shots.first.offersRetry, isTrue);
    expect(shots.last.spoken, isNot(contains(exampleLoadFailedMessage)));
    expect(shots.last.offersRetry, isFalse);
    expect(
      sampleLibrary.albums.where(
        (album) =>
            shots.last.spoken.contains(album.name!) &&
            shots.last.spoken.contains(album.artist!),
      ),
      hasLength(1),
    );
  });
}
