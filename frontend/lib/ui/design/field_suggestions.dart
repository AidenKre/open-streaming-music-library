import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'key_press.dart';

/// Which suggestions of a field are open in its list, and which is marked.
class FieldSuggestions extends ChangeNotifier {
  FieldSuggestions({required this.onChosen});

  /// Gets the chosen one, once the list is closed.
  final ValueChanged<String> onChosen;

  List<String> _given = const [];
  String? _marked;

  /// Since something was typed, and until the list is closed.
  bool _isWanted = false;

  /// The key that chose one, for as long as it is held. The list is closed by
  /// then, so its repeats would go on to the field.
  PhysicalKeyboardKey? _choosingKey;

  /// Those in the list, from the top; empty while it is closed.
  List<String> get open => _isWanted ? _given : const [];

  String? get marked => _marked;

  /// Takes the suggestions there are now. Whoever gives them builds anew.
  void give(List<String> suggestions) {
    _given = List.unmodifiable(suggestions);
    if (!_given.contains(_marked)) _marked = null;
  }

  /// Marks none: the one marked before was for another text.
  void openAfterTyping() {
    _isWanted = true;
    _marked = null;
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

  /// Uses the keys of an open list, and the repeats of the one that has chosen.
  /// It leaves all others.
  KeyEventResult pressKey(KeyEvent event) {
    if (event.physicalKey == _choosingKey) {
      if (event is KeyRepeatEvent) return .handled;
      _choosingKey = null;
    }
    if (open.isEmpty) return .ignored;
    final marked = _marked;
    if (event.isPressOf(.arrowDown)) {
      _markBy(1);
    } else if (event.isPressOf(.arrowUp)) {
      _markBy(-1);
    } else if (event.isPressOf(.escape)) {
      close();
    } else if (marked != null &&
        (event.isPressOf(.enter) || event.isPressOf(.numpadEnter))) {
      _choosingKey = event.physicalKey;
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
