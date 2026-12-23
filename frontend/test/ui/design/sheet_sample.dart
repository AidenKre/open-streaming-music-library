import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:frontend/scenarios/fakes/sample_library.dart';
import 'package:frontend/ui/design/box.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/sheet.dart';
import 'package:frontend/ui/design/sign.dart';
import 'package:frontend/ui/design/slab.dart';
import 'package:frontend/ui/design/switch.dart';
import 'package:frontend/ui/design/tokens.dart';

import 'panel_content.dart';

/// The question about a folder to upload.
Widget folderQuestion({SheetWidth width = .medium}) => Sheet(
  name: '7 audio files (164 MB) in New Music',
  width: width,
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

final _album = [
  for (final track in sampleLibrary.tracksOf(sampleLibrary.albums.first))
    track.title!,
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
Widget deletionReview() => Sheet(
  name: 'Review deletion',
  width: .medium,
  buttons: const [
    _Button('Cancel'),
    _Button('Delete permanently', ink: .error),
  ],
  child: Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      const PanelWords(
        'Delete 3 tracks from the server permanently',
        color: .error,
        isBold: true,
      ),
      const SizedBox(height: 12),
      for (final track in sampleLibrary.deleting)
        PanelWords('·  ${track.title}'),
      const SizedBox(height: 12),
      const PanelWords(
        'This removes these tracks from the server. Each device removes its '
        'downloads of these tracks when it next syncs.',
        step: .detail,
      ),
      const SizedBox(height: 12),
      const Box(
        seed: 5,
        child: Padding(
          padding: EdgeInsets.all(12),
          child: PanelWords('Type 3 to confirm', color: .textMuted),
        ),
      ),
      const SizedBox(height: 12),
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

/// A button as the approved pages draw it: printed, or a box.
class _Button extends StatelessWidget {
  const _Button(
    this.label, {
    this.isPrinted = false,
    this.ink = OsmlColor.text,
  });

  final String label;
  final bool isPrinted;
  final OsmlColor ink;

  @override
  Widget build(BuildContext context) {
    final osml = context.osml;
    final style = osml
        .type(.detail)
        .copyWith(fontWeight: FontWeight.w700, letterSpacing: 1.4);
    final words = label.toUpperCase();
    final ground = SizedBox(
      width: math.max(120, label.length * 9.4 + 44),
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
