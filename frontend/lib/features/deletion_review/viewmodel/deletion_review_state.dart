import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/app/value_equal.dart';

/// The review of a deletion.
final class DeletionReviewState extends ValueEqual {
  DeletionReviewState({
    required this.isOpen,
    required this.status,
    required this.count,
    required List<ReviewedTrack> tracks,
    required this.problem,
    required this.asksForNumber,
    required this.typedNumber,
    required this.isNumberWrong,
    required this.canDelete,
    required this.isSending,
  }) : tracks = List.unmodifiable(tracks);

  /// False once it was cancelled, has no track left or has handed over the
  /// deletion. The rest stays as it was.
  final bool isOpen;

  /// Loading while the server is asked for a preview, and an error without one.
  /// Where another try can help, the error offers a new review.
  final LoadStatus status;

  /// How many tracks are to be deleted.
  final int count;

  /// In the order of the request. While a preview is out, those of the one
  /// before that are still to be deleted, without what the server said of them;
  /// none with an error.
  final List<ReviewedTrack> tracks;

  /// Why nothing can be deleted as it is, or was; null when nothing is wrong,
  /// and without a preview.
  final String? problem;

  /// Whether the [count] has to be typed.
  final bool asksForNumber;
  final String typedNumber;

  /// Whether [typedNumber] is another number than [count], and does not begin
  /// as it does.
  final bool isNumberWrong;

  /// Whether the deletion can be handed over now.
  final bool canDelete;

  /// Whether it is being handed over. The review cannot be closed meanwhile.
  final bool isSending;

  @override
  List<Object?> get fields => [
    isOpen,
    status,
    count,
    tracks,
    problem,
    asksForNumber,
    typedNumber,
    isNumberWrong,
    canDelete,
    isSending,
  ];
}

/// One track of the review.
final class ReviewedTrack extends ValueEqual {
  ReviewedTrack({
    required this.id,
    required this.title,
    required this.length,
    required List<String> details,
    required this.bytes,
    required this.verdict,
    required this.isBlocking,
    required this.offersRefresh,
  }) : details = List.unmodifiable(details);

  /// What the commands take. Never shown.
  final String id;

  final String title;

  /// Null where the library on this device does not know it.
  final Duration? length;

  /// Lines that tell it from another track.
  final List<String> details;

  /// The size of its file on the server; null where the server does not say.
  final int? bytes;

  /// What the server says of its deletion; null while it is asked.
  final String? verdict;

  /// Whether nothing can be deleted while this track is here as it is.
  final bool isBlocking;

  /// Whether the server's version of it can be taken over.
  final bool offersRefresh;

  @override
  List<Object?> get fields => [
    id,
    title,
    length,
    details,
    bytes,
    verdict,
    isBlocking,
    offersRefresh,
  ];
}
