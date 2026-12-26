import 'package:frontend/ui/design/layout.dart';

/// Where the parts of the page stand.
enum DuplicatesMeasures {
  compact(
    headLeft: 14,
    headRight: 14,
    panelLeft: 10,
    panelRight: 10,
    betweenPanels: 6,
    betweenFacts: 7.5,
    playerTop: 3.5,
    playerLeft: 12,
    playerRight: 14,
    factsSide: 16,
    aboveFacts: 4,
    aboveButtons: 0,
    buttonsSide: 12,
    belowButtons: 4,
    editWidth: 120,
  ),
  medium(
    headLeft: 14,
    headRight: 14,
    panelLeft: 10,
    panelRight: 10,
    betweenPanels: 6,
    betweenFacts: 7.5,
    playerTop: 3.5,
    playerLeft: 12,
    playerRight: 14,
    factsSide: 16,
    aboveFacts: 4,
    aboveButtons: 0,
    buttonsSide: 12,
    belowButtons: 4,
    editWidth: 120,
  ),
  wide(
    headLeft: 48,
    headRight: 64,
    panelLeft: 48,
    panelRight: 64,
    betweenPanels: 40,
    betweenFacts: 25.5,
    playerTop: 16,
    playerLeft: 26,
    playerRight: 24,
    factsSide: 26,
    aboveFacts: 26,
    aboveButtons: 25.5,
    buttonsSide: 26,
    belowButtons: 24,
    editWidth: 150,
  );

  const DuplicatesMeasures({
    required this.headLeft,
    required this.headRight,
    required this.panelLeft,
    required this.panelRight,
    required this.betweenPanels,
    required this.betweenFacts,
    required this.playerTop,
    required this.playerLeft,
    required this.playerRight,
    required this.factsSide,
    required this.aboveFacts,
    required this.aboveButtons,
    required this.buttonsSide,
    required this.belowButtons,
    required this.editWidth,
  });

  factory DuplicatesMeasures.of(OsmlLayout layout) =>
      layout.responsive(compact: compact, medium: medium, wide: wide);

  /// The margins of what stands above the pair.
  final double headLeft;
  final double headRight;

  /// The margins of the pair's panels and buttons.
  final double panelLeft;
  final double panelRight;

  /// Below each other on compact, beside each other on wide.
  final double betweenPanels;

  // Within a panel.
  final double betweenFacts;
  final double playerTop;
  final double playerLeft;
  final double playerRight;
  final double factsSide;
  final double aboveFacts;
  final double aboveButtons;
  final double buttonsSide;
  final double belowButtons;

  /// The least width of 'Edit tags'.
  final double editWidth;

  /// The least width of the buttons below the panels on wide: a deletion, and
  /// what sets the pair aside.
  static const deleteWidth = 220.0;
  static const decideWidth = 260.0;
  static const buttonHeight = 48.0;

  /// From the filter to the right edge of the margin, on wide.
  static const filterWidth = 290.0;

  /// The covers, with the room of their tape and marks.
  static const headCover = 44.0;
  static const panelCover = 68.0;

  /// How far the letters of a line stand right of a frame.
  static const textIndent = 4.0;
}
