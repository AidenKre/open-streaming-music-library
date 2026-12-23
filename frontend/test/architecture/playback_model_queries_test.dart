// What the rows for playback/ in layering_rules.dart cannot say: which file of
// lib/playback/ reads the database and what for, and that the one place that
// emits a click is PlaybackRequests.submit.
import 'package:flutter_test/flutter_test.dart';

import '../helpers/lib_sources.dart';

/// Every file under lib/playback/ (generated ones too), keyed `lib/playback/...`,
/// with line comments removed so docs that name a symbol don't count.
Map<String, String> _playbackCode() => {
  for (final MapEntry(key: key, value: source) in libSources().entries)
    if (key.startsWith('playback/'))
      'lib/$key': sourceWithoutLineComments(source),
};

void main() {
  test('lib/playback is not empty', () {
    expect(_playbackCode().length, greaterThan(10));
  });

  test('the database is read in lib/playback only by the failure '
      'classifier\'s single-track check', () {
    // SourceFailureClassifier asks whether one track is still known
    // locally before calling a failure "gone". It is not a membership query.
    const allowed = 'lib/playback/source_failure_classifier.dart';
    final playback = _playbackCode();
    final readers = [
      for (final MapEntry(key: path, value: code) in playback.entries)
        if (RegExp(r'\bdatabaseProvider\b').hasMatch(code)) path,
    ];
    expect(readers, [allowed]);
    final uses = RegExp(
      r'databaseProvider\)\.(\w+)\(',
    ).allMatches(playback[allowed]!).map((m) => m.group(1)).toSet();
    expect(uses, {'getTrackByUuid'});
  });

  test('the click recorder is used only in PlaybackRequests.submit', () {
    final users = [
      for (final MapEntry(key: key, value: source) in libSources().entries)
        if (!'lib/$key'.startsWith('lib/services/history/') &&
            RegExp(
              r'\bclickRecorderProvider\b',
            ).hasMatch(sourceWithoutLineComments(source)))
          'lib/$key',
    ];
    expect(users, ['lib/playback/playback_requests.dart']);
    final source = _playbackCode()['lib/playback/playback_requests.dart']!;
    expect(
      RegExp(r'\bclickRecorderProvider\b').allMatches(source),
      hasLength(1),
    );
    final submit = source.indexOf('Future<PlaybackOutcome> submit(');
    final nextMethod = source.indexOf(
      'Future<PlaybackOutcome> _submit(',
      submit,
    );
    final use = source.indexOf('clickRecorderProvider');
    expect(submit, greaterThanOrEqualTo(0));
    expect(
      use,
      inExclusiveRange(submit, nextMethod),
      reason: 'inside submit, after the outcome is known',
    );
  });
}
