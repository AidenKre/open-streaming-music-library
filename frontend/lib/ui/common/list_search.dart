import 'package:flutter/widgets.dart';
import 'package:frontend/ui/design/text_field.dart';

/// The field that searches the list of a page: 'Search albums'.
///
/// It keeps what is typed as it is typed, also the space after a word, which
/// [searchText] does not have. A [searchText] that the user did not type here
/// takes its place. The action key submits, and the clear button ends the
/// search at once.
class ListSearch extends StatefulWidget {
  const ListSearch({
    super.key,
    required this.hint,
    required this.searchText,
    required this.isWide,
    required this.onChanged,
    required this.onSubmit,
    required this.onClear,
  });

  final String hint;

  /// What the list is searched for, as the state of the page has it.
  final String searchText;

  /// Whether it stands in the head of a wide page, where it is lower.
  final bool isWide;

  /// Called with what is typed, unless that is nothing.
  final ValueChanged<String> onChanged;
  final ValueChanged<String> onSubmit;

  /// Called when the field is emptied.
  final VoidCallback onClear;

  @override
  State<ListSearch> createState() => _ListSearchState();
}

class _ListSearchState extends State<ListSearch> {
  late String _text = widget.searchText;

  /// What was typed since the last search text came, without spaces around it:
  /// each of them may still come back as the search text.
  final _typed = <String>[];

  @override
  void didUpdateWidget(ListSearch oldWidget) {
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
      widget.onClear();
    } else {
      widget.onChanged(text);
    }
  }

  @override
  Widget build(BuildContext context) => TextField(
    hint: widget.hint,
    text: _text,
    onChanged: _change,
    size: widget.isWide ? .low : .regular,
    action: .search,
    onSubmit: widget.onSubmit,
    autocorrect: false,
    sign: .search,
    hasClearButton: true,
  );
}
