import 'package:frontend/ui/design/layout.dart';

/// Where the parts of the page stand.
class UploadsMeasures {
  const UploadsMeasures._({
    required this.isWide,
    required this.left,
    required this.right,
    required this.listRight,
    required this.switchRight,
    required this.chipGap,
    required this.chipTrim,
    required this.listGap,
    required this.aboveFiles,
  });

  /// For a page [width] pixels wide. A wide window has a page that is narrower
  /// beside its docked queue.
  factory UploadsMeasures.of(OsmlLayout layout, {required double width}) {
    if (!layout.atLeast(.wide)) return _compact;
    return width < 1000
        ? UploadsMeasures._(
            isWide: true,
            left: 48,
            right: 64,
            listRight: width - 500,
            switchRight: width - 500,
            chipGap: 8,
            chipTrim: 16,
            listGap: 20,
            aboveFiles: 24,
          )
        : _wide;
  }

  static const _compact = UploadsMeasures._(
    isWide: false,
    left: 14,
    right: 14,
    listRight: 14,
    switchRight: 14,
    chipGap: 6,
    chipTrim: 8,
    listGap: 0,
    aboveFiles: 6,
  );

  /// The room right of the list is for what the uploads are as a whole.
  static const _wide = UploadsMeasures._(
    isWide: true,
    left: 48,
    right: 64,
    listRight: 500,
    switchRight: 560,
    chipGap: 12,
    chipTrim: 6,
    listGap: 60,
    aboveFiles: 24,
  );

  /// Where the word 'Filter' and the rule below the chips begin on a wide page.
  static const filterLeft = 42.0;
  static const ruleLeft = 40.0;

  /// The room above the word 'Filter', beside the chips and above them.
  static const aboveFilterBeside = 17.0;
  static const aboveFilter = 20.0;

  /// Left and right of the panels and cards of a compact page, between two of
  /// them, and left and right of what stands between them without a frame.
  static const panelSides = 10.0;
  static const betweenCards = 14.0;
  static const unframedSides = 4.0;

  /// The room above what stands right of the list.
  static const aboveColumn = 12.0;

  final bool isWide;

  /// The margins of the page.
  final double left;
  final double right;

  /// What the list and the line with the switch leave free at their right.
  final double listRight;
  final double switchRight;

  /// Between two chips.
  final double chipGap;

  /// How much narrower a chip is than another button with its label.
  final double chipTrim;

  /// Between the list and what stands right of it on a wide page.
  final double listGap;

  /// Between the head of an archive's page and its files.
  final double aboveFiles;

  /// The width of what stands right of the list, with the margin of the page.
  double get columnWidth => listRight - listGap;

  /// For the part of a wide page that has the panels right of it.
  UploadsMeasures get besideColumn => UploadsMeasures._(
    isWide: isWide,
    left: left,
    right: right,
    listRight: listGap,
    switchRight: switchRight - columnWidth,
    chipGap: chipGap,
    chipTrim: chipTrim,
    listGap: listGap,
    aboveFiles: aboveFiles,
  );
}
