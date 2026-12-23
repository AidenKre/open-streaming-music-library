import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:file/file.dart';
import 'package:file/local.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'app_fonts.dart';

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
/// missing. Returns the paths of the pictures.
///
/// Before the first saved pump the app's fonts are loaded, and `Roboto` from
/// the Flutter SDK's material fonts (under `FLUTTER_ROOT`), which text with no
/// family of its own uses.
///
/// Beside each picture stands a list of the places on it, under the same name
/// with `.json`. Everything is in logical pixels of the picture, a rectangle
/// as `[left, top, width, height]`:
///
/// - `width` and `height` of the picture;
/// - `targets`, all that can be pressed or dragged and every text field, as
///   `{"name": "button Play", "rect": [...]}`. The name is a kind word and the
///   label a screen reader gets, its lines joined by a space. The kind is the
///   role the target has for a screen reader: `field`, `seek` (a slider),
///   `tab` or `button`, also a disabled one; what can be pressed and has none
///   of these is a `row`. What only scrolls is no target;
/// - `covers`, the rectangles of the pictures ([RawImage]);
/// - `texts`, every laid out line of text, typed text too, as
///   `{"text": "Night", "rect": [...]}` with the rectangle of its letters,
///   without the space a line breaks at. An ellipsis is in the rectangle but
///   not in the text.
///
/// What is out of sight is left out: scrolled away, or on a hidden tab. What
/// the edge of the screen or of a scroll view cuts has its whole rectangle.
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
                    style: TextStyle(fontFamily: saving ? _plainFamily : null),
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
        final path = '$folder/$name';
        final file = fileSystem.file(path);
        await _write(tester, boundary.currentContext!, file, pixelRatio);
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

/// Writes the picture of the boundary at [context], and the list of its places
/// beside it.
Future<void> _write(
  WidgetTester tester,
  BuildContext context,
  File picture,
  double pixelRatio,
) async {
  final render = context.findRenderObject()! as RenderRepaintBoundary;
  final bytes = await tester.runAsync(() async {
    final image = await render.toImage(pixelRatio: pixelRatio);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    return data!.buffer.asUint8List();
  });
  picture.writeAsBytesSync(bytes!);
  picture.fileSystem
      .file(p.setExtension(picture.path, '.json'))
      .writeAsStringSync(jsonEncode(placesOn(context)));
}

/// The family of text that names none.
///
/// A loaded font stays for the tests that run later in the same process, and
/// the old pages lay out their text in `Roboto` once it is there. So it has
/// that name only in a process that is asked for pictures.
final _plainFamily = (Platform.environment[renderDirVariable] ?? '').isEmpty
    ? 'Roboto of a test'
    : 'Roboto';

Future<void> _loadFonts() async {
  await loadAppFonts();

  final robotoLoader = FontLoader(_plainFamily);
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

/// What stands on [picture], a laid out part of the tree, in the form
/// [captureRenders] describes.
Map<String, Object> placesOn(BuildContext picture) {
  final ground = picture.findRenderObject()! as RenderBox;
  final targets = <Object>[];
  final covers = <Object>[];
  final texts = <Object>[];

  void addLines(RenderObject object, String text, _BoxesOf boxesOf) {
    for (final line in _linesOf(text, boxesOf)) {
      final rect = _placeOf(line.letters, object, ground);
      if (rect != null) texts.add({'text': line.text, 'rect': rect});
    }
  }

  final elements = collectAllElementsFrom(
    picture as Element,
    skipOffstage: true,
  );
  for (final element in elements.whereType<RenderObjectElement>()) {
    if (!Visibility.of(element)) continue;
    final object = element.renderObject;
    final target = _targetNameOf(object);
    if (target != null) {
      final rect = _placeOf(object.semanticBounds, object, ground);
      if (rect != null) targets.add({'name': target, 'rect': rect});
    }
    switch (object) {
      case RenderImage():
        final rect = _placeOf(object.paintBounds, object, ground);
        if (rect != null) covers.add(rect);
      case RenderParagraph():
        final text = object.text.toPlainText(includeSemanticsLabels: false);
        addLines(object, text, object.getBoxesForSelection);
      case RenderEditable():
        addLines(object, object.plainText, object.getBoxesForSelection);
    }
  }
  return {
    'width': ground.size.width,
    'height': ground.size.height,
    'targets': targets,
    'covers': covers,
    'texts': texts,
  };
}

/// Where [part] of [object] stands on [ground], as `[left, top, width,
/// height]` to a tenth of a pixel; null when nothing of it is in sight.
List<double>? _placeOf(Rect part, RenderObject object, RenderBox ground) {
  var inSight = part;
  for (var child = object; child != ground; child = child.parent!) {
    final parent = child.parent!;
    if (!parent.paintsChild(child)) return null;
    final transform = Matrix4.identity();
    parent.applyPaintTransform(child, transform);
    inSight = MatrixUtils.transformRect(transform, inSight);
    final clip = parent.describeApproximatePaintClip(child);
    if (clip != null) inSight = inSight.intersect(clip);
    if (inSight.isEmpty) return null;
  }
  if (inSight.intersect(ground.paintBounds).isEmpty) return null;

  final whole = MatrixUtils.transformRect(object.getTransformTo(ground), part);
  return [
    for (final side in [whole.left, whole.top, whole.width, whole.height])
      (side * 10).round() / 10,
  ];
}

/// The kind word and the label of the target [object] is for a screen reader,
/// null when it is none.
String? _targetNameOf(RenderObject object) {
  final node = object.debugSemantics;
  if (node == null || !node.attached || node.isMergedIntoParent) return null;
  final data = node.getSemanticsData();
  final kind = _kindOf(data);
  if (kind == null) return null;
  return '$kind ${data.label.replaceAll('\n', ' ')}'.trimRight();
}

String? _kindOf(SemanticsData data) {
  final flags = data.flagsCollection;
  if (flags.isTextField) return 'field';
  if (flags.isSlider) return 'seek';
  if (data.role == SemanticsRole.tab) return 'tab';
  if (flags.isButton) return 'button';
  const presses = [
    SemanticsAction.tap,
    SemanticsAction.longPress,
    SemanticsAction.increase,
    SemanticsAction.decrease,
  ];
  return presses.any(data.hasAction) ? 'row' : null;
}

/// The boxes a render object laid out for a part of its text.
typedef _BoxesOf = List<TextBox> Function(TextSelection selection);

/// The laid out lines of [text]. Neither render object says where its lines
/// break, so a letter left of the end of the one before it begins a line.
Iterable<({String text, Rect letters})> _linesOf(
  String text,
  _BoxesOf boxesOf,
) sync* {
  var line = '';
  Rect? letters;
  for (final (:character, :box) in _lettersOf(text, boxesOf)) {
    final wraps =
        box != null && letters != null && box.left < letters.right - 0.5;
    if (wraps || character.endsWith('\n')) {
      if (letters != null) yield (text: line.trim(), letters: letters);
      line = '';
      letters = null;
    }
    line += character;
    if (box != null) letters = letters?.expandToInclude(box) ?? box;
  }
  if (letters != null) yield (text: line.trim(), letters: letters);
}

/// Each character of [text] and where its letter stands, null for a space. One
/// that an ellipsis or a limit of lines cuts off is left out.
Iterable<({String character, Rect? box})> _lettersOf(
  String text,
  _BoxesOf boxesOf,
) sync* {
  var end = 0;
  for (final character in text.characters) {
    final start = end;
    end += character.length;
    if (character.trim().isEmpty) {
      yield (character: character, box: null);
      continue;
    }
    final box = boxesOf(
      TextSelection(baseOffset: start, extentOffset: end),
    ).firstOrNull?.toRect();
    if (box != null) yield (character: character, box: box);
  }
}
