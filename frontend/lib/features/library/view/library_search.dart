import 'package:flutter/widgets.dart';
import 'package:frontend/features/library/library_viewmodel.dart';
import 'package:frontend/features/library/view/library_words.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/ui/design/text_field.dart';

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
  late String _text = widget.searchText;

  /// What was typed since the last search text came, without spaces around it:
  /// each of them may still come back as the search text.
  final _typed = <String>[];

  @override
  void didUpdateWidget(LibrarySearch oldWidget) {
    super.didUpdateWidget(oldWidget);
    final searchText = widget.searchText;
    if (searchText == oldWidget.searchText) return;
    final place = _typed.lastIndexOf(searchText);
    if (place >= 0) {
      _typed.removeRange(0, place + 1);
    } else {
      _typed.clear();
      if (searchText != _text.trim()) _text = searchText;
    }
  }

  void _change(String text) {
    setState(() => _text = text);
    _typed.add(text.trim());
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
    keyboard: .text,
    action: .search,
    onSubmit: widget.commands.submitSearchText,
    autocorrect: false,
    sign: .search,
    hasClearButton: true,
  );
}
