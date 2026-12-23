import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:frontend/ui/design/box.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/display.dart';
import 'package:frontend/ui/design/ink_marks.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/page_frame_scope.dart';
import 'package:frontend/ui/design/panel_area.dart';
import 'package:frontend/ui/design/round_button.dart';
import 'package:frontend/ui/design/sign.dart';
import 'package:frontend/ui/design/text_scale_cap.dart';
import 'package:frontend/ui/design/tokens.dart';
import 'package:frontend/ui/shell/bottom_bar_ground.dart';

// What the approved pages show in the places of the frame, at the places that
// they have it. The actions of the top bar are on no approved page.

void _ignore() {}

/// One line of text, cut where it does not fit.
class SampleLine extends StatelessWidget {
  const SampleLine(
    this.words,
    this.step, {
    super.key,
    this.color = .text,
    this.weight,
  });

  final String words;
  final OsmlType step;
  final OsmlColor color;

  /// Null for the weight of [step].
  final FontWeight? weight;

  @override
  Widget build(BuildContext context) {
    final osml = context.osml;
    return Text(
      words,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: osml
          .type(step)
          .copyWith(color: osml.color(color), fontWeight: weight),
    );
  }
}

/// How far the track is: typed equals signs up to there, then dashes.
class _TrackLinePainter extends CustomPainter {
  const _TrackLinePainter({required this.playedInk, required this.restInk});

  final Color playedInk;
  final Color restInk;

  static const _played = 108 / 252;

  @override
  void paint(Canvas canvas, Size size) {
    final start = size.centerLeft(Offset.zero);
    final reached = start.translate(size.width * _played, 0);
    InkMarks(canvas, weight: FontWeight.w800)
      ..strikeLine(
        const MarkLine('=', gap: 6, size: 10),
        start,
        reached,
        ink: playedInk,
        seed: 1,
      )
      ..dispose();
    InkMarks(canvas, weight: FontWeight.w500)
      ..strikeLine(
        const MarkLine('-', gap: 6, size: 10),
        reached.translate(6, 0),
        size.centerRight(Offset.zero),
        ink: restInk,
        seed: 1,
      )
      ..dispose();
  }

  @override
  bool shouldRepaint(_TrackLinePainter old) =>
      playedInk != old.playedInk || restInk != old.restInk;
}

/// The mini player, 56 high.
class SampleMiniPlayer extends StatelessWidget {
  const SampleMiniPlayer({super.key, required this.cover});

  final ui.Image cover;

  @override
  Widget build(BuildContext context) {
    final osml = context.osml;
    return Container(
      height: 56,
      color: osml.color(.background),
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Stack(
        children: [
          Positioned(
            left: 0,
            right: 0,
            top: 0,
            height: 6,
            child: CustomPaint(
              painter: _TrackLinePainter(
                playedInk: osml.color(.firstInk),
                restInk: osml.color(.borderStrong),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.only(top: 3),
            child: Row(
              children: [
                SizedBox.square(
                  dimension: 40,
                  child: RawImage(image: cover, fit: BoxFit.fill),
                ),
                const SizedBox(width: 10),
                const Expanded(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SampleLine('Night Drive', .body, weight: .w600),
                      SizedBox(height: 2),
                      SampleLine('Mira Velde', .detail, color: .textMuted),
                    ],
                  ),
                ),
                for (final (sign, label) in const [
                  (OsmlSign.previous, 'Previous'),
                  (OsmlSign.pause, 'Pause'),
                  (OsmlSign.next, 'Next'),
                ])
                  SizedBox.square(
                    dimension: 44,
                    child: RoundButton(
                      sign: sign,
                      label: label,
                      size: .small,
                      onTap: _ignore,
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// The bar of a page on which three albums are selected, 126 high.
class SampleSelectBar extends StatelessWidget {
  const SampleSelectBar({super.key});

  static const _buttons = [
    (Rect.fromLTWH(258, 16, 116, 44), 'Cancel', OsmlSign.close),
    (Rect.fromLTWH(16, 68, 112.7, 44), 'Play', OsmlSign.play),
    (Rect.fromLTWH(138.7, 68, 112.7, 44), 'Play next', null),
    (Rect.fromLTWH(261.3, 68, 112.7, 44), 'Queue', OsmlSign.add),
  ];

  @override
  Widget build(BuildContext context) => Container(
    height: 126,
    color: context.osml.color(.background),
    child: Stack(
      children: [
        const Positioned.fill(
          top: 9,
          child: BottomBarGround(child: SizedBox.expand()),
        ),
        const Positioned(
          left: 18,
          top: 23,
          child: Sign(
            .ticked,
            label: 'Selected',
            size: .regular,
            ink: .firstInk,
          ),
        ),
        const Positioned(
          left: 52,
          top: 19,
          child: SampleLine('3 selected', .body, weight: .w600),
        ),
        const Positioned(
          left: 52,
          top: 37,
          child: SampleLine('Albums', .detail, color: .textMuted),
        ),
        for (final (place, label, sign) in _buttons)
          Positioned.fromRect(
            rect: place,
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

/// A banner, 58 high. Without other words it says that there is no connection.
class SampleBanner extends StatelessWidget {
  const SampleBanner({
    super.key,
    this.title = 'Offline',
    this.detail = 'Only 70 downloaded tracks can play',
    this.margin = const EdgeInsets.symmetric(horizontal: 10),
  });

  final String title;
  final String detail;
  final EdgeInsets margin;

  @override
  Widget build(BuildContext context) {
    final osml = context.osml;
    return Container(
      color: osml.color(.background),
      padding: margin,
      child: ColoredBox(
        color: osml.color(.panel),
        child: Stack(
          children: [
            Container(
              constraints: const BoxConstraints(minHeight: 58),
              padding: const EdgeInsets.fromLTRB(44, 9, 50, 6),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SampleLine(title, .body, weight: .w600),
                  const SizedBox(height: 2),
                  SampleLine(detail, .detail, color: .textMuted),
                ],
              ),
            ),
            Positioned(
              left: 0,
              top: 0,
              bottom: 0,
              width: 6,
              child: ColoredBox(color: osml.color(.warning)),
            ),
            const Positioned(
              left: 0,
              top: 0,
              bottom: 0,
              width: 48,
              child: Center(
                child: Sign(
                  .close,
                  label: 'Attention',
                  size: .extraLarge,
                  ink: .warning,
                ),
              ),
            ),
            const Positioned(
              right: 6,
              top: 0,
              bottom: 0,
              child: Center(
                child: SizedBox.square(
                  dimension: 44,
                  child: Box(
                    child: Center(
                      child: Sign(
                        .close,
                        label: 'Dismiss',
                        size: .extraSmall,
                        ink: .textMuted,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The bell with three notifications.
class SampleBell extends StatelessWidget {
  const SampleBell({super.key});

  @override
  Widget build(BuildContext context) => const Button(
    label: '3',
    sign: .notifications,
    kind: .primary,
    onTap: _ignore,
  );
}

/// The actions of the top bar above an old page.
const sampleActions = [
  RoundButton(sign: .download, label: 'Downloads', onTap: _ignore),
  RoundButton(sign: .up, label: 'Uploads', onTap: _ignore),
  RoundButton(sign: .settings, label: 'Settings', onTap: _ignore),
];

/// A page with a [title], six covers and, at the right end of its first line,
/// the bell that it is given.
class SampleFramePage extends StatelessWidget {
  const SampleFramePage({
    super.key,
    required this.title,
    required this.cover,
    this.selectBar,
  });

  final String title;
  final ui.Image cover;

  /// What the page puts in the place of the mini player.
  final Widget? selectBar;

  @override
  Widget build(BuildContext context) => PageBottomSlot(
    slot: selectBar,
    child: OsmlTextScaleCap(
      child: ClipRect(
        child: Stack(
          children: [
            Positioned(
              left: 18,
              top: 15,
              child: Display(title, step: .displayCompact),
            ),
            for (final (left, top) in const [
              (18.0, 78.0),
              (200.0, 78.0),
              (18.0, 278.0),
              (200.0, 278.0),
              (18.0, 478.0),
              (200.0, 478.0),
            ])
              Positioned(
                left: left,
                top: top,
                width: 172,
                height: 172,
                child: RawImage(image: cover, fit: BoxFit.fill),
              ),
            if (PageFrameScope.bellOf(context) case final bell?)
              Positioned(right: 16, top: 6, child: bell),
          ],
        ),
      ),
    ),
  );
}

/// A frame around [page], and over it, once it is open, a plain dialog in the
/// [place] of an approved one. The dimmed ground of the dialog ends where the
/// panel area of the frame says.
class SampleDialog extends StatefulWidget {
  const SampleDialog({
    super.key,
    required this.place,
    required this.frameOf,
    required this.page,
  });

  final RelativeRect place;
  final Widget Function(Widget page) frameOf;
  final Widget page;

  @override
  State<SampleDialog> createState() => SampleDialogState();
}

class SampleDialogState extends State<SampleDialog> {
  final _pageKey = GlobalKey();
  PanelArea? _area;

  void open() {
    final area = PageFrameScope.panelAreaOf(_pageKey.currentContext!)
      ..enter(
        blursPage: true,
        coversPlayer: false,
        cancel: () => true,
        remove: () {},
      );
    setState(() => _area = area);
  }

  @override
  Widget build(BuildContext context) {
    final osml = context.osml;
    return Stack(
      fit: StackFit.expand,
      children: [
        widget.frameOf(KeyedSubtree(key: _pageKey, child: widget.page)),
        if (_area case final area?) ...[
          Positioned.fill(
            key: const ValueKey('dimmed'),
            bottom: area.clearHeights.value.bar,
            child: ColoredBox(
              color: osml.color(.background).withValues(alpha: 0.8),
            ),
          ),
          Positioned.fromRelativeRect(
            rect: widget.place,
            child: ColoredBox(color: osml.color(.panelAlt)),
          ),
        ],
      ],
    );
  }
}
