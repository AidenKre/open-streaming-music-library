import 'package:flutter/widgets.dart';
import 'package:frontend/features/library/library_viewmodel.dart';
import 'package:frontend/models/media_kind.dart';

/// The field that searches the shown [tab]: 'Search albums'.
///
/// It keeps what is typed as it is typed, also the space after a word, which
/// [searchText] does not have. A [searchText] that the user did not type here
/// takes its place. The action key submits, and the clear button ends the
/// search at once.
class LibrarySearch extends StatefulWidget {
  const LibrarySearch({
    super.key,
    required this.tab,
    required this.searchText,
    required this.isWide,
    required this.commands,
  });

  final MediaKind tab;

  /// What the lists are searched for, as `LibraryState.searchText` has it.
  final String searchText;

  /// Whether it stands in the head of a wide page, where it is lower.
  final bool isWide;

  final LibraryCommands commands;

  @override
  State<LibrarySearch> createState() => _LibrarySearchState();
}

class _LibrarySearchState extends State<LibrarySearch> {
  @override
  Widget build(BuildContext context) => throw UnimplementedError();
}
