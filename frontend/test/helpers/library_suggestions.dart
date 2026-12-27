import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/services/edit_outbox.dart';

/// What the library suggests for a tag, answered when the test says so.
class LibrarySuggestions extends Fake implements EditOutbox {
  final asked = <(String, String)>[];
  final _answers = <Completer<List<String>>>[];

  @override
  Future<List<String>> fieldSuggestions(String fieldKey, String prefix) {
    asked.add((fieldKey, prefix));
    _answers.add(Completer());
    return _answers.last.future;
  }

  void answer(int question, List<String> texts) =>
      _answers[question].complete(texts);

  void fail(int question) =>
      _answers[question].completeError(Exception('disk'));
}
