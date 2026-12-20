// The lines the runner outside this repository reads from the device log.

const scenarioDoneLine = 'SCENARIO_DONE';

/// `SCENARIO_SHOT {"label":...,"action":...}`, always one line.
String scenarioShotLine({required String label, required String action}) =>
    throw UnimplementedError();

/// `SCENARIO_FAILED <reason>`, always one line: line breaks in [reason]
/// become spaces.
String scenarioFailedLine(String reason) => throw UnimplementedError();
