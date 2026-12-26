// What the rows for playback in layering_rules.dart cannot say: what the one
// file of playback/ that may read the database asks it, and where in
// PlaybackRequests a click is recorded.
import 'package:flutter_test/flutter_test.dart';

import 'layering_rules.dart';

void main() {
  test('the failure classifier asks the database only for a single track', () {
    final names =
        appSources.files['playback/source_failure_classifier.dart']!.names;

    expect(
      [
        for (final (index, name) in names.indexed)
          if (name == 'databaseProvider') names[index + 1],
      ],
      ['.getTrackByUuid'],
    );
  });

  test('a click is recorded in one place, inside PlaybackRequests.submit', () {
    final file = appSources.files['playback/playback_requests.dart']!;

    expect(
      file.names.where((name) => name == 'clickRecorderProvider'),
      hasLength(1),
    );
    expect(
      [
        for (final method in file.methods)
          if (method.names.contains('clickRecorderProvider'))
            '${method.type}.${method.name}',
      ],
      ['PlaybackRequests.submit'],
    );
  });
}
