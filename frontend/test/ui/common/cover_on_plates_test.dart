import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/common/cover.dart';
import 'package:frontend/ui/common/item_cover.dart';
import 'package:frontend/ui/design/cover_plates.dart';
import 'package:frontend/ui/design/tokens.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/fake_covers.dart';
import '../../helpers/osml_themes.dart';
import '../../helpers/test_offline.dart';
import '../design/print_stage.dart';
import 'cover_stage.dart';

/// What stands in the place of a cover that is on [CoverPlates].
void main() {
  setUpAll(loadAppFonts);
  _groundTests();
}

const _place = Rect.fromLTWH(90, 80, 236, 236);

Widget _pageWith(OsmlTokens tokens, {int? coverArtId, required bool onPlates}) {
  final cover = ItemCover(tapeInk: null, child: Cover(coverArtId));
  return CoverScope(
    key: UniqueKey(),
    covers: FakeCovers(),
    offline: TestOffline(false),
    child: PrintStage(
      tokens: tokens,
      children: [
        Positioned.fromRect(
          rect: _place,
          child: onPlates
              ? CoverPlates(reach: 0.9, child: cover)
              : ColoredBox(color: _behind, child: cover),
        ),
      ],
    ),
  );
}

const _behind = Color(0xFF00C000);

void _groundTests() {
  for (final (what, id, look) in [
    ('is missing', null, CoverLook.placeholder),
    ('is on its way', 7, CoverLook.shimmer),
  ]) {
    testWidgets('a cover that $what shows no plate inside its frame, and '
        'without plates it shows what is behind it', (tester) async {
      useScreen(tester, size: const Size(420, 420), pixelRatio: 1);
      // The cover is turned a little.
      final inside = _place.deflate(6);
      for (final MapEntry(key: theme, value: tokens) in osmlThemes.entries) {
        await tester.pumpWidget(
          _pageWith(tokens, coverArtId: id, onPlates: true),
        );
        expect(lookOf(tester), {look});
        final pixels = await stagePixels(tester);
        expect(pixels.boundsOf(inside, isMauve), isNull, reason: theme);
        expect(pixels.boundsOf(inside, isBlue), isNull, reason: theme);
        final around = _place.inflate(40);
        expect(pixels.boundsOf(around, isMauve), isNotNull, reason: theme);
        expect(pixels.boundsOf(around, isBlue), isNotNull, reason: theme);

        await tester.pumpWidget(
          _pageWith(tokens, coverArtId: id, onPlates: false),
        );
        final bare = await stagePixels(tester);
        expect(bare.coloursIn(inside), contains(_behind), reason: theme);
      }
    });
  }
}
