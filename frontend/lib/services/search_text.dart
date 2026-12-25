import 'dart:async';

import 'package:riverpod/riverpod.dart';

/// The search text of a provider that holds nothing else: it tells the
/// listeners of the provider each time the text became another one, and ends
/// with it.
SearchText startSearchText(Ref ref) {
  final searchText = SearchText(onChanged: (_) => ref.notifyListeners());
  ref.onDispose(searchText.dispose);
  return searchText;
}

/// The search text of a list: what is typed counts once the typing pauses for
/// [wait].
class SearchText {
  /// [onChanged] is told each time [text] became another one.
  SearchText({required void Function(String text) onChanged})
    : _onChanged = onChanged;

  static const wait = Duration(milliseconds: 300);

  final void Function(String text) _onChanged;
  String _text = '';
  Timer? _waiting;
  bool _disposed = false;

  /// The text the list is searched for, without spaces around it; empty when
  /// there is no search.
  String get text => _text;

  /// The text field now holds [raw].
  void change(String raw) {
    if (_disposed) return;
    _waiting?.cancel();
    _waiting = Timer(wait, () => submit(raw));
  }

  /// The person is done typing: [raw] counts without the wait.
  void submit(String raw) {
    _waiting?.cancel();
    final text = raw.trim();
    if (_disposed || text == _text) return;
    _text = text;
    _onChanged(text);
  }

  /// Ends the search without the wait.
  void clear() => submit('');

  void dispose() {
    _disposed = true;
    _waiting?.cancel();
  }
}
