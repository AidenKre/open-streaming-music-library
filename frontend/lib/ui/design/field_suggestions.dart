import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// Which suggestions of a field are open in its list, and which is marked.
class FieldSuggestions extends ChangeNotifier {
  FieldSuggestions({required this.onChosen});

  /// Gets the chosen one, once the list is closed.
  final ValueChanged<String> onChosen;

  List<String> _given = const [];
  String? _marked;

  /// Since something was typed, and until the list is closed.
  bool _isWanted = false;

  /// Those in the list, from the top; empty while it is closed.
  List<String> get open => _isWanted ? _given : const [];

  String? get marked => _marked;

  /// Takes the suggestions there are now. Whoever gives them builds anew.
  void give(List<String> suggestions) {
    _given = List.unmodifiable(suggestions);
    if (!_given.contains(_marked)) _marked = null;
  }

  void openAfterTyping() {
    _isWanted = true;
    notifyListeners();
  }

  void close() {
    if (!_isWanted) return;
    _isWanted = false;
    _marked = null;
    notifyListeners();
  }

  void choose(String suggestion) {
    close();
    onChosen(suggestion);
  }

  /// Uses the keys of an open list and leaves all others.
  KeyEventResult pressKey(KeyEvent event) {
    if (open.isEmpty) return .ignored;
    bool isPress(LogicalKeyboardKey key) =>
        SingleActivator(key).accepts(event, HardwareKeyboard.instance);

    final marked = _marked;
    if (isPress(.arrowDown)) {
      _markBy(1);
    } else if (isPress(.arrowUp)) {
      _markBy(-1);
    } else if (isPress(.escape)) {
      close();
    } else if (marked != null && (isPress(.enter) || isPress(.numpadEnter))) {
      choose(marked);
    } else {
      return .ignored;
    }
    return .handled;
  }

  /// Marks the one [step] further, round the ends. With none marked that is the
  /// first or the last.
  void _markBy(int step) {
    final marked = _marked;
    final int from;
    if (marked != null) {
      from = _given.indexOf(marked);
    } else {
      from = step > 0 ? -1 : 0;
    }
    _marked = _given[(from + step) % _given.length];
    notifyListeners();
  }
}
