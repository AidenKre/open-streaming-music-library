import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/scenarios/log_lines.dart';

void main() {
  test('a shot line carries its label and action as JSON on one line', () {
    final line = scenarioShotLine(label: 'Say "hi"\nnow', action: 'tap {it}');
    expect(line, startsWith('SCENARIO_SHOT '));
    expect(line, isNot(contains('\n')));
    expect(jsonDecode(line.substring('SCENARIO_SHOT '.length)), {
      'label': 'Say "hi"\nnow',
      'action': 'tap {it}',
    });
  });

  test('the done and failed lines are one line each', () {
    expect(scenarioDoneLine, 'SCENARIO_DONE');
    final line = scenarioFailedLine('first\nsecond\r\nthird');
    expect(line, startsWith('SCENARIO_FAILED '));
    expect(line, isNot(contains('\n')));
    expect(line, isNot(contains('\r')));
    expect(line, allOf(contains('first'), contains('second')));
    expect(line, contains('third'));
  });
}
