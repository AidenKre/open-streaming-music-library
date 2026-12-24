import 'package:frontend/scenarios/scenario.dart';

/// `album_row`: the page of 'Salt and Signal' of the sample library with its
/// real view model. The first shot, 'Album', is the page as it opens. For 'Row
/// menu' the menu of the track 'Soft Moon' is opened, and for 'Playing' that is
/// closed and the row of 'Salt Line' pressed, which is then the one that plays.
List<Scenario> albumScenarios() => const [
  Scenario(name: 'album_row', open: _row),
];

ScenarioScreen _row() => throw UnimplementedError();
