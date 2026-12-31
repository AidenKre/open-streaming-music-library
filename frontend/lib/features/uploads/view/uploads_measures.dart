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
  );

  /// Where the word 'Filter' and the rule below the chips begin on a wide page.
  static const filterLeft = 42.0;
  static const ruleLeft = 40.0;

  /// The room above the word 'Filter', beside the chips and above them.
  static const aboveFilterBeside = 17.0;
  static const aboveFilter = 20.0;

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
}
