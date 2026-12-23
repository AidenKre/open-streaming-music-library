import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:frontend/ui/design/box.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/display.dart';
import 'package:frontend/ui/design/ink_marks.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/page_frame_scope.dart';
import 'package:frontend/ui/design/progress_bar.dart';
import 'package:frontend/ui/design/round_button.dart';
import 'package:frontend/ui/design/sign.dart';
import 'package:frontend/ui/design/slider.dart';
import 'package:frontend/ui/shell/bottom_bar_ground.dart';

import 'app_frame_samples.dart';

// What the approved pages show in the places of a wide frame, at the places
// that they have it.

void _ignore() {}

/// The controls of the player, for a place whose top left corner is at 40 and
/// 738 in a window of 1280 by 800.
class SamplePlayerControls extends StatelessWidget {
  const SamplePlayerControls({super.key, required this.cover});

  final ui.Image cover;

  static const _buttons = [
    (OsmlSign.shuffle, 'Shuffle'),
    (OsmlSign.previous, 'Previous'),
    (OsmlSign.pause, 'Pause'),
    (OsmlSign.next, 'Next'),
    (OsmlSign.repeat, 'Repeat'),
  ];

  @override
  Widget build(BuildContext context) => ClipRect(
    child: Stack(
      children: [
        Positioned(
          left: 2,
          top: 11,
          width: 40,
          height: 40,
          child: RawImage(image: cover, fit: BoxFit.fill),
        ),
        const Positioned(
          left: 56,
          top: 12,
          child: SampleLine('Night Drive', .body, weight: .w600),
        ),
        Positioned(
          left: 167,
          top: 25,
          child: CustomPaint(
            painter: _PlayingBarsPainter(context.osml.color(.firstInk)),
          ),
        ),
        const Positioned(
          left: 56,
          top: 32,
          child: SampleLine('Mira Velde', .body, color: .textMuted),
        ),
        const Positioned(
          left: 252,
          top: 22,
          child: SampleLine('1:48', .body, weight: .w500),
        ),
        Positioned(
          left: 300,
          top: 9,
          width: 262,
          height: 44,
          child: Slider(
            label: 'Position',
            value: 108 / 252,
            valueInWords: (_) => '1:48 of 4:12',
            step: 5 / 252,
            onChanging: (_) {},
            onChanged: (_) {},
            onCancelled: (_) {},
          ),
        ),
        const Positioned(
          left: 576,
          top: 22,
          child: SampleLine('4:12', .body, color: .textMuted),
        ),
        for (final (index, (sign, label)) in _buttons.indexed)
          Positioned(
            left: 628 + 46.0 * index,
            top: 9,
            width: 44,
            height: 44,
            child: RoundButton(
              sign: sign,
              label: label,
              size: .small,
              isOn: sign == .shuffle || sign == .repeat ? true : null,
              onTap: _ignore,
            ),
          ),
      ],
    ),
  );
}

/// Three typed bars that stand on the origin, as high as in the first approved
/// picture.
class _PlayingBarsPainter extends CustomPainter {
  const _PlayingBarsPainter(this.ink);

  final Color ink;

  @override
  void paint(Canvas canvas, Size size) {
    final marks = InkMarks(canvas, weight: FontWeight.w800);
    for (final (bar, characters) in const ["||'", "|||'", "'"].indexed) {
      for (final (index, character) in characters.split('').indexed) {
        marks.strike(character, Offset(bar * 5, index * -4), 10, ink);
      }
    }
    marks.dispose();
  }

  @override
  bool shouldRepaint(_PlayingBarsPainter old) => ink != old.ink;
}

/// The typed cross in the empty place of a cover.
class _CrossPainter extends CustomPainter {
  const _CrossPainter(this.ink);

  final Color ink;

  @override
  void paint(Canvas canvas, Size size) {
    final area = (Offset.zero & size).deflate(9);
    final marks = InkMarks(canvas, weight: FontWeight.w400);
    for (final (character, from, to) in [
      (r'\', area.topLeft, area.bottomRight),
      ('/', area.bottomLeft, area.topRight),
    ]) {
      marks.strikeLine(
        MarkLine(character, gap: 10, size: 11),
        from,
        to,
        ink: ink,
        seed: 1,
      );
    }
    marks.dispose();
  }

  @override
  bool shouldRepaint(_CrossPainter old) => ink != old.ink;
}

/// What stands in the place of the controls while nothing plays.
class SampleIdleControls extends StatelessWidget {
  const SampleIdleControls({super.key});

  @override
  Widget build(BuildContext context) => ClipRect(
    child: Stack(
      children: [
        Positioned(
          left: 2,
          top: 11,
          width: 40,
          height: 40,
          child: Box(
            child: CustomPaint(
              painter: _CrossPainter(context.osml.color(.borderStrong)),
            ),
          ),
        ),
        const Positioned(
          left: 56,
          top: 12,
          child: SampleLine('Nothing playing', .body, weight: .w600),
        ),
        const Positioned(
          left: 56,
          top: 32,
          child: SampleLine(
            'The library is empty: upload or download music first',
            .detail,
            color: .textMuted,
          ),
        ),
        const Positioned(
          left: 520,
          top: 25,
          width: 300,
          child: ProgressBar(label: 'Position', value: 0),
        ),
      ],
    ),
  );
}

/// The button that plays the whole library, or offline what is downloaded.
class SampleShuffleButton extends StatelessWidget {
  const SampleShuffleButton({super.key, this.isOffline = false});

  final bool isOffline;

  @override
  Widget build(BuildContext context) => SizedBox(
    width:
        (isOffline ? 233.4 : 201.2) * MediaQuery.textScalerOf(context).scale(1),
    child: Button(
      label: isOffline ? 'Shuffle downloaded' : 'Shuffle library',
      sign: .shuffle,
      onTap: _ignore,
    ),
  );
}

/// Whether the server is reached, with the number of tracks if it is.
class SampleConnection extends StatelessWidget {
  const SampleConnection({super.key, this.isOffline = false});

  final bool isOffline;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      if (isOffline) ...const [
        Sign(.close, label: 'Attention', ink: .error),
        SizedBox(width: 5),
        SampleLine('offline', .body, color: .error, weight: FontWeight(520)),
      ] else ...const [
        Sign(.done, label: 'Connected', ink: .success),
        SizedBox(width: 5),
        SampleLine('online', .body, color: .success),
        SizedBox(width: 12),
        SampleLine('219 tracks', .body, color: .textMuted),
      ],
    ],
  );
}

/// The paper of the docked queue with its first line.
class SampleDockedQueue extends StatelessWidget {
  const SampleDockedQueue({super.key});

  @override
  Widget build(BuildContext context) => ColoredBox(
    color: context.osml.color(.panelAlt),
    child: const Stack(
      children: [
        Positioned(
          left: 34,
          top: 24,
          child: Display('QUEUE', step: .displayCompact),
        ),
        Positioned(
          right: 40,
          top: 20,
          child: Button(label: 'Hide  >>', kind: .textOnly, onTap: _ignore),
        ),
        Positioned(
          left: 34,
          top: 74,
          child: SampleLine('7 tracks  ·  28 min', .detail, color: .textMuted),
        ),
      ],
    ),
  );
}

/// The bar of a page on which three albums are selected, 74 high.
class SampleWideSelectBar extends StatelessWidget {
  const SampleWideSelectBar({super.key});

  static const _buttons = [
    (492.0, 132.0, 'Play', OsmlSign.play),
    (328.0, 150.0, 'Play next', null),
    (184.0, 130.0, 'Queue', OsmlSign.add),
    (40.0, 130.0, 'Cancel', OsmlSign.close),
  ];

  @override
  Widget build(BuildContext context) => SizedBox(
    height: 74,
    child: Stack(
      children: [
        const Positioned.fill(child: BottomBarGround(child: SizedBox.expand())),
        const Positioned(
          left: 44,
          top: 16,
          child: Sign(.ticked, label: 'Selected', ink: .firstInk),
        ),
        const Positioned(
          left: 84,
          top: 18,
          child: SampleLine('3 selected', .title),
        ),
        const Positioned(
          left: 84,
          top: 41,
          child: SampleLine('Albums  ·  32 tracks', .detail, color: .textMuted),
        ),
        for (final (right, width, label, sign) in _buttons)
          Positioned(
            right: right,
            top: 18,
            width: width,
            height: 44,
            child: Button(
              label: label,
              kind: switch (sign) {
                .close => .quiet,
                .play => .primary,
                _ => .outlined,
              },
              sign: sign,
              onTap: _ignore,
            ),
          ),
      ],
    ),
  );
}

/// The banners of the right column: the first is that of a lost connection.
List<Widget> sampleBanners(int count) => [
  for (final (index, (title, detail)) in const [
    ('Offline', 'Only 70 downloaded tracks play'),
    ('2 uploads need review', 'Their tags are not complete'),
    ('1 edit was not saved', 'It was changed on the server too'),
  ].take(count).indexed)
    SampleBanner(
      key: ValueKey('sample banner $index'),
      title: title,
      detail: detail,
      margin: const EdgeInsets.only(bottom: 6),
    ),
];

/// A page with a [title] and as many covers in a row as its width has room for.
class SampleWidePage extends StatelessWidget {
  const SampleWidePage({
    super.key,
    required this.title,
    required this.cover,
    this.selectBar,
  });

  final String title;
  final ui.Image cover;

  /// What the page puts in the place of the bottom bar.
  final Widget? selectBar;

  @override
  Widget build(BuildContext context) => PageBottomSlot(
    slot: selectBar,
    child: ClipRect(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(40, 14, 40, 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Display(title, step: .display),
            const SizedBox(height: 28),
            Wrap(
              spacing: 16,
              runSpacing: 58,
              children: [
                for (var i = 0; i < 14; i++)
                  SizedBox.square(
                    dimension: 147,
                    child: RawImage(image: cover, fit: BoxFit.fill),
                  ),
              ],
            ),
          ],
        ),
      ),
    ),
  );
}
