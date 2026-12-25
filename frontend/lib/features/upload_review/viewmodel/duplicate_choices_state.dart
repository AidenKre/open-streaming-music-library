import 'package:frontend/models/app/value_equal.dart';
import 'package:frontend/models/upload_duplicate_answer.dart';
import 'package:frontend/models/upload_duplicate_banners.dart';

/// What can be answered about the possible duplicates of the file on screen.
class DuplicateChoices extends ValueEqual {
  DuplicateChoices({
    required Map<DuplicateBannerKind, List<DuplicateAnswerButton>> answers,
    required Map<DuplicateBannerKind, String> chosenTexts,
    required List<DuplicateAnswerButton> conflictAnswers,
    required this.canPlayTracks,
    required this.playingTrackUuid,
  }) : answers = Map.unmodifiable({
         for (final MapEntry(:key, :value) in answers.entries)
           key: List<DuplicateAnswerButton>.unmodifiable(value),
       }),
       chosenTexts = Map.unmodifiable(chosenTexts),
       conflictAnswers = List.unmodifiable(conflictAnswers);

  /// The buttons of each banner of the file, in their order.
  final Map<DuplicateBannerKind, List<DuplicateAnswerButton>> answers;

  /// What a banner says in place of the question that was answered.
  final Map<DuplicateBannerKind, String> chosenTexts;

  /// The buttons for a duplicate that was found after the import was confirmed.
  final List<DuplicateAnswerButton> conflictAnswers;

  final bool canPlayTracks;

  /// The library track that plays or is about to; its button pauses it.
  final String? playingTrackUuid;

  @override
  List<Object?> get fields => [
    answers,
    chosenTexts,
    conflictAnswers,
    canPlayTracks,
    playingTrackUuid,
  ];
}

class DuplicateAnswerButton extends ValueEqual {
  const DuplicateAnswerButton(this.answer, {required this.isOn});

  final DuplicateAnswer answer;
  final bool isOn;

  @override
  List<Object?> get fields => [answer, isOn];
}
