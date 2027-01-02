import 'package:frontend/models/app/value_equal.dart';
import 'package:frontend/models/library_scope.dart';

/// Why edits need the person, in the order they are listed.
enum EditIssueGroup {
  conflicts('In conflict'),
  rejected('Rejected'),
  unsaved('Not saved yet');

  const EditIssueGroup(this.heading);

  final String heading;
}

/// One unsent edit that needs the person. An edit of a whole album or artist is
/// one.
sealed class EditIssue extends ValueEqual {
  const EditIssue({
    required this.entryId,
    required this.name,
    required this.artist,
    required this.trackCount,
  });

  /// The outbox entry, for the answers only; never shown to a person.
  final int entryId;

  /// Of the track, album or artist.
  final String name;

  /// Whose track or album it is; null for an artist, and where it is not known.
  final String? artist;

  /// How many tracks the edit of an album or artist is about; null for that of
  /// one track, and when none of them is left.
  final int? trackCount;

  EditIssueGroup get group;

  @override
  List<Object?> get fields => [entryId, name, artist, trackCount];
}

/// One that is not sent until the person has answered a question.
sealed class EditQuestion extends EditIssue {
  const EditQuestion({
    required super.entryId,
    required super.name,
    required super.artist,
    required super.trackCount,
  });

  @override
  EditIssueGroup get group => .conflicts;
}

/// The server has a newer version of what was edited.
final class EditConflict extends EditQuestion {
  EditConflict({
    required super.entryId,
    required super.name,
    required super.artist,
    required super.trackCount,
    required this.changedCount,
    required List<String> changedTracks,
  }) : changedTracks = List.unmodifiable(changedTracks);

  /// How many tracks of an album or artist are newer on the server; 0 for the
  /// edit of one track.
  final int changedCount;

  /// The names of the first of them.
  final List<String> changedTracks;

  @override
  List<Object?> get fields => [...super.fields, changedCount, changedTracks];
}

/// The new name of an artist belongs to another one by now: saving it would
/// merge the two.
final class MergeQuestion extends EditQuestion {
  const MergeQuestion({
    required super.entryId,
    required super.name,
    required super.trackCount,
    required this.renamed,
    required this.newName,
    required this.question,
  }) : super(artist: null);

  final ArtistScope renamed;
  final String newName;
  final String question;

  @override
  List<Object?> get fields => [...super.fields, renamed, newName, question];
}

/// The server refused it for good, and it was undone here.
final class RejectedEdit extends EditIssue {
  const RejectedEdit({
    required super.entryId,
    required super.name,
    required super.artist,
    required super.trackCount,
    required this.reason,
  });

  final String reason;

  @override
  EditIssueGroup get group => .rejected;

  @override
  List<Object?> get fields => [...super.fields, reason];
}

/// The server could not save it now.
final class UnsavedEdit extends EditIssue {
  const UnsavedEdit({
    required super.entryId,
    required super.name,
    required super.artist,
    required super.trackCount,
    required this.sentence,
  });

  /// What the server said.
  final String sentence;

  @override
  EditIssueGroup get group => .unsaved;

  @override
  List<Object?> get fields => [...super.fields, sentence];
}
