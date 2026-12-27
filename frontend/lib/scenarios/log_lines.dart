// The lines the runner outside this repository reads from the device log.
import 'dart:convert';

const scenarioDoneLine = 'SCENARIO_DONE';

/// `SCENARIO_SHOT {"label":...,"action":...}`, always one line.
String scenarioShotLine({required String label, required String action}) =>
    'SCENARIO_SHOT ${jsonEncode({'label': label, 'action': action})}';

/// `SCENARIO_FAILED <reason>`, always one line: line breaks in [reason]
/// become spaces.
String scenarioFailedLine(String reason) =>
    'SCENARIO_FAILED ${reason.replaceAll(RegExp(r'[\r\n]+'), ' ')}';
