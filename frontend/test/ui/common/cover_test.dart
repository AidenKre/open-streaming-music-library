import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart' show SemanticsFlag;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/models/cover_size.dart';
import 'package:frontend/providers/cover_art_cache_manager.dart';
import 'package:frontend/ui/common/cover.dart';
import 'package:frontend/ui/common/cover_picture.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/memory_cover_cache.dart';
import '../../helpers/run_async_until.dart';
import '../../helpers/typed_parts.dart';
import '../design/motion_stage.dart' show isInk;
import '../design/print_stage.dart';
import 'cover_stage.dart';

void main() {
  setUpAll(loadAppFonts);

  _lookTests();
  _shapeTests();
  _changeTests();
  _reconnectTests();
  _sizeTests();
  _resizeTests();
}

void _lookTests() {
  for (final shape in CoverShape.values) {
    testWidgets('a ${shape.name} cover shimmers while it loads, then shows its '
        'picture; without one, or after a failure, it has the placeholder', (
      tester,
    ) async {
      final stage = CoverStage(tester);
      final picture = stripes();
      // Wide enough for the words of the placeholder.
      await stage.show([
        for (final id in [1, 2, null]) Cover(id, shape: shape),
      ], size: 120);

      expect(lookOf(tester, coverOf(1)), {CoverLook.shimmer});
      expect(lookOf(tester, coverOf(2)), {CoverLook.shimmer});
      expect(lookOf(tester, coverOf(null)), {CoverLook.placeholder});
      expect(stage.covers.loadedIds, [1, 2]);
      expect(typedIn(tester, coverOf(1)), isEmpty);

      await stage.arrive(1, picture);
      await stage.fail(2);

      expect(lookOf(tester, coverOf(1)), {CoverLook.picture});
      expect(pictureIn(tester, coverOf(1))!.isCloneOf(picture), isTrue);
      expect(lookOf(tester, coverOf(2)), {CoverLook.placeholder});
    });
  }

  testWidgets('the placeholder looks the same in a square and a round cover, '
      'with no picture and after a failure', (tester) async {
    final stage = CoverStage(tester);
    const box = Rect.fromLTWH(10, 10, 140, 140);
    Future<Uint8List> drawn(Widget part) async {
      await stage.show([part], size: 120);
      if (part case Cover(:final coverArtId?)) await stage.fail(coverArtId);
      return (await stagePixels(tester)).bytesIn(box);
    }

    final placeholder = await drawn(const CoverPlaceholder(seed: 3));
    for (final (index, shape) in CoverShape.values.indexed) {
      for (final id in [null, index + 1]) {
        final cover = await drawn(Cover(id, shape: shape, seed: 3));
        expect(
          listEquals(cover, placeholder),
          isTrue,
          reason: '${shape.name}, id $id',
        );
      }
    }
    final neighbour = await drawn(const Cover(null, seed: 4));
    expect(listEquals(neighbour, placeholder), isFalse);
  });

  testWidgets('a screen reader hears nothing of a cover, whatever it shows', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    final stage = CoverStage(tester);
    await stage.show(const [Cover(1), Cover(2), Cover(null)], size: 120);
    await stage.arrive(1, stripes());

    for (final id in [1, 2, null]) {
      expect(coverOf(id), findsOne);
    }
    expect(find.semantics.byFlag(SemanticsFlag.isImage), findsNothing);
    expect(spokenLabels(tester).where((label) => label.isNotEmpty), isEmpty);
    semantics.dispose();
  });
}

/// The app's own cache, with the small thumbnail of cover 1 in it: [picture] as
/// a file.
Future<CoverArtCacheManager> _cacheOf(ui.Image picture) async {
  final disk = MemoryCoverCache().cache;
  final file = await picture.toByteData(format: ui.ImageByteFormat.png);
  await disk.putFile(
    'http://s/cover_art/1?size=128',
    file!.buffer.asUint8List(),
  );
  return CoverArtCacheManager(
    api: testApiClient(
      'http://s',
      MockClient((_) async => http.Response('', 404)),
    ),
    cache: disk,
  );
}

void _shapeTests() {
  const box = Rect.fromLTWH(20, 20, 60, 60);
  // Outside a circle in the box, and inside the box.
  final corners = [
    for (final corner in const [
      Alignment.topLeft,
      Alignment.topRight,
      Alignment.bottomLeft,
      Alignment.bottomRight,
    ])
      corner.inscribe(const Size(7, 7), box),
  ];

  testWidgets('a picture fills the box of a square cover and the circle of a '
      'round one; what sticks out of a wide one is cut off', (tester) async {
    // Its middle third is as wide as it is high.
    final wide = stripes(const Size(360, 120));
    // All that the cache waits for runs in real time.
    final cache = await tester.runAsync(() => _cacheOf(wide));
    final stage = CoverStage(tester, realCache: cache);
    for (final shape in CoverShape.values) {
      await tester.runAsync(() async {
        await stage.show([Cover(1, shape: shape)]);
        final loading = find.byType(Image);
        await precacheImage(
          tester.widget<Image>(loading).image,
          tester.element(loading),
        );
      });
      await tester.pump();
      final decoded = pictureIn(tester)!;
      expect((decoded.width, decoded.height), (192, 64), reason: shape.name);

      final pixels = await stagePixels(tester);
      const green = Color(0xFF00FF00);
      expect(pixels.coloursIn(box.deflate(10)), {green}, reason: shape.name);
      for (final side in [box.centerLeft, box.centerRight]) {
        final within = Offset.lerp(side, box.center, 0.1)!;
        expect(
          pixels.coloursIn(Rect.fromCircle(center: within, radius: 1)),
          {green},
          reason: '${shape.name}, $side',
        );
      }
      for (final corner in corners) {
        expect(
          pixels.coloursIn(corner).any(isInk),
          shape == CoverShape.square,
          reason: '${shape.name}, $corner',
        );
      }
    }
  });

  testWidgets('the shimmer of a round cover stays in its circle, and that of a '
      'square one does not', (tester) async {
    final stage = CoverStage(tester);
    for (final (index, shape) in CoverShape.values.indexed) {
      await stage.show([Cover(index + 1, shape: shape)]);

      final pixels = await stagePixels(tester);
      expect(pixels.coloursIn(box.deflate(10)).any(isInk), isTrue);
      expect(
        corners.any((corner) => pixels.coloursIn(corner).any(isInk)),
        shape == CoverShape.square,
        reason: shape.name,
      );
    }
  });

  testWidgets('neighbours that load are typed with other characters', (
    tester,
  ) async {
    final stage = CoverStage(tester);
    await stage.show(const [Cover(1), Cover(2, seed: 1)]);

    final pixels = await stagePixels(tester);
    final first = pixels.bytesIn(box);
    final second = pixels.bytesIn(box.translate(80, 0));
    expect(listEquals(first, second), isFalse);
  });
}

void _changeTests() {
  testWidgets('a cover that gets another id while it loads never shows the old '
      'picture', (tester) async {
    final stage = CoverStage(tester);
    final (first, second) = (stripes(), stripes());

    await stage.show(const [Cover(1)]);
    await stage.show(const [Cover(2)]);
    expect(lookOf(tester), {CoverLook.shimmer});

    await stage.arrive(1, first);
    expect(lookOf(tester), {CoverLook.shimmer});

    await stage.arrive(2, second);
    expect(lookOf(tester), {CoverLook.picture});
    expect(pictureIn(tester)!.isCloneOf(second), isTrue);
  });

  testWidgets('a cover whose old load fails after a change of its id goes on '
      'loading the new one', (tester) async {
    final stage = CoverStage(tester);
    await stage.show(const [Cover(1)]);
    await stage.show(const [Cover(2)]);

    await stage.fail(1);
    // The cover does not listen for it any more, so Flutter reports it.
    expect(tester.takeException(), isStateError);
    expect(lookOf(tester), {CoverLook.shimmer});

    // Not taken for one that failed.
    await stage.reconnect();
    expect(stage.covers.loadedIds, [1, 2]);
  });

  testWidgets('a cover with another id shimmers at once, whatever it showed '
      'before, and has the placeholder at once when it has none', (
    tester,
  ) async {
    final stage = CoverStage(tester);
    final picture = stripes();

    await stage.show(const [Cover(1)]);
    await stage.arrive(1, picture);
    await stage.show(const [Cover(2)]);
    expect(lookOf(tester), {CoverLook.shimmer}, reason: 'after a picture');

    await stage.fail(2);
    await stage.show(const [Cover(3)]);
    expect(lookOf(tester), {CoverLook.shimmer}, reason: 'after a failure');

    await stage.show(const [Cover(null)]);
    expect(lookOf(tester), {CoverLook.placeholder});
    await stage.arrive(3, picture);
    expect(lookOf(tester), {CoverLook.placeholder}, reason: 'too late');

    await stage.show(const [Cover(4)]);
    expect(lookOf(tester), {CoverLook.shimmer}, reason: 'after none');
  });

  testWidgets('a cover that failed shimmers when its size changes, and once '
      'its picture is there a returning connection leaves it', (tester) async {
    final stage = CoverStage(tester);
    final picture = stripes();
    await stage.show(const [Cover(1)], size: 120);
    await stage.fail(1);
    expect(lookOf(tester), {CoverLook.placeholder});

    await stage.show(const [Cover(1)], size: 130);
    expect(lookOf(tester), {CoverLook.shimmer});
    await stage.arrive(1, picture);
    expect(lookOf(tester), {CoverLook.picture});

    await stage.reconnect();
    expect([for (final load in stage.covers.loads) load.width], [128, 144]);
    expect(pictureIn(tester)!.isCloneOf(picture), isTrue);
  });
}

void _reconnectTests() {
  testWidgets('when the connection returns, a cover that failed loads again, '
      'each time once, and no other does', (tester) async {
    final stage = CoverStage(tester);
    final picture = stripes();
    await stage.show(const [Cover(1), Cover(2), Cover(3), Cover(null)]);
    await stage.arrive(1, picture);
    await stage.fail(3);
    expect(stage.covers.loadedIds, [1, 2, 3]);

    await stage.reconnect();
    expect(stage.covers.loadedIds, [1, 2, 3, 3]);
    expect(lookOf(tester, coverOf(1)), {CoverLook.picture});
    expect(lookOf(tester, coverOf(3)), {CoverLook.shimmer});

    // Its second load is still open, and fails after this return.
    await stage.reconnect();
    expect(stage.covers.loadedIds, [1, 2, 3, 3]);
    await stage.fail(3);
    // The failure is drawn first.
    await tester.pump();
    expect(stage.covers.loadedIds, [1, 2, 3, 3, 3]);
    expect(lookOf(tester, coverOf(3)), {CoverLook.shimmer});

    await stage.fail(3);
    // A load that followed the failure would begin with this frame.
    await tester.pump();
    expect(stage.covers.loadedIds, [1, 2, 3, 3, 3]);
    expect(lookOf(tester, coverOf(3)), {CoverLook.placeholder});
    await stage.reconnect();
    expect(stage.covers.loadedIds, [1, 2, 3, 3, 3, 3]);

    await stage.arrive(3, picture);
    expect(lookOf(tester, coverOf(3)), {CoverLook.picture});
    await stage.reconnect();
    expect(stage.covers.loadedIds, [1, 2, 3, 3, 3, 3]);
  });

  testWidgets('a cover that fails after the connection returned waits for the '
      'next return, also when it is built again', (tester) async {
    final stage = CoverStage(tester);
    await stage.show(const [Cover(1)]);
    await stage.arrive(1, stripes());
    await stage.reconnect();

    await stage.show(const [Cover(2)]);
    await stage.fail(2);
    await stage.show(const [Cover(2, seed: 1)]);
    expect(stage.covers.loadedIds, [1, 2]);
    expect(lookOf(tester), {CoverLook.placeholder});

    await stage.reconnect();
    expect(stage.covers.loadedIds, [1, 2, 2]);
  });
}

void _sizeTests() {
  // Drawn width, pixels to a logical one, thumbnail, decoded width.
  for (final (width, ratio, size, decoded) in [
    (64.0, 2.0, CoverSize.small, 128),
    (65.0, 2.0, CoverSize.large, 144),
    (128.0, 1.0, CoverSize.small, 128),
    (40.0, 3.0, CoverSize.small, 128),
    (43.0, 3.0, CoverSize.large, 144),
    (513.0, 1.0, CoverSize.large, 576),
    (682.0, 3.0, null, 2048),
    (800.0, 3.0, null, 2048),
  ]) {
    final source = size == null ? 'original' : '${size.name} thumbnail';
    testWidgets('a cover $width wide with $ratio pixels to one loads the '
        '$source and decodes $decoded pixels', (tester) async {
      final stage = CoverStage(tester, pixelRatio: ratio);

      await stage.show(const [Cover(7)], size: width);

      expect(stage.covers.loads, [
        (id: 7, size: size, width: decoded, height: decoded),
      ]);
    });
  }

  testWidgets('a plain cover 354 wide with 3 pixels to one loads the original, '
      'its print the large thumbnail', (tester) async {
    final plain = CoverStage(tester, pixelRatio: 3);
    await plain.show(const [Cover(7)], size: 354);
    expect(plain.covers.loads, [
      (id: 7, size: null, width: 1152, height: 1152),
    ]);

    final printed = CoverStage(tester, pixelRatio: 3, style: .asciiFullColor);
    await printed.show(const [Cover(8)], size: 354);
    await runAsyncUntil(
      tester,
      () => printed.covers.loads.isNotEmpty,
      reason: 'the picture for the print to load',
    );
    // Two places of the picture for each of its 100 characters in a row.
    expect(printed.covers.loads, [
      (id: 8, size: CoverSize.large, width: 200, height: 200),
    ]);
  });
}

void _resizeTests() {
  testWidgets('while the width of a cover grows pixel by pixel its picture '
      'stays, and few sizes of it are decoded', (tester) async {
    final stage = CoverStage(tester);
    final (first, second) = (stripes(), stripes());
    await stage.show(const [Cover(1)], size: 176);
    await stage.arrive(1, first);

    for (var width = 177.0; width <= 185; width++) {
      await stage.show(const [Cover(1)], size: width);
      expect(lookOf(tester), {CoverLook.picture}, reason: '$width');
      expect(pictureIn(tester)!.isCloneOf(first), isTrue, reason: '$width');
    }
    expect([for (final load in stage.covers.loads) load.width], [180, 200]);

    await stage.arrive(1, second);
    expect(pictureIn(tester)!.isCloneOf(second), isTrue);
  });

  testWidgets(
    'a cover that fails at a new size has the placeholder, and at the '
    'next one shimmers',
    (tester) async {
      final stage = CoverStage(tester);
      await stage.show(const [Cover(1)], size: 180);
      await stage.arrive(1, stripes());

      await stage.show(const [Cover(1)], size: 200);
      expect(lookOf(tester), {CoverLook.picture});
      await stage.fail(1);
      expect(lookOf(tester), {CoverLook.placeholder});

      await stage.show(const [Cover(1)], size: 228);
      expect(lookOf(tester), {CoverLook.shimmer});
    },
  );

  testWidgets('a picture that is higher than wide is loaded as large as its '
      'height asks for', (tester) async {
    final stage = CoverStage(tester);
    const nothing = SizedBox.shrink();

    await stage.show(const [
      CoverPicture(
        1,
        width: 60,
        height: 180,
        loading: nothing,
        missing: nothing,
      ),
    ]);

    expect(stage.covers.loads, [
      (id: 1, size: CoverSize.large, width: 180, height: 180),
    ]);
  });
}
