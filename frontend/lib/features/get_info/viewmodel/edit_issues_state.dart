import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/app/value_equal.dart';
import 'package:frontend/models/artist_merge_preview.dart';
import 'package:frontend/models/edit_issue.dart';

final class EditIssuesState extends ValueEqual {
  EditIssuesState({
    required this.isOpen,
    required this.status,
    required List<EditIssue> issues,
    required this.asked,
    required this.merge,
    required Set<int> sending,
    required this.sendOffReason,
  }) : issues = List.unmodifiable(issues),
       sending = Set.unmodifiable(sending);

  final bool isOpen;
  final LoadStatus status;

  /// In the order the edits were made.
  final List<EditIssue> issues;

  /// The one of [issues] that is shown alone, as a question; null for the list.
  final EditQuestion? asked;

  /// What the merge does that [asked] is about; null for another question, and
  /// while it is not known.
  final ArtistMergePreview? merge;

  /// The ids of the edits that are being sent again.
  final Set<int> sending;

  /// Why no edit can be sent again now; null when it can.
  final String? sendOffReason;

  @override
  List<Object?> get fields => [
    isOpen,
    status,
    issues,
    asked,
    merge,
    sending,
    sendOffReason,
  ];
}
