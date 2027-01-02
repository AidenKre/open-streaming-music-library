import 'package:flutter/widgets.dart';
import 'package:frontend/features/library/library_viewmodel.dart';
import 'package:frontend/features/library/view/library_words.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/ui/design/text_field.dart';

/// The field that searches the shown [tab]: 'Search albums'.
///
/// It begins with [searchText] and then keeps what is typed as it is typed,
/// also the space after a word, which [searchText] does not have. The action
/// key submits, and the clear button ends the search at once.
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
  late String _text = widget.searchText;

  void _change(String text) {
    setState(() => _text = text);
    if (text.isEmpty) {
      widget.commands.clearSearchText();
    } else {
      widget.commands.changeSearchText(text);
    }
  }

  @override
  Widget build(BuildContext context) => TextField(
    hint: widget.tab.searchHint,
    text: _text,
    onChanged: _change,
    size: widget.isWide ? .low : .regular,
    action: .search,
    onSubmit: widget.commands.submitSearchText,
    autocorrect: false,
    sign: .search,
    hasClearButton: true,
  );
}
