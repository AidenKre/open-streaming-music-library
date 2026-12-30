import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/scenarios/fakes/sample_library.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/display.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/motion.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/page_frame_scope.dart';
import 'package:frontend/ui/design/round_button.dart';
import 'package:frontend/ui/design/sign.dart';
import 'package:frontend/ui/design/switch.dart';
import 'package:frontend/ui/design/text_scale_cap.dart';

import '../../helpers/activity_fakes.dart' show testValue;
import '../../helpers/osml_app.dart';
import '../../helpers/page_smoke.dart';
import '../../helpers/pressables.dart' show testFocusNode;
import '../../helpers/sample_bell.dart';
import '../../helpers/typed_parts.dart' show setTextScale;

typedef _State = ({String name, LoadStatus status});

/// The states of a page by name: one of each kind, a second empty one and a
/// second ready one.
const _states = <String, LoadStatus>{
  'loading': LoadingStatus(),
  'empty': EmptyStatus(),
  'empty offline': EmptyStatus(message: 'Nothing is downloaded.'),
  'failed': ErrorStatus(message: "Couldn't load it.", canRetry: true),
  'ready': ReadyStatus(),
  'selecting': ReadyStatus(),
};

final _shownState = testValue<_State>((name: '', status: const ReadyStatus()));

/// What a page finds around it when it is built: the name of its state, the
/// width it is given, the size of the system's text in percent and whether it
/// is laid out as wide.
typedef _Place = ({String state, double width, int text, bool isWide});

typedef _Draw = Widget Function(BuildContext context, _Place place);

/// A page that shows what [draw] makes of the place it is in.
class _Page extends ConsumerWidget {
  const _Page(this.draw, {this.slot});

  final _Draw draw;
  final Widget? slot;

  @override
  Widget build(BuildContext context, WidgetRef ref) => PageBottomSlot(
    slot: slot,
    child: OsmlLayoutBuilder(
      builder: (_, layout) => LayoutBuilder(
        builder: (context, room) => draw(context, (
          state: ref.read(_shownState).name,
          width: room.maxWidth,
          text: (MediaQuery.textScalerOf(context).scale(1) * 100).round(),
          isWide: layout.atLeast(.wide),
        )),
      ),
    ),
  );
}

LoadStatus _statusOf(_State state) => state.status;

/// Runs the smoke check on a page that shows what [draw] makes.
Future<void> _smoke(
  WidgetTester tester,
  _Draw draw, {
  Widget? slot,
  Map<String, LoadStatus> states = _states,
  LoadStatus Function(_State state)? statusOf = _statusOf,
}) => smokePage<_State>(
  tester,
  page: _Page(draw, slot: slot),
  states: {
    for (final MapEntry(key: name, value: status) in states.entries)
      name: (name: name, status: status),
  },
  statusOf: statusOf,
  overridesFor: (state) => [_shownState.overrideWithBuild((_, _) => state)],
  moreWidths: const [600],
);

/// Throws a [TestFailure] with each of [words] in its message.
Matcher _failsNaming(List<String> words) => throwsA(
  isA<TestFailure>().having(
    (failure) => failure.message,
    'message',
    allOf([for (final word in words) contains(word)]),
  ),
);

/// Draws [wrong] in the state [state] at [width] with the text at [text]
/// percent, and nothing anywhere else.
_Draw _onlyAt(
  String state,
  int width,
  int text,
  Widget Function(_Place place) wrong,
) =>
    (_, place) =>
        (place.state, place.width, place.text) ==
            (state, width.toDouble(), text)
        ? wrong(place)
        : const SizedBox();

void main() {
  _placeTests();
  _drawingTests();
  _signTests();
  _textSizeTests();
  _stateTests();
  _afterwardsTests();
}

/// What was seen of a page while it was looked at.
class _Seen {
  final places = <_Place>{};
  final placesWithBell = <_Place>{};

  /// The sizes of the bell, by the size of the system's text in percent.
  final bellSizes = <int, Set<Size>>{};

  /// Whether the slot stood below the page and inside the window, each time.
  final slotsBelow = <bool>{};
  final motions = <bool>{};

  /// The width of an 'M' as a part of the size of its type. In the font of a
  /// test, which has a square for every letter, it is 1.
  final letterWidths = <double>{};

  final _bell = GlobalKey();
  final _slot = GlobalKey();

  late final Widget slot = SizedBox(
    key: _slot,
    height: 56,
    child: const Sign(.done, label: 'Done'),
  );

  Widget draw(BuildContext context, _Place place) {
    places.add(place);
    motions.add(OsmlMotion.allowedOf(context));
    _measureLetter(context);
    final bell = PageFrameScope.bellOf(context);
    if (bell != null) placesWithBell.add(place);
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => _measure(context, place),
    );
    return SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (bell != null) KeyedSubtree(key: _bell, child: bell),
          ..._goodParts,
        ],
      ),
    );
  }

  void _measureLetter(BuildContext context) {
    final style = context.osml.type(.body);
    final letter = TextPainter(
      text: TextSpan(text: 'M', style: style),
      textDirection: TextDirection.ltr,
    )..layout();
    letterWidths.add(letter.width / style.fontSize!);
    letter.dispose();
  }

  void _measure(BuildContext context, _Place place) {
    if (!context.mounted) return;
    final page = _rectOf(context);
    final slot = _slot.currentContext;
    slotsBelow.add(
      slot != null &&
          _rectOf(slot).top >= page.bottom - 0.1 &&
          _rectOf(slot).bottom <= MediaQuery.sizeOf(slot).height + 0.1,
    );
    final bell = _bell.currentContext;
    if (bell != null) (bellSizes[place.text] ??= {}).add(bell.size!);
  }
}

Rect _rectOf(BuildContext context) {
  final box = context.findRenderObject()! as RenderBox;
  return box.localToGlobal(Offset.zero) & box.size;
}

/// All that a page may have. The last sign has no words of its own, but the
/// button that it stands in has some.
final _goodParts = [
  Display(sampleLibrary.albums.first.name!, step: .displayCompact),
  Button(label: 'Play', sign: .play, onTap: () {}),
  RoundButton(sign: .next, label: 'Next', onTap: () {}),
  Switch(label: 'Rediscover', isOn: true, onChanged: (_) {}),
  const OsmlTextScaleCap(child: Text('11 tracks')),
  Semantics(
    button: true,
    label: 'Shuffle',
    excludeSemantics: true,
    child: const Sign(.shuffle, label: ' '),
  ),
];

void _placeTests() {
  testWidgets('a page is looked at in each state, in every width and size of '
      'text, in the fonts of the app and as in its frame', (tester) async {
    final seen = _Seen();
    final withoutSize = <String>[];

    await _smoke(tester, (context, place) {
      if (place.width > 0) return seen.draw(context, place);
      withoutSize.add(place.state);
      return const SizedBox();
    }, slot: seen.slot);

    expect(withoutSize.toSet(), _states.keys.toSet());

    const widths = [
      (390.0, false),
      (430.0, false),
      (600.0, false),
      (760.0, true),
      (840.0, true),
      (1280.0, true),
    ];
    Set<_Place> placesIn(List<(double, bool)> widths) => {
      for (final state in _states.keys)
        for (final (width, isWide) in widths)
          for (final text in [100, 130, 200])
            (state: state, width: width, text: text, isWide: isWide),
    };
    expect(seen.places, placesIn(widths));
    expect(
      seen.placesWithBell,
      placesIn([
        for (final width in widths)
          if (!width.$2) width,
      ]),
    );
    final bell = seen.bellSizes[100]!.single;
    expect(bell.height, greaterThanOrEqualTo(44));
    expect(bell.width, inInclusiveRange(44, 64));
    expect(seen.bellSizes, {
      for (final text in [100, 130, 200])
        text: {await _sharedBellSize(tester, text)},
    });
    expect(seen.slotsBelow, {true});
    expect(seen.motions, {false});
    expect(seen.letterWidths, everyElement(lessThan(0.8)));
  });
}

/// The size of the bell that all samples share, with the text of the system at
/// [text] percent.
Future<Size> _sharedBellSize(WidgetTester tester, int text) async {
  setTextScale(tester, text / 100);
  await tester.pumpWidget(
    osmlApp(.dark, const Center(child: SampleBell(count: 3))),
  );
  return tester.getSize(find.byType(SampleBell));
}

void _drawingTests() {
  for (final (state, width, text) in [
    ('empty', 390, 100),
    ('selecting', 600, 100),
    ('ready', 760, 130),
    ('failed', 1280, 130),
  ]) {
    testWidgets('a page that overflows only when it is $state, $width wide '
        'and has its text at $text% fails', (tester) async {
      await expectLater(
        () => _smoke(
          tester,
          _onlyAt(
            state,
            width,
            text,
            (place) => Row(children: [SizedBox(width: place.width + 1)]),
          ),
        ),
        _failsNaming([state, '$width', '$text%']),
      );
    });
  }

  testWidgets('a page that takes more room than a window without a size has '
      'fails', (tester) async {
    await expectLater(
      () => _smoke(
        tester,
        _onlyAt(
          'selecting',
          0,
          100,
          (place) => SizedBox(width: place.width - 1),
        ),
      ),
      _failsNaming(['selecting', 'without a size', 'negative minimum width']),
    );
  });

  testWidgets('a page that cannot be built fails with the error', (
    tester,
  ) async {
    await expectLater(
      () => _smoke(
        tester,
        _onlyAt('failed', 430, 100, (_) => throw StateError('no cover')),
      ),
      _failsNaming(['failed', '430', '100%', 'no cover']),
    );
  });

  testWidgets('a page that goes wrong only after its first frame fails', (
    tester,
  ) async {
    await expectLater(
      () => _smoke(
        tester,
        _onlyAt(
          'ready',
          390,
          100,
          (place) => _GrowsAfterFirstFrame(room: place.width),
        ),
      ),
      _failsNaming(['ready', '390', '100%']),
    );
  });
}

/// Fits at first, and is one pixel wider than [room] from its second frame on.
class _GrowsAfterFirstFrame extends StatefulWidget {
  const _GrowsAfterFirstFrame({required this.room});

  final double room;

  @override
  State<_GrowsAfterFirstFrame> createState() => _GrowsAfterFirstFrameState();
}

class _GrowsAfterFirstFrameState extends State<_GrowsAfterFirstFrame> {
  bool _hasGrown = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => setState(() => _hasGrown = true),
    );
  }

  @override
  Widget build(BuildContext context) =>
      Row(children: [if (_hasGrown) SizedBox(width: widget.room + 1)]);
}

void _signTests() {
  const blank = Sign(.play, label: ' ');
  final parts = <String, Widget>{
    'a sign with a blank label': blank,
    'a sign in a button, both with a blank label,': Semantics(
      button: true,
      label: ' ',
      child: blank,
    ),
    'a sign with a blank label in a named group': Semantics(
      container: true,
      label: 'Queue',
      child: blank,
    ),
    'a sign with a blank label beside a text': Semantics(
      container: true,
      child: const Row(
        children: [
          OsmlTextScaleCap(child: Text('Night Drive')),
          blank,
        ],
      ),
    ),
  };
  for (final MapEntry(key: name, value: part) in parts.entries) {
    testWidgets('$name fails', (tester) async {
      await expectLater(
        () => _smoke(tester, _onlyAt('ready', 840, 130, (_) => part)),
        _failsNaming(['ready', '840', '130%']),
      );
    });
  }

  testWidgets('a sign without words in the bottom slot fails', (tester) async {
    final bar = SizedBox(
      height: 56,
      child: Consumer(
        builder: (_, ref, _) => Sign(
          .done,
          label: ref.watch(_shownState).name == 'selecting' ? ' ' : 'Done',
        ),
      ),
    );

    await expectLater(
      () => _smoke(tester, (_, _) => const SizedBox(), slot: bar),
      _failsNaming(['selecting']),
    );
  });
}

void _textSizeTests() {
  final parts = <String, Widget Function()>{
    'a text that grows to 200%': () => const Text('Salt and Signal'),
    'a text that does not grow': () =>
        const Text('Salt and Signal', textScaler: TextScaler.noScaling),
    'typed text that grows to 200%': _typedText,
  };
  for (final MapEntry(key: name, value: part) in parts.entries) {
    testWidgets('$name with the text of the system fails', (tester) async {
      final wrong = part();
      // The same text at every size, so that only its own size is wrong.
      Widget draw(BuildContext _, _Place place) =>
          (place.state, place.width) == ('ready', 760.0)
          ? Align(alignment: Alignment.topLeft, child: wrong)
          : const SizedBox();

      await expectLater(
        () => _smoke(tester, draw),
        _failsNaming(['ready', '760', '200%']),
      );
    });
  }
}

Widget _typedText() {
  final text = TextEditingController(text: 'Salt and Signal');
  addTearDown(text.dispose);
  return EditableText(
    controller: text,
    focusNode: testFocusNode(),
    style: const TextStyle(fontSize: 14),
    cursorColor: const Color(0xFFFFFFFF),
    backgroundCursorColor: const Color(0xFF000000),
  );
}

void _stateTests() {
  testWidgets('a kind of status without a state fails before anything is '
      'drawn, and is named', (tester) async {
    const kinds = {
      LoadingStatus: 'LoadingStatus',
      EmptyStatus: 'EmptyStatus',
      ErrorStatus: 'ErrorStatus',
      ReadyStatus: 'ReadyStatus',
    };
    var isDrawn = false;
    for (final MapEntry(key: kind, value: name) in kinds.entries) {
      // At least four are left, as many as there are kinds.
      final others = {
        for (final MapEntry(key: state, value: status) in _states.entries)
          if (status.runtimeType != kind) state: status,
      };
      await expectLater(
        () => _smoke(tester, (_, _) {
          isDrawn = true;
          return const SizedBox();
        }, states: others),
        throwsA(
          isA<TestFailure>().having(
            (failure) => [
              for (final name in kinds.values)
                if (failure.message!.contains(name)) name,
            ],
            'the kinds it names',
            [name],
          ),
        ),
      );
    }
    expect(isDrawn, isFalse);
  });

  testWidgets('a section that has no status is looked at in the states it '
      'has', (tester) async {
    final drawn = <String>{};
    const states = {'closed': ReadyStatus(), 'open': ReadyStatus()};

    await _smoke(
      tester,
      (_, place) {
        drawn.add(place.state);
        return const SizedBox();
      },
      states: states,
      statusOf: null,
    );
    expect(drawn, {'closed', 'open'});

    await expectLater(
      () => _smoke(
        tester,
        _onlyAt('open', 390, 100, (_) => throw StateError('no rows')),
        states: states,
        statusOf: null,
      ),
      _failsNaming(['open', 'no rows']),
    );
  });
}

void _afterwardsTests() {
  testWidgets('the page is gone afterwards, and the window and its text are as '
      'they were, also after a failure', (tester) async {
    tester.view
      ..physicalSize = const Size(1000, 1400)
      ..devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    setTextScale(tester, 1.15);

    void expectAsBefore() {
      expect(find.byType(_Page), findsNothing);
      expect(tester.view.physicalSize, const Size(1000, 1400));
      expect(tester.view.devicePixelRatio, 2);
      expect(tester.platformDispatcher.textScaleFactor, 1.15);
    }

    await _smoke(tester, (_, _) => const SizedBox());
    expectAsBefore();

    await expectLater(
      () => _smoke(
        tester,
        _onlyAt('ready', 840, 130, (_) => throw StateError('no cover')),
      ),
      _failsNaming(['no cover']),
    );
    expectAsBefore();
  });
}
