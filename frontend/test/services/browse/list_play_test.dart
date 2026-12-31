// Whether Play is on for a whole list, and why it is off.
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/playback/media_token_binding.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/services/download_providers.dart';
import 'package:frontend/services/library_actions.dart';
import 'package:frontend/services/library_shuffle.dart';
import 'package:riverpod/riverpod.dart';

import '../../helpers/test_container.dart';

void main() {
  _playTests();
  _awaitedPlayTest();
}

void _playTests() {
  for (final (name, offline, onlyDownloads, canPlay, expected)
      in const <(String, bool, bool, bool?, ListPlay)>[
        (
          'offline with nothing downloaded',
          true,
          true,
          false,
          (canPlay: false, offReason: 'Nothing here plays offline.'),
        ),
        (
          'signed out, with nothing downloaded',
          false,
          true,
          false,
          (canPlay: false, offReason: unavailableUntilServerAnswersMessage),
        ),
        (
          'offline and not known yet',
          true,
          true,
          null,
          (canPlay: false, offReason: null),
        ),
        (
          'online for a list without a track',
          false,
          false,
          false,
          (canPlay: false, offReason: null),
        ),
        (
          'offline with a download',
          true,
          true,
          true,
          (canPlay: true, offReason: null),
        ),
      ]) {
    test('Play of a list $name', () {
      final container = testContainer(
        offline: offline,
        overrides: [
          streamsUnavailableNowProvider.overrideWithValue(onlyDownloads),
          canPlayListProvider.overrideWith(
            (ref, list) => list == downloadedLibrary ? canPlay : null,
          ),
        ],
      );
      final play = Provider((ref) => watchPlayOfList(ref, downloadedLibrary));

      expect(container.read(play), expected);
    });
  }
}

void _awaitedPlayTest() {
  test('while it is not known what a list has, Play is on only where every '
      'track can play', () {
    for (final (name, offline, onlyDownloads, isOn) in const [
      ('online', false, false, true),
      ('while the server gives nothing', false, true, false),
      ('offline', true, true, false),
    ]) {
      final container = testContainer(
        offline: offline,
        overrides: [
          streamsUnavailableNowProvider.overrideWithValue(onlyDownloads),
          canPlayListProvider.overrideWith((ref, list) => null),
        ],
      );
      final play = Provider((ref) => watchPlayOfList(ref, downloadedLibrary));

      expect(container.read(play), (
        canPlay: isOn,
        offReason: null,
      ), reason: name);
    }
  });
}
