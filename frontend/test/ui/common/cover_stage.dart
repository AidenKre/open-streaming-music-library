import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/playback/audio_dependencies.dart';
import 'package:frontend/providers/cover_art_cache_manager.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/ui/common/cover.dart';
import 'package:frontend/ui/design/motion.dart';
import 'package:frontend/ui/design/shimmer.dart';

import '../../helpers/fake_covers.dart';
import '../../helpers/test_offline.dart';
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
ui.Image? pictureIn(WidgetTester tester, [Finder? cover]) => tester
    .widgetList<RawImage>(_in(cover, RawImage))
    .map((shown) => shown.image)
    .nonNulls
    .firstOrNull;

bool _isIn(Finder? cover, Type part) => _in(cover, part).evaluate().isNotEmpty;

Finder _in(Finder? cover, Type part) => find.descendant(
  of: cover ?? find.byType(Cover),
  matching: find.byType(part),
);

/// The [Cover] of [id] on the screen.
Finder coverOf(int? id) => find.byWidgetPredicate(
  (widget) => widget is Cover && widget.coverArtId == id,
);

/// What covers find above them in the app: [covers] as their cache, whether the
/// app is [offline], and whether things may move.
class CoverScope extends StatelessWidget {
  const CoverScope({
    super.key,
    required this.covers,
    required this.offline,
    this.motion = false,
    required this.child,
  });

  final CoverArtCacheManager covers;
  final TestOffline offline;
  final bool motion;
  final Widget child;

  @override
  Widget build(BuildContext context) => ProviderScope(
    overrides: [
      coverArtCacheProvider.overrideWithValue(covers),
      offlineModeProvider.overrideWith(() => offline),
    ],
    child: OsmlMotion(allowed: motion, child: child),
  );
}

/// Where the first of the covers that a [CoverStage] shows stands.
const coverCorner = Offset(20, 20);

/// The bare ground of the dark theme with covers on it, in a row, each in a
/// square box. They come from [covers], or from a real cache that is given in
/// their place. The app is online at first.
class CoverStage {
  CoverStage(
    this._tester, {
    double pixelRatio = 1,
    CoverArtCacheManager? realCache,
  }) : _realCache = realCache {
    useScreen(_tester, size: const Size(900, 900), pixelRatio: pixelRatio);
  }

  final WidgetTester _tester;
  final CoverArtCacheManager? _realCache;
  final covers = FakeCovers();
  final _offline = TestOffline(false);

  /// Shows the covers in [row] and draws one frame. Those shown before are
  /// updated.
  Future<void> show(List<Widget> row, {double size = 60}) async {
    await _tester.pumpWidget(
      CoverScope(
        covers: _realCache ?? covers,
        offline: _offline,
        child: PrintStage(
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
