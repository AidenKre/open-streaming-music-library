import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:frontend/ui/design/box.dart';
import 'package:frontend/ui/design/ink_marks.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/rule.dart';
import 'package:frontend/ui/design/sheet.dart';
import 'package:frontend/ui/design/sign.dart';
import 'package:frontend/ui/design/slab.dart';
import 'package:frontend/ui/design/switch.dart';
import 'package:frontend/ui/design/tokens.dart';

import 'panel_content.dart';

/// The question before three tracks are deleted, as a narrow sheet.
Widget deleteQuestion(ui.Image cover) => Sheet(
  name: 'Delete 3 tracks?',
  buttons: const [
    _Button('Cancel', isPrinted: true, width: 177),
    _Button('Delete', ink: .error, width: 177),
  ],
  child: Column(
    children: [
      DeletedTracks(cover),
      const SizedBox(height: 18),
      const _DottedLine(),
    ],
  ),
);

/// The question about a folder to upload.
Widget folderQuestion() => Sheet(
  name: '7 audio files (164 MB) in New Music',
  width: .medium,
  buttons: const [_Button('Cancel'), _Button('Upload', isPrinted: true)],
  child: Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      OsmlLayoutBuilder(
        builder: (_, layout) => _leftOut(
          indent: layout.responsive(compact: 32, medium: 30),
          width: layout.responsive(compact: 280, medium: 425),
        ),
      ),
      const SizedBox(height: 24),
      const Row(
        children: [
          Expanded(child: PanelWords('Import without review', isBold: true)),
          Switch(label: 'Import without review', isOn: false, onChanged: _drop),
        ],
      ),
      const SizedBox(height: 18),
    ],
  ),
);

/// What an upload of a folder leaves out, [indent] from the left and in lines
/// of at most [width].
Widget _leftOut({required double indent, required double width}) => Column(
  crossAxisAlignment: CrossAxisAlignment.start,
  children: [
    PanelRemark(
      OsmlSign.attention,
      "1 folder couldn't be read in full, so not all of its files are "
      'included.',
      signInk: .warning,
      indent: indent,
      signAt: 12,
      width: width,
    ),
    const SizedBox(height: 6),
    Padding(
      padding: EdgeInsets.only(left: indent),
      child: const PanelWords('3 other files ignored', color: .textMuted),
    ),
  ],
);

void _drop(bool _) {}

const _album = [
  'Salt Line',
  'Night Drive',
  'Velvet Notes',
  'Soft Moon',
  'Hollow Road',
  'Second Sky',
  'Amber Garden',
  'Distant Tide',
];

/// The list of [count] downloads that changed on the server, as a wide sheet.
Widget changedDownloads(ui.Image cover, {required int count}) => Sheet(
  name: 'Downloads changed on the server',
  width: .wide,
  buttons: const [
    _Button('Dismiss all'),
    _Button('Re-download all', isPrinted: true),
  ],
  child: Column(
    children: [
      for (final (index, title) in _album.take(count).indexed)
        _ChangedDownload(
          cover,
          title: title,
          what: const ['tags', 'audio', 'artwork'][index % 3],
        ),
    ],
  ),
);

/// The review before a deletion, with a field to type into.
Widget deletionReview() => const Sheet(
  name: 'Review deletion',
  width: .medium,
  buttons: [
    _Button('Cancel'),
    _Button('Delete permanently', ink: .error),
  ],
  child: Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      PanelWords(
        'Delete 3 tracks from the server permanently',
        color: .error,
        isBold: true,
      ),
      SizedBox(height: 12),
      PanelWords('·  Salt Line'),
      PanelWords('·  Velvet Notes'),
      PanelWords('·  Hollow Road'),
      SizedBox(height: 12),
      PanelWords(
        'This removes these tracks from the server. Each device removes its '
        'downloads of these tracks when it next syncs.',
        step: .detail,
      ),
      SizedBox(height: 12),
      Box(
        seed: 5,
        child: Padding(
          padding: EdgeInsets.all(12),
          child: PanelWords('Type 3 to confirm', color: .textMuted),
        ),
      ),
      SizedBox(height: 12),
    ],
  ),
);

/// The menu of an album, as a sheet from the bottom.
Widget albumMenu(ui.Image cover) => Sheet(
  name: 'Long Division',
  child: Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Padding(
        padding: const EdgeInsets.only(left: 18),
        child: SizedBox(
          height: 48,
          child: PanelTrack(
            cover,
            coverSize: 48,
            title: 'Long Division',
            lineGap: 1.5,
            detail: 'The Quiet Engines · 2021',
          ),
        ),
      ),
      const Padding(
        padding: EdgeInsets.fromLTRB(16, 0, 18, 0),
        child: SizedBox(height: 14, child: Rule(color: .borderStrong)),
      ),
      const _MenuRow([(OsmlSign.play, 'Play')]),
      const _MenuRow([(OsmlSign.shuffle, 'Shuffle')]),
      const _MenuRow([
        (OsmlSign.queue, '+ Queue'),
        (OsmlSign.playNext, 'Play next'),
      ]),
      const _MenuRow([(OsmlSign.unticked, 'Select')], isChosen: true),
      const _MenuRow([(OsmlSign.download, 'Download')]),
      const _MenuRow([(OsmlSign.close, 'Delete downloads')], ink: .error),
      const _MenuRow([(OsmlSign.artist, 'Go to artist')]),
      const _MenuRow([(OsmlSign.info, 'Get info')]),
      const _MenuRow([(OsmlSign.convert, 'Convert')]),
      const SizedBox(height: 14),
    ],
  ),
);

class _ChangedDownload extends StatelessWidget {
  const _ChangedDownload(this.cover, {required this.title, required this.what});

  final ui.Image cover;
  final String title;
  final String what;

  @override
  Widget build(BuildContext context) {
    final track = PanelTrack(
      cover,
      title: title,
      detail: 'Server changed the $what. Yours: 192 kbps',
    );
    const buttons = [_Button('Re-download'), _Button('Dismiss')];
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: OsmlLayoutBuilder(
        builder: (context, layout) => layout.atLeast(.wide)
            ? Row(
                spacing: 10,
                children: [
                  Expanded(child: track),
                  ...buttons,
                ],
              )
            : Column(
                spacing: 8,
                children: [
                  track,
                  const Row(
                    mainAxisAlignment: MainAxisAlignment.end,
                    spacing: 10,
                    children: buttons,
                  ),
                ],
              ),
      ),
    );
  }
}

/// One line of a menu: boxes side by side, each with a sign and a word.
class _MenuRow extends StatelessWidget {
  const _MenuRow(
    this.actions, {
    this.ink = OsmlColor.firstInk,
    this.isChosen = false,
  });

  final List<(OsmlSign, String)> actions;
  final OsmlColor ink;
  final bool isChosen;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(18, 3, 18, 3),
    child: Row(
      spacing: 6,
      children: [
        for (final (sign, words) in actions)
          Expanded(
            child: Semantics(
              container: true,
              button: true,
              child: Box(
                color: ink == .error ? .error : .borderStrong,
                seed: 70 + words.length,
                child: ColoredBox(
                  color: isChosen
                      ? context.osml.color(.selection)
                      : const Color(0x00000000),
                  child: SizedBox(
                    height: 38,
                    child: Row(
                      children: [
                        const SizedBox(width: 12),
                        SizedBox(
                          width: 34,
                          child: Align(
                            alignment: Alignment.centerLeft,
                            child: Sign(
                              sign,
                              label: sign.name,
                              size: .small,
                              ink: ink,
                            ),
                          ),
                        ),
                        PanelWords(
                          words,
                          color: ink == .error ? .error : .text,
                          isBold: isChosen,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    ),
  );
}

/// A button as the approved pages draw it: printed, or a box.
class _Button extends StatelessWidget {
  const _Button(
    this.label, {
    this.isPrinted = false,
    this.ink = OsmlColor.text,
    this.width,
  });

  final String label;
  final bool isPrinted;
  final OsmlColor ink;

  /// Null for as wide as [label] needs.
  final double? width;

  @override
  Widget build(BuildContext context) {
    final osml = context.osml;
    final style = osml
        .type(.detail)
        .copyWith(fontWeight: FontWeight.w700, letterSpacing: 1.4);
    final words = label.toUpperCase();
    final ground = SizedBox(
      width: width ?? math.max(120, label.length * 9.4 + 44),
      height: 48,
      child: Center(
        child: isPrinted
            ? SlabLabel(words, style: style)
            : Text(words, style: style.copyWith(color: osml.color(ink))),
      ),
    );
    return Semantics(
      container: true,
      button: true,
      label: label,
      excludeSemantics: true,
      child: isPrinted
          ? Slab(child: ground)
          : Box(
              color: ink == .error ? .error : .borderStrong,
              seed: label.length,
              child: ground,
            ),
    );
  }
}

class _DottedLine extends StatelessWidget {
  const _DottedLine();

  @override
  Widget build(BuildContext context) => CustomPaint(
    size: const Size(double.infinity, 14),
    painter: _DotsPainter(context.osml.color(.borderStrong)),
  );
}

class _DotsPainter extends CustomPainter {
  const _DotsPainter(this.ink);

  final Color ink;

  @override
  void paint(Canvas canvas, Size size) =>
      InkMarks(canvas, weight: FontWeight.w600)
        ..strikeLine(
          const MarkLine('.', gap: 6, size: 10),
          Offset.zero,
          size.topRight(Offset.zero),
          ink: ink,
          seed: 1,
        )
        ..dispose();

  @override
  bool shouldRepaint(_DotsPainter oldDelegate) => ink != oldDelegate.ink;
}
