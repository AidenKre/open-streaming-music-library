import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/playback/audio_state.dart';
import 'package:frontend/ui/common/cover.dart';
import 'package:frontend/ui/design/round_button.dart';

import '../../../helpers/app_fonts.dart';
import '../../../helpers/painted_parts.dart';
import '../../../helpers/pump_app.dart';
import '../player_harness.dart';
import 'player_stage.dart';

/// What of the player is painted again while it plays.
void main() {
  setUpAll(loadAppFonts);

  _repaintTests();
}

AudioState _playingAt(int seconds) => playingAt(
  Duration(seconds: seconds),
  track: playerTrack(
    'long',
    title: longTitle,
    artist: longArtist,
    length: sampleLength,
  ),
);

/// The cover and the buttons.
List<RenderObject> _keptParts(WidgetTester tester) => [
  ...tester.renderObjectList(find.byType(Cover)),
  ...tester.renderObjectList(find.byType(RoundButton)),
];

void _repaintTests() {
  for (final (width, buttons) in [(390.0, 3), (1280.0, 5)]) {
    testWidgets('at ${width.round()} px neither a title that scrolls nor a '
        'position that moves has the cover or a button painted again', (
      tester,
    ) async {
      final harness = PlayerHarness(playing: _playingAt(108));
      await pumpApp(
        tester,
        const PlayerPlace(),
        surface: Size(width, 800),
        wrap: (place, _) => UncontrolledProviderScope(
          container: harness.container,
          child: playerApp(place, motion: true),
        ),
      );
      await tester.pump();
      // A title rests for 3 seconds before it scrolls.
      await tester.pump(const Duration(milliseconds: 3600));
      final kept = _keptParts(tester);
      expect(kept, hasLength(1 + buttons));

      for (final (what, change) in [
        ('the title', () => tester.pump(const Duration(milliseconds: 100))),
        (
          'the position',
          () {
            harness.player.report(_playingAt(109));
            return tester.pump();
          },
        ),
      ]) {
        final painted = await partsPaintedDuring(change);
        expect(painted, isNotEmpty, reason: what);
        expect(
          painted.where((part) => kept.any((root) => isWithin(part, root))),
          isEmpty,
          reason: what,
        );
      }
    });
  }
}
