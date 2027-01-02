import 'package:frontend/ui/design/layout.dart';

/// Where the parts of the page stand.
enum GetInfoMeasures {
  compact(left: 16, right: 16, factHeight: 36),
  wide(left: 48, right: 64, factHeight: 40);

  const GetInfoMeasures({
    required this.left,
    required this.right,
    required this.factHeight,
  });

  factory GetInfoMeasures.of(OsmlLayout layout) =>
      layout.responsive(compact: compact, wide: wide);

  /// The margins of the page.
  final double left;
  final double right;

  /// Of a fact whose value stands beside its label.
  final double factHeight;

  /// How far the first heading of a compact page is raised into the empty room
  /// above its letters.
  static const raisedHeading = 4.0;

  static const aboveConvert = 14.0;

  /// The room above the switch for the file on the server.
  static const aboveSwitch = 20.0;

  /// The room between the sentence of Convert and the button below it.
  static const belowSentence = 10.0;

  /// How far the sentence of Convert stands below the top of its row, so that
  /// it is on the line of the label of the button beside it.
  static const sentenceDrop = 15.0;

  /// The most that the sentence below the switch is wide, at its plain size.
  static const noteWidth = 520.0;

  /// The room after the switch.
  static const afterSwitch = 11.0;
}
