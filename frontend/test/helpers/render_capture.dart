import 'package:file/file.dart';
import 'package:file/local.dart';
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
}) => throw UnimplementedError();

/// Pumps [builder] once for every width in [widths] at every scale in
/// [textScales], each in a new tree [height] logical pixels high, without
/// waiting for animations to end. The builder brings its own theme and
/// background; a `Directionality` is provided. The view and the text scale
/// are back to their defaults on return.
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
  Map<String, String>? environment,
  FileSystem fileSystem = const LocalFileSystem(),
}) => throw UnimplementedError();
