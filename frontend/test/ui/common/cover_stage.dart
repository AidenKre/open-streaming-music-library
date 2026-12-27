import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/playback/audio_dependencies.dart';
import 'package:frontend/providers/cover_art_cache_manager.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/services/allowed_motion.dart';
import 'package:frontend/services/clock.dart';
import 'package:frontend/services/settings_service.dart';
import 'package:frontend/ui/common/cover.dart';
import 'package:frontend/ui/common/cover_printer.dart';
import 'package:frontend/ui/design/motion.dart';
import 'package:frontend/ui/design/shimmer.dart';
import 'package:frontend/ui/design/tokens.dart';

import '../../helpers/fake_covers.dart';
import '../../helpers/held_prints.dart';
import '../../helpers/run_async_until.dart';
import '../../helpers/test_offline.dart';
import '../design/approved_cover_pictures.dart';
import '../design/print_stage.dart';

/// What can stand in the place of a [Cover].
enum CoverLook { picture, shimmer, placeholder }

/// All that stands in the place of [cover].
Set<CoverLook> lookOf(WidgetTester tester, [Finder? cover]) => {
  if (pictureIn(tester, cover) != null) .picture,
  if (_isIn(cover, CoverShimmer)) .shimmer,
  if (_isIn(cover, CoverPlaceholder)) .placeholder,
};

/// The picture that [cover] shows, null when it shows none.
ui.Image? pictureIn(WidgetTester tester, [Finder? cover]) =>
    (cover ?? find.byType(Cover))
        .evaluate()
        .map(_pictureUnder)
        .nonNulls
        .firstOrNull;

ui.Image? _pictureUnder(Element element) {
  if (element.widget case RawImage(:final image?)) return image;
  ui.Image? picture;
  element.debugVisitOnstageChildren(
    (child) => picture ??= _pictureUnder(child),
  );
  return picture;
}

bool _isIn(Finder? cover, Type part) => _in(cover, part).evaluate().isNotEmpty;

Finder _in(Finder? cover, Type part) => find.descendant(
  of: cover ?? find.byType(Cover),
  matching: find.byType(part),
);

/// The [Cover] of [id] on the screen.
Finder coverOf(int? id) => find.byWidgetPredicate(
  (widget) => widget is Cover && widget.coverArtId == id,
);

/// The covers of the approved [albums], each under its number.
Future<FakeCovers> approvedCovers(WidgetTester tester, Set<int> albums) async {
  final pictures = <int, ui.Image>{};
  await tester.runAsync(() async {
    for (final album in albums) {
      pictures[album] = await approvedCoverPicture(album);
    }
  });
  return FakeCovers(ready: pictures);
}

/// Waits until every [Cover] on the screen that has a picture shows it, for as
/// long as further covers get theirs.
Future<void> untilEveryPicture(
  WidgetTester tester, {
  Clock clock = const SystemClock(),
}) {
  ({int there, int missing}) count() {
    var there = 0;
    var missing = 0;
    for (final element in find.byType(Cover).evaluate()) {
      if ((element.widget as Cover).coverArtId == null) continue;
      _pictureUnder(element) != null ? there++ : missing++;
    }
    return (there: there, missing: missing);
  }

  return runAsyncUntil(
    tester,
    () => count().missing == 0,
    reason: 'every cover to have its picture',
    progress: count,
    clock: clock,
  );
}

/// What covers find above them in the app: [covers] as their cache, whether the
/// app is [offline], the [style] they are drawn in, what runs their [prints],
/// and whether things may move and rain may fall.
class CoverScope extends StatelessWidget {
  const CoverScope({
    super.key,
    required this.covers,
    required this.offline,
    this.style = .plain,
    this.prints = printHere,
    this.motion = false,
    this.rains = false,
    required this.child,
  });

  final CoverArtCacheManager covers;
  final TestOffline offline;

  /// Null for the one in the settings.
  final CoverStyle? style;

  final CoverPrintRunner prints;
  final bool motion;
  final bool rains;
  final Widget child;

  @override
  Widget build(BuildContext context) => ProviderScope(
    overrides: [
      coverArtCacheProvider.overrideWithValue(covers),
      offlineModeProvider.overrideWith(() => offline),
      if (style case final style?) coverStyleProvider.overrideWithValue(style),
      coverPrintRunnerProvider.overrideWithValue(prints),
      // Under another scope the outer one's printer and runner would be used.
      coverPrinterProvider.overrideWith((ref) {
        final printer = CoverPrinter(ref.watch(coverPrintRunnerProvider));
        ref.onDispose(printer.dispose);
        return printer;
      }),
      allowedMotionProvider.overrideWithValue(
        AllowedMotion(
          rain: rains,
          animations: motion,
          visualizer: motion,
          reduceMotion: .off,
        ),
      ),
    ],
    child: OsmlMotion(allowed: motion, child: child),
  );
}

/// Where the first of the covers that a [CoverStage] shows stands.
const coverCorner = Offset(20, 20);

/// The bare ground of a theme with covers on it, in a row, each in a square
/// box. They come from [covers], or from a real cache that is given in their
/// place, and are drawn in a style, or as the settings say when that is null.
/// Their [prints] are held. The app is online at first.
class CoverStage {
  CoverStage(
    this._tester, {
    double pixelRatio = 1,
    CoverArtCacheManager? realCache,
    CoverStyle? style = .plain,
    Map<int, ui.Image> ready = const {},
  }) : _realCache = realCache,
       _style = style,
       covers = FakeCovers(ready: ready) {
    useScreen(_tester, size: const Size(900, 900), pixelRatio: pixelRatio);
  }

  final WidgetTester _tester;
  final CoverArtCacheManager? _realCache;
  final CoverStyle? _style;
  final FakeCovers covers;
  final prints = HeldPrints();
  final _offline = TestOffline(false);

  /// Shows the covers in [row] and draws one frame. Those shown before are
  /// updated.
  Future<void> show(
    List<Widget> row, {
    double size = 60,
    OsmlTokens tokens = OsmlTokens.dark,
  }) async {
    await _tester.pumpWidget(
      CoverScope(
        covers: _realCache ?? covers,
        offline: _offline,
        style: _style,
        prints: prints.run,
        child: PrintStage(
          tokens: tokens,
          children: [
            for (final (index, cover) in row.indexed)
              Positioned(
                left: coverCorner.dx + index * (size + 20),
                top: coverCorner.dy,
                width: size,
                height: size,
                child: cover,
              ),
          ],
        ),
      ),
    );
    // As the app does, it keeps the flag alive.
    ProviderScope.containerOf(
      _tester.element(find.byType(PrintStage)),
    ).listen(offlineModeProvider, (_, _) {});
  }

  /// Ends the open loads of cover [id] with [picture] and shows what comes of
  /// it.
  Future<void> arrive(int id, ui.Image picture) {
    covers.arrive(id, picture);
    return _settle();
  }

  /// Ends the open loads of cover [id] with an error and shows what comes of
  /// it.
  Future<void> fail(int id) {
    covers.fail(id);
    return _settle();
  }

  /// Waits until print number [count] has begun.
  Future<void> untilPrinting(int count) => runAsyncUntil(
    _tester,
    () => prints.jobs.length >= count,
    reason: 'print $count to begin',
  );

  /// Waits until [cover] has [look].
  Future<void> untilLook(Finder cover, CoverLook look) => runAsyncUntil(
    _tester,
    () => setEquals(lookOf(_tester, cover), {look}),
    reason: '$cover to have its ${look.name}',
  );

  /// Takes the connection away and brings it back.
  Future<void> reconnect() async {
    _offline.set(true);
    await _tester.pump();
    _offline.set(false);
    await _settle();
  }

  /// The first frame lets the change come through, the second draws it.
  Future<void> _settle() async {
    await _tester.pump();
    await _tester.pump();
  }
}

/// A picture of [size] with a third of its width red, a third green and a third
/// blue, from the left, for as long as the test runs.
ui.Image stripes([Size size = const Size(90, 90)]) {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  final third = Size(size.width / 3, size.height);
  for (final (index, color) in const [
    Color(0xFFFF0000),
    Color(0xFF00FF00),
    Color(0xFF0000FF),
  ].indexed) {
    canvas.drawRect(
      Offset(index * third.width, 0) & third,
      Paint()..color = color,
    );
  }
  final picture = recorder.endRecording();
  final image = picture.toImageSync(size.width.round(), size.height.round());
  picture.dispose();
  addTearDown(image.dispose);
  return image;
}
