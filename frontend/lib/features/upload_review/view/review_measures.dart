/// Where the parts of a compact review stand.
abstract final class ReviewCompactMeasures {
  /// The margin of the form, and the one left of the switch.
  static const formMargin = 14.0;

  /// The margin of the facts at the end, and the one right of the switch.
  static const textMargin = 18.0;
  static const panelMargin = 10.0;
  static const buttonMargin = 16.0;
  static const belowImport = 12.0;
  static const importGap = 4.0;

  /// How far the form is raised into the empty room below the lines under the
  /// title.
  static const raised = 4.0;

  /// The picture, from the left and the top of the form.
  static const picture = 84.0;
  static const pictureLeft = 8.0;
  static const pictureTop = 28.0;
}

/// Where the parts of a wide review stand, from the left of the page.
enum ReviewWideMeasures {
  roomy(
    picture: 150,
    pictureLeft: 60,
    formLeft: 280,
    formWidth: 380,
    columnLeft: 740,
    right: 64,
    importGap: 16,
  ),

  /// For a page beside the docked queue, and one in a narrower window.
  narrow(
    picture: 116,
    pictureLeft: 52,
    formLeft: 188,
    formWidth: 252,
    columnLeft: 460,
    right: 32,
    importGap: 12,
  );

  const ReviewWideMeasures({
    required this.picture,
    required this.pictureLeft,
    required this.formLeft,
    required this.formWidth,
    required this.columnLeft,
    required this.right,
    required this.importGap,
  });

  /// Those for a page [width] pixels wide.
  factory ReviewWideMeasures.of(double width) => width >= 1180 ? roomy : narrow;

  final double picture;
  final double pictureLeft;
  final double formLeft;
  final double formWidth;

  /// Where the column with the switch and the duplicates begins.
  final double columnLeft;

  /// The margin at the right end of the page.
  final double right;

  /// Between the two buttons that import.
  final double importGap;

  /// The margin left of the buttons below the form.
  static const buttonsLeft = 48.0;

  /// The room above the row of the form.
  static const aboveRow = 25.0;

  /// The height of the row of the form, where nothing is higher.
  static const rowHeight = 432.0;

  /// How far the picture is below the top of its row.
  static const pictureTop = 20.0;

  /// The least height of the switch with its note, with the room below it.
  static const switchHeight = 100.0;

  /// Below the row of the form, above the buttons.
  static const aboveButtons = 24.0;

  static const buttonHeight = 48.0;
  static const previous = 140.0;
  static const next = 120.0;
  static const moveGap = 12.0;
  static const skip = 220.0;
  static const confirm = 240.0;
}
