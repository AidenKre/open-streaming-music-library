import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/services/search_text.dart';

// Every test runs under `testWidgets` for its fake clock: `tester.pump(d)`
// moves the wait on exactly, and a wait still running at the end fails it.

Duration _ms(int milliseconds) => Duration(milliseconds: milliseconds);

/// A search text and everything it told.
({SearchText search, List<String> told}) _searchText() {
  final told = <String>[];
  return (search: SearchText(onChanged: told.add), told: told);
}

void main() {
  _waiting();
  _withoutTheWait();
  _sameText();
  _disposed();
}

void _waiting() => group('change', () {
  testWidgets('five changes tell once, 300 ms after the last, the last text', (
    tester,
  ) async {
    final (:search, :told) = _searchText();
    for (final raw in ['b', 'bl', 'blu', 'blue', 'blues']) {
      await tester.pump(_ms(70));
      search.change(raw);
    }

    await tester.pump(_ms(299));
    expect(told, isEmpty);
    expect(search.text, '');

    await tester.pump(_ms(1));
    expect(told, ['blues']);
    expect(search.text, 'blues');

    await tester.pump(_ms(1000));
    expect(told, ['blues']);
  });
});

void _withoutTheWait() => group('without the wait', () {
  testWidgets('submit tells at once and ends the wait', (tester) async {
    final (:search, :told) = _searchText();
    search.change('blu');
    await tester.pump(_ms(100));

    search.submit('blues');
    expect(told, ['blues']);
    expect(search.text, 'blues');

    await tester.pump(_ms(1000));
    expect(told, ['blues']);
  });

  testWidgets('clear tells the empty text at once and ends the wait', (
    tester,
  ) async {
    final (:search, :told) = _searchText();
    search.submit('blues');
    search.change('blues rock');
    await tester.pump(_ms(100));

    search.clear();
    expect(told, ['blues', '']);
    expect(search.text, '');

    await tester.pump(_ms(1000));
    expect(told, ['blues', '']);
  });

  testWidgets('submitting the text already taken over still ends the wait', (
    tester,
  ) async {
    final (:search, :told) = _searchText();
    search.submit('blues');
    search.change('jazz');
    search.submit('blues');

    await tester.pump(_ms(1000));
    expect(told, ['blues']);
    expect(search.text, 'blues');
  });

  testWidgets('a clear from inside the callback is the text that stays', (
    tester,
  ) async {
    final told = <String>[];
    late final SearchText search;
    search = SearchText(
      onChanged: (text) {
        told.add(text);
        if (text == 'blues') search.clear();
      },
    );

    search.submit('blues');

    expect(told, ['blues', '']);
    expect(search.text, '');
  });
});

void _sameText() => group('the text taken over', () {
  testWidgets('has no spaces around it, and spaces alone are no text', (
    tester,
  ) async {
    final (:search, :told) = _searchText();
    search.change('  deep  blue ');
    await tester.pump(_ms(300));
    expect(told, ['deep  blue']);

    search.submit(' jazz ');
    expect(told, ['deep  blue', 'jazz']);

    search.change('   ');
    await tester.pump(_ms(300));
    expect(told, ['deep  blue', 'jazz', '']);
  });

  testWidgets('tells nothing when a change goes back to it', (tester) async {
    final (:search, :told) = _searchText();
    search.submit('blues');

    search.change('blue');
    await tester.pump(_ms(100));
    search.change('blues ');
    await tester.pump(_ms(1000));

    expect(told, ['blues']);
    expect(search.text, 'blues');
  });
});

void _disposed() => group('dispose', () {
  testWidgets('during a wait tells nothing', (tester) async {
    final (:search, :told) = _searchText();
    search.change('blues');
    await tester.pump(_ms(299));

    search.dispose();
    await tester.pump(_ms(1000));

    expect(told, isEmpty);
  });

  testWidgets('lets no later call tell anything', (tester) async {
    final (:search, :told) = _searchText();
    search.submit('blues');
    search.dispose();

    search.submit('jazz');
    search.clear();
    search.change('rock');
    await tester.pump(_ms(1000));

    expect(told, ['blues']);
  });
});
