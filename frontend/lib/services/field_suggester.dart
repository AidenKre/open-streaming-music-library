import 'package:frontend/models/editable_fields.dart';
import 'package:riverpod/riverpod.dart';

/// What the library suggests for the tag that is being typed in; null while
/// there is nothing. The library is asked once the typing has paused, and an
/// answer for a text that has changed since is dropped.
class FieldSuggester extends Notifier<TagSuggestions?> {
  FieldSuggester(this.subject);

  /// What the tags are of: each form has its own suggestions.
  final Object subject;

  @override
  TagSuggestions? build() => null;

  /// The user changed the tag [key], which now reads [text].
  void typed(String key, String text) => throw UnimplementedError();

  /// Takes the suggestions away, and drops an answer that is still to come.
  void stop() => throw UnimplementedError();
}

final fieldSuggesterProvider = NotifierProvider.autoDispose
    .family<FieldSuggester, TagSuggestions?, Object>(FieldSuggester.new);
