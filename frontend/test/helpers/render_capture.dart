import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:file/file.dart';
import 'package:file/local.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

/// The environment variable naming the folder renders are written to.
const renderDirVariable = 'OSML_RENDER_DIR';

/// `<page>_<state>_<width>w_<textScale>x.png`, a whole number without `.0`:
/// `album_ready_390w_1.3x.png`.
String renderFileName({
  required String page,
  required String state,
  required double width,
  required double textScale,
}) => '${page}_${state}_${_number(width)}w_${_number(textScale)}x.png';

String _number(double value) =>
    value == value.roundToDouble() ? value.round().toString() : '$value';

/// Pumps [builder] once for every width in [widths] at every scale in
/// [textScales], each in a new tree [height] logical pixels high, without
/// waiting for animations to end. The builder brings its own theme and
/// background; a `Directionality` is provided. The view and the text scale
/// are back to their defaults on return.
///
/// After each pump, saved or not, [beforeCapture] is awaited. Without it a
/// picture shows the first frame only. Content that arrives later needs the
/// step to pump again, inside `tester.runAsync` first for work such as image
/// decoding that fake time does not advance.
///
/// When [renderDirVariable] in [environment] (by default the process's) is
/// unset or empty, nothing is written and no font is loaded. Otherwise each
/// pump is saved as a PNG, [pixelRatio] pixels per logical pixel, under
/// [renderFileName] in that folder of [fileSystem], which is created if
/// missing. Returns the paths written.
///
/// Before the first saved pump, every family in the test asset bundle's
/// `FontManifest.json` is loaded, and `Roboto` from the Flutter SDK's material
/// fonts (under `FLUTTER_ROOT`), which text with no family of its own uses.
Future<List<String>> captureRenders(
  WidgetTester tester, {
  required String page,
  required String state,
  required WidgetBuilder builder,
  required List<double> widths,
  List<double> textScales = const [1],
  double height = 844,
  double pixelRatio = 2,
  Future<void> Function(WidgetTester tester)? beforeCapture,
  Map<String, String>? environment,
  FileSystem fileSystem = const LocalFileSystem(),
}) async {
  final env = environment ?? Platform.environment;
  final folder = env[renderDirVariable];
  final saving = folder != null && folder.isNotEmpty;
  if (saving) {
    await tester.runAsync(_loadFonts);
    fileSystem.directory(folder).createSync(recursive: true);
  }

  final originalSize = tester.view.physicalSize;
  final originalRatio = tester.view.devicePixelRatio;
  final originalShadows = debugDisableShadows;
  final written = <String>[];
  try {
    tester.view.devicePixelRatio = pixelRatio;
    if (saving) debugDisableShadows = false;
    for (final width in widths) {
      tester.view.physicalSize = Size(width, height) * pixelRatio;
      for (final textScale in textScales) {
        tester.platformDispatcher.textScaleFactorTestValue = textScale;
        final boundary = GlobalKey();
        await tester.pumpWidget(
          KeyedSubtree(
            key: UniqueKey(),
            child: RepaintBoundary(
              key: boundary,
              child: SizedBox.expand(
                child: Directionality(
                  textDirection: TextDirection.ltr,
                  child: DefaultTextStyle(
                    style: TextStyle(fontFamily: saving ? 'Roboto' : null),
                    child: Builder(builder: builder),
                  ),
                ),
              ),
            ),
          ),
        );
        await beforeCapture?.call(tester);
        if (!saving) continue;

        final name = renderFileName(
          page: page,
          state: state,
          width: width,
          textScale: textScale,
        );
        final render =
            boundary.currentContext!.findRenderObject()!
                as RenderRepaintBoundary;
        final bytes = await tester.runAsync(() async {
          final image = await render.toImage(pixelRatio: pixelRatio);
          final data = await image.toByteData(format: ui.ImageByteFormat.png);
          return data!.buffer.asUint8List();
        });
        final path = '$folder/$name';
        fileSystem.file(path).writeAsBytesSync(bytes!);
        written.add(path);
      }
    }
  } finally {
    tester.view.physicalSize = originalSize;
    tester.view.devicePixelRatio = originalRatio;
    debugDisableShadows = originalShadows;
    tester.platformDispatcher.clearTextScaleFactorTestValue();
  }
  return written;
}

Future<void> _loadFonts() async {
  final manifest =
      jsonDecode(await rootBundle.loadString('FontManifest.json'))
          as List<dynamic>;
  for (final entry in manifest) {
    final family = (entry as Map<String, dynamic>)['family'] as String;
    final loader = FontLoader(family);
    for (final font in entry['fonts'] as List<dynamic>) {
      final asset = (font as Map<String, dynamic>)['asset'] as String;
      loader.addFont(rootBundle.load(asset));
    }
    await loader.load();
  }

  final robotoLoader = FontLoader('Roboto');
  for (final face in ['Regular', 'Medium', 'Bold']) {
    final file = const LocalFileSystem().file(
      '${_flutterRoot()}/bin/cache/artifacts/material_fonts/Roboto-$face.ttf',
    );
    robotoLoader.addFont(file.readAsBytes().then(ByteData.sublistView));
  }
  await robotoLoader.load();
}

String _flutterRoot() {
  final root = Platform.environment['FLUTTER_ROOT'];
  if (root == null || root.isEmpty) {
    throw StateError('FLUTTER_ROOT is not set; cannot load Roboto');
  }
  return root;
}
