import 'dart:io' as io;
import 'dart:typed_data';

import 'package:file/memory.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'app_fonts.dart';
import 'render_capture.dart';

const _folder = '/renders/out';
const _set = {renderDirVariable: _folder};

/// The width and height in a PNG's header.
(int, int) _pngSize(Uint8List bytes) {
  expect(bytes.sublist(0, 8), [137, 80, 78, 71, 13, 10, 26, 10]);
  final data = ByteData.sublistView(bytes);
  return (data.getUint32(16), data.getUint32(20));
}

late MemoryFileSystem _files;

Future<List<String>> capture(
  WidgetTester tester, {
  required WidgetBuilder builder,
  String state = 'ready',
  List<double> widths = const [400, 900],
  List<double> textScales = const [1, 1.3],
  Map<String, String> environment = _set,
  Future<void> Function(WidgetTester)? beforeCapture,
}) => captureRenders(
  tester,
  page: 'album',
  state: state,
  builder: builder,
  widths: widths,
  textScales: textScales,
  beforeCapture: beforeCapture,
  environment: environment,
  fileSystem: _files,
);

Widget page(BuildContext context) => const MaterialApp(
  home: Scaffold(body: Center(child: Text('Album'))),
);

/// Red in its first frame, blue from the next one.
class _TurnsBlue extends StatefulWidget {
  const _TurnsBlue();

  @override
  State<_TurnsBlue> createState() => _TurnsBlueState();
}

class _TurnsBlueState extends State<_TurnsBlue> {
  Color _color = Colors.red;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => setState(() => _color = Colors.blue),
    );
  }

  @override
  Widget build(BuildContext context) => ColoredBox(color: _color);
}

/// The widths of a narrow and a wide string of eight letters, 10 high, in
/// [family]. Without a loaded font each letter is a square.
Future<(double, double)> glyphWidths(
  WidgetTester tester, {
  required Map<String, String> environment,
  String? family,
}) async {
  final style = TextStyle(fontFamily: family, fontSize: 10);
  final narrow = GlobalKey();
  final wide = GlobalKey();
  var widths = (0.0, 0.0);
  await capture(
    tester,
    widths: const [400],
    textScales: const [1],
    environment: environment,
    builder: (context) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        widths = (
          narrow.currentContext!.size!.width,
          wide.currentContext!.size!.width,
        );
      });
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('iiiiiiii', key: narrow, style: style),
          Text('WWWWWWWW', key: wide, style: style),
        ],
      );
    },
  );
  return widths;
}

void main() {
  setUp(() => _files = MemoryFileSystem());

  // Stays first: a loaded font lasts as long as the test process.
  _withoutVariableTests();
  _writtenFileTests();
  _beforeCaptureTests();
  _glyphTests();
}

void _withoutVariableTests() {
  testWidgets('loads no font without the variable', (tester) async {
    final appFamilies = (await tester.runAsync(appFontFiles))!.keys;
    expect(appFamilies, isNotEmpty);

    // Null is the text that names no family.
    for (final family in [null, ...appFamilies]) {
      final (narrow, wide) = await glyphWidths(
        tester,
        environment: const {},
        family: family,
      );

      expect(narrow, moreOrLessEquals(80, epsilon: 0.1), reason: family);
      expect(wide, moreOrLessEquals(80, epsilon: 0.1), reason: family);
    }
  });

  testWidgets('writes no file without the variable', (tester) async {
    final written = await capture(tester, builder: page, environment: const {});

    expect(written, isEmpty);
    expect(_files.directory(_folder).existsSync(), isFalse);
  });

  testWidgets('pumps every width and text scale without the variable', (
    tester,
  ) async {
    final seen = <(double, double)>{};

    await capture(
      tester,
      environment: const {},
      builder: (context) => MaterialApp(
        home: Builder(
          builder: (context) {
            seen.add((
              MediaQuery.sizeOf(context).width,
              MediaQuery.textScalerOf(context).scale(10),
            ));
            return const SizedBox();
          },
        ),
      ),
    );

    expect(seen, {(400.0, 10.0), (400.0, 13.0), (900.0, 10.0), (900.0, 13.0)});
  });
}

void _writtenFileTests() {
  testWidgets('writes one PNG per width and text scale, named by page, '
      'state, width and scale', (tester) async {
    final written = await capture(tester, builder: page);

    const names = [
      '$_folder/album_ready_400w_1.3x',
      '$_folder/album_ready_400w_1x',
      '$_folder/album_ready_900w_1.3x',
      '$_folder/album_ready_900w_1x',
    ];
    final found = _files.directory(_folder).listSync().map((e) => e.path);
    expect(
      found,
      unorderedEquals([
        for (final name in names) ...['$name.png', '$name.json'],
      ]),
    );
    expect(written, unorderedEquals([for (final name in names) '$name.png']));
  });

  testWidgets('each PNG has its width, the height and the pixel ratio', (
    tester,
  ) async {
    await capture(tester, builder: page, textScales: const [1]);

    for (final width in [400, 900]) {
      final file = _files.file('$_folder/album_ready_${width}w_1x.png');
      expect(_pngSize(file.readAsBytesSync()), (width * 2, 844 * 2));
    }
  });

  testWidgets('leaves the view and the text scale at their defaults', (
    tester,
  ) async {
    final size = tester.view.physicalSize;
    final ratio = tester.view.devicePixelRatio;
    final scale = tester.platformDispatcher.textScaleFactor;

    await capture(tester, builder: page);

    expect(tester.view.physicalSize, size);
    expect(tester.view.devicePixelRatio, ratio);
    expect(tester.platformDispatcher.textScaleFactor, scale);
  });

  testWidgets('does not wait for an animation to end', (tester) async {
    final written = await capture(
      tester,
      state: 'loading',
      widths: const [400],
      textScales: const [1],
      builder: (context) => const Center(child: CircularProgressIndicator()),
    );

    expect(written, ['$_folder/album_loading_400w_1x.png']);
  });
}

void _beforeCaptureTests() {
  testWidgets('draws what changed in the step before the capture, at every '
      'width and text scale', (tester) async {
    Future<List<Uint8List>> render(
      String state,
      Widget child, {
      Future<void> Function(WidgetTester)? beforeCapture,
    }) async {
      final written = await capture(
        tester,
        state: state,
        builder: (context) => child,
        beforeCapture: beforeCapture,
      );
      return [for (final path in written) _files.file(path).readAsBytesSync()];
    }

    final blue = await render('blue', const ColoredBox(color: Colors.blue));
    final first = await render('first', const _TurnsBlue());
    final later = await render(
      'later',
      const _TurnsBlue(),
      beforeCapture: (tester) => tester.pump(),
    );

    expect(later, blue);
    for (var i = 0; i < blue.length; i++) {
      expect(first[i], isNot(blue[i]));
    }
  });
}

void _glyphTests() {
  test('the helper imports nothing from the app', () {
    final source = io.File(
      'test/helpers/render_capture.dart',
    ).readAsStringSync();

    expect(source, isNot(contains('package:frontend/')));
    expect(source, isNot(contains('lib/')));
  });

  testWidgets('text with no family renders as glyphs, not boxes', (
    tester,
  ) async {
    final (narrow, wide) = await glyphWidths(tester, environment: _set);

    expect(narrow, greaterThan(0));
    expect(narrow, lessThan(wide / 2));
  });

  testWidgets('icons from the test assets render as glyphs, not boxes', (
    tester,
  ) async {
    Future<Uint8List> render(String state, IconData icon) async {
      final written = await capture(
        tester,
        state: state,
        widths: const [200],
        textScales: const [1],
        builder: (context) => Center(child: Icon(icon, size: 100)),
      );
      return _files.file(written.single).readAsBytesSync();
    }

    final add = await render('add', Icons.add);
    final remove = await render('remove', Icons.remove);

    expect(add, isNot(equals(remove)));
  });
}
