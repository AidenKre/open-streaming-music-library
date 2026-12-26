import 'package:frontend/ui/design/layout.dart';

/// Where the parts of the page stand.
enum DownloadsMeasures {
  /// The room above a heading reaches into what stands before it, so that the
  /// lists are closer together.
  compact(
    left: 14,
    right: 14,
    besideNotice: 4,
    raisedHead: 8,
    raisedAfterProgress: 15,
    clearWidth: 90,
    aboveClear: 8,
    belowClear: 14,
  ),
  medium(
    left: 14,
    right: 14,
    besideNotice: 4,
    raisedHead: 0,
    raisedAfterProgress: 0,
    clearWidth: 90,
    aboveClear: 8,
    belowClear: 14,
  ),
  wide(
    left: 48,
    right: 64,
    besideNotice: 0,
    raisedHead: 0,
    raisedAfterProgress: 0,
    clearWidth: 110,
    aboveClear: 10,
    belowClear: 12,
  );

  const DownloadsMeasures({
    required this.left,
    required this.right,
    required this.besideNotice,
    required this.raisedHead,
    required this.raisedAfterProgress,
    required this.clearWidth,
    required this.aboveClear,
    required this.belowClear,
  }) : assert(
         raisedHead <= aboveClear,
         'Clear would cover the end of the row before it.',
       );

  factory DownloadsMeasures.of(OsmlLayout layout) =>
      layout.responsive(compact: compact, medium: medium, wide: wide);

  /// The margins of the page.
  final double left;
  final double right;

  /// The room at the sides of the notice why downloads wait, besides the
  /// margins.
  final double besideNotice;

  /// How far a heading is raised into the row or button before it, and how far
  /// into a row that ends with a progress line in the place of a rule.
  final double raisedHead;
  final double raisedAfterProgress;

  final double clearWidth;

  /// The room above and below Clear in the line of its heading.
  final double aboveClear;
  final double belowClear;
}
