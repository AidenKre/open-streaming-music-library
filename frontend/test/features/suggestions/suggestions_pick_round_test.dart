import 'package:flutter_test/flutter_test.dart';

import 'suggestions_harness.dart';

void main() {
  _pickRoundTests();
}

void _pickRoundTests() {
  test('new picks are another round, also of the same tracks, and a single '
      'replaced row is not', () async {
    final h = await SuggestionsHarness.opened();
    int round() => h.state.of(rediscover)!.pickRound;
    final first = round();

    await h.startElsewhere(oldId(1));
    await h.shows((state) => state.names[rediscover]!.first == oldTitle(21));
    expect(round(), first);

    h.commands.takeNewPicks();
    await h.shows((state) => state.of(rediscover)!.pickRound != first);
    final second = round();
    final names = h.state.names;

    h.commands.takeNewPicks();
    await h.shows((state) => state.of(rediscover)!.pickRound != second);
    expect(h.state.names, names);
  });
}
