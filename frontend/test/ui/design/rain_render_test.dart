import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/rain_layer.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/osml_themes.dart';
import '../../helpers/render_capture.dart';
import 'approved_places.dart' show approvedFrameTimes;
import 'covered_page_sample.dart';
import 'rain_sample.dart';
import 'sample_pictures.dart';

const _compact = Size(390, 844);
const _wide = Size(1280, 800);

/// The approved sign-in page, over which it rains. It has no bar for the rain
/// to land on.
const _scenes = <({Size size, SamplePage page})>[
  (size: _compact, page: signInOnCompact),
  (size: _wide, page: signInOnWide),
];

void main() {
  setUpAll(loadAppFonts);

  _renderTests();
}

void _renderTests() {
  for (final MapEntry(key: theme, value: tokens) in osmlThemes.entries) {
    testWidgets('rain behind the words of the sign-in page at both widths, in '
        'the $theme theme', (tester) async {
      final cover = sampleCover();
      for (final (:size, :page) in _scenes) {
        for (final MapEntry(key: name, value: time)
            in approvedFrameTimes.entries) {
          await captureRenders(
            tester,
            page: 'rain_$theme',
            state: 'sign_in_$name',
            widths: [size.width],
            height: size.height,
            textScales: [1, if (time == approvedFrameTimes['t13']) 1.3],
            builder: (_) => page.build(
              tokens,
              cover,
              onGround: RainLayer(
                isFalling: true,
                firstInk: tokens.color(.firstInk),
                secondInk: tokens.color(.secondInk),
                background: tokens.color(.background),
              ),
            ),
            beforeCapture: (tester) => tester.pump(time),
          );
          expect(tester.takeException(), isNull, reason: '${size.width}');
        }
      }
    });
  }
}
