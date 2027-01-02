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

  /// How far the sentences about the tags stand in from them.
  static const sentenceInset = 2.0;

  /// The room above the line that says how far an edit reaches, and below it.
  static const aboveCompactReach = 5.0;
  static const belowCompactReach = 14.0;
  static const aboveWideReach = 7.0;
  static const belowWideReach = 16.0;

  /// The room below the bar of a save that the server still runs.
  static const belowProgress = 14.0;

  /// The width at which the note below the fields of an album wraps on a wide
  /// page.
  static const wideNoteWidth = 488.0;

  /// The room above and below a note below the fields of a compact page.
  static const aboveNote = 13.0;
  static const belowNote = 4.0;

  /// The room above that note on a wide page.
  static const aboveWideNote = 20.0;

  /// The room above the sentence about the places of a name.
  static const abovePlacesSentence = 5.0;

  /// The room above the frame of a single's note, and inside it.
  static const aboveSingleBox = 18.0;
  static const singleBoxLeft = 16.0;
  static const singleBoxRight = 32.0;
  static const singleBoxEnds = 12.0;

  /// Between the cover in such a row and the name.
  static const afterPlaceCover = 14.0;

  /// Where the words of a row of an album and of the singles stand.
  static const albumWordsDrop = 2.0;
  static const singlesWordsDrop = 8.0;

  /// Where the sign of the singles stands, in the place of a cover.
  static const singlesSignInset = 6.0;

  /// The square cover in a row of the places of a name.
  static const placeCover = 36.0;

  /// The height of such a row.
  static const placeRow = 46.0;

  /// The room below the head of those rows.
  static const abovePlaces = 8.0;
}
