import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/suggestions.dart' show SuggestionRail;

import 'suggestions_harness.dart';

void main() {
  _pickRoundTests();
}

void _pickRoundTests() {
  test('a rail has another round only when new picks are other tracks or in '
      'another order, not when they are the same or one row is '
      'replaced', () async {
    final h = await SuggestionsHarness.opened();
    int round(SuggestionRail rail) => h.state.of(rail)!.pickRound;
    final first = round(rediscover);

    await h.startElsewhere(oldId(1));
    await h.shows((state) => state.names[rediscover]!.first == oldTitle(21));
    expect(round(rediscover), first);

    // The same tracks, with the one that took a place now at the end.
    h.commands.takeNewPicks();
    await h.shows((state) => state.of(rediscover)!.pickRound != first);
    expect(h.state.names[rediscover], old(2, 21));
    final second = round(rediscover);
    final artists = round(moreFromArtists);

    // Only the other rail has other tracks when Home comes back.
    h.commands.setHomeVisible(false);
    await h.hear('m9');
    h.commands.setHomeVisible(true);
    await h.shows((state) => state.of(moreFromArtists)!.pickRound != artists);
    expect(round(rediscover), second);

    await h.hear(oldId(2));
    h.commands.takeNewPicks();
    await h.shows((state) => state.of(rediscover)!.pickRound != second);
    expect(h.state.names[rediscover], old(3, 22));
  });
}
