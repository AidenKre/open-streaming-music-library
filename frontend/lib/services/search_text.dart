/// The search text of a list: what is typed counts once the typing pauses for
/// [wait].
class SearchText {
  /// [onChanged] is told each time [text] became another one.
  SearchText({required void Function(String text) onChanged});

  static const wait = Duration(milliseconds: 300);

  /// The text the list is searched for, without spaces around it; empty when
  /// there is no search.
  String get text => throw UnimplementedError();

  /// The text field now holds [raw].
  void change(String raw) => throw UnimplementedError();

  /// The person is done typing: [raw] counts without the wait.
  void submit(String raw) => throw UnimplementedError();

  /// Ends the search without the wait.
  void clear() => throw UnimplementedError();

  void dispose() => throw UnimplementedError();
}
