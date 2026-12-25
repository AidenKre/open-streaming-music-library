// What the library suggests while a tag is typed: when it is asked, and which
// answers count. testWidgets for its fake time.
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/editable_fields.dart';
import 'package:frontend/services/edit_outbox.dart';
import 'package:frontend/services/field_suggester.dart';

import '../helpers/test_container.dart';

void main() {
  _askingTests();
  _answerTests();
}

/// The suggestions of one form over a library that answers when the test says
/// so.
class _Form {
  _Form() {
    container.listen(fieldSuggesterProvider('form'), (_, _) {});
  }

  final library = _Library();
  late final container = testContainer(
    overrides: [editOutboxProvider.overrideWithValue(library)],
  );

  FieldSuggester get suggester =>
      container.read(fieldSuggesterProvider('form').notifier);

  TagSuggestions? get shown => container.read(fieldSuggesterProvider('form'));
}

class _Library extends Fake implements EditOutbox {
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

const _wait = Duration(milliseconds: 250);
const _tick = Duration(milliseconds: 1);

void _askingTests() {
  testWidgets('five letters typed fast ask once, 250 ms after the last one, '
      'for the whole text', (tester) async {
    final form = _Form();
    for (final text in ['m', 'mi', 'mir', 'mira', 'mira ']) {
      form.suggester.typed('artist', text);
      await tester.pump(const Duration(milliseconds: 100));
    }
    await tester.pump(const Duration(milliseconds: 149));
    expect(form.library.asked, isEmpty);
    await tester.pump(_tick);
    expect(form.library.asked, [('artist', 'mira ')]);
  });

  testWidgets('a tag without suggestions, an emptied one and a form that was '
      'left ask nothing', (tester) async {
    final form = _Form();
    form.suggester.typed('title', 'No');
    await tester.pump(_wait);
    form.suggester
      ..typed('genre', 'am')
      ..typed('genre', ' ');
    await tester.pump(_wait);
    form.suggester
      ..typed('genre', 'am')
      ..stop();
    await tester.pump(_wait);
    expect(form.library.asked, isEmpty);

    form.suggester.typed('genre', 'am');
    form.container.dispose();
    await tester.pump(_wait);
    expect(form.library.asked, isEmpty);
  });
}

void _answerTests() {
  testWidgets('an answer for an older text changes nothing, whether it comes '
      'before the newer question, after it or after its answer', (
    tester,
  ) async {
    final form = _Form();
    form.suggester.typed('album', 'm');
    await tester.pump(_wait);
    form.suggester.typed('album', 'mo');
    form.library.answer(0, ['Moth']);
    await tester.pump(_tick);
    expect(form.shown, isNull);

    await tester.pump(_wait);
    form.suggester.typed('album', 'mor');
    await tester.pump(_wait);
    form.library.answer(2, ['Morning']);
    await tester.pump(_tick);
    form.library.answer(1, ['Moth', 'Morning']);
    await tester.pump(_tick);
    expect(form.shown?.key, 'album');
    expect(form.shown?.texts, ['Morning']);
  });

  testWidgets('the suggestions go when another tag is typed in, when there are '
      'none for the text, when they cannot be read and when they are stopped, '
      'and stay while the same tag is typed on', (tester) async {
    final form = _Form();
    Future<void> suggestFor(String key, String text) async {
      form.suggester.typed(key, text);
      await tester.pump(_wait);
      form.library.answer(form.library.asked.length - 1, ['Ambient']);
      await tester.pump(_tick);
      expect(form.shown?.key, key);
    }

    await suggestFor('genre', 'a');
    form.suggester.typed('genre', 'am');
    expect(form.shown?.texts, ['Ambient']);
    await tester.pump(_wait);
    form.library.answer(1, []);
    await tester.pump(_tick);
    expect(form.shown, isNull);

    await suggestFor('genre', 'a');
    form.suggester.typed('title', 'x');
    expect(form.shown, isNull);

    await suggestFor('genre', 'a');
    form.suggester.typed('genre', 'am');
    await tester.pump(_wait);
    form.library.fail(4);
    await tester.pump(_tick);
    expect(form.shown, isNull);

    await suggestFor('genre', 'a');
    form.suggester.typed('artist', 'a');
    expect(form.shown, isNull);

    await suggestFor('genre', 'a');
    form.suggester.stop();
    expect(form.shown, isNull);
  });
}
