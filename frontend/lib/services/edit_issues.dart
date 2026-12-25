import 'package:frontend/models/edit_issue.dart';
import 'package:riverpod/riverpod.dart';

/// The unsent edits that need the person, each named for them, in the order
/// they were made.
final editIssuesProvider = StreamProvider.autoDispose<List<EditIssue>>(
  (ref) => throw UnimplementedError(),
);
