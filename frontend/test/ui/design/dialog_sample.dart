import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/chip.dart';
import 'package:frontend/ui/design/dialog.dart';
import 'package:frontend/ui/design/sign.dart';

import 'panel_content.dart';

void _drop() {}

/// The question before three tracks are deleted. With [times] above 1 it names
/// them over and over.
Widget deleteDialog(ui.Image cover, {int times = 1}) => Dialog(
  name: 'Delete 3 tracks?',
  isDestructive: true,
  buttons: const [
    Button(label: 'Cancel', kind: .primary, onTap: _drop),
    Button(label: 'Delete', kind: .destructive, onTap: _drop),
  ],
  child: Padding(
    padding: const EdgeInsets.only(top: 8),
    child: _DeletedTracks(cover, times: times),
  ),
);

/// What the question before three tracks are deleted says. With [times] above 1
/// it names them over and over.
class _DeletedTracks extends StatelessWidget {
  const _DeletedTracks(this.cover, {required this.times});

  final ui.Image cover;
  final int times;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      for (var time = 0; time < times; time++)
        for (final (title, length) in const [
          ('Salt Line', '3:21'),
          ('Velvet Notes', '2:43'),
          ('Hollow Road', '4:29'),
        ])
          SizedBox(
            height: 46,
            child: PanelTrack(
              cover,
              coverSize: 36,
              gap: 14,
              title: title,
              detail: 'Salt and Signal · $length',
            ),
          ),
      const SizedBox(height: 8),
      const PanelRemark(
        OsmlSign.close,
        'Removed from the server and from every device for good.',
        ink: .error,
        indent: 22,
        signAt: 6,
        width: 250,
      ),
    ],
  );
}

/// The question before the tags of a file on the server are written.
Widget masterFileDialog() => const Dialog(
  name: 'Update the master file on the server?',
  buttons: [
    Button(label: 'Cancel', onTap: _drop),
    Button(label: 'Edit file', kind: .primary, onTap: _drop),
  ],
  child: Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      PanelWords(
        'This permanently rewrites the master audio file’s tags on the backend '
        'server’s disk. If the artist or album changed, the server may move '
        'the file.',
      ),
      SizedBox(height: 14),
      PanelRemark(
        OsmlSign.close,
        'The app cannot undo this.',
        ink: .error,
        indent: 22,
        signAt: 6,
        width: 250,
      ),
      SizedBox(height: 22),
    ],
  ),
);

/// The words line up with the cover, which is 2 pixels inside the margin.
const _besideEdge = EdgeInsets.only(left: 2);

/// The choice of what a track is converted to, the highest dialog of the
/// approved pages.
Widget convertDialog(ui.Image cover) => Dialog(
  name: 'Convert track',
  buttons: const [
    Button(label: 'Cancel', onTap: _drop),
    Button(label: 'Convert', kind: .primary, onTap: _drop),
  ],
  child: Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      _convertedTrack(cover),
      const SizedBox(height: 16),
      ..._choice('FORMAT', const ['AAC', 'MP3', 'ALAC'], chosen: 'MP3'),
      const SizedBox(height: 8),
      const Padding(
        padding: _besideEdge,
        child: PanelWords(
          'FLAC is not listed: it is FLAC now.',
          step: .detail,
          color: .textMuted,
        ),
      ),
      const SizedBox(height: 18),
      ..._choice('BITRATE, KBPS', const [
        '320',
        '256',
        '192',
        '128',
      ], chosen: '320'),
      const SizedBox(height: 16),
      const Padding(
        padding: _besideEdge,
        child: PanelWords('New size: about 12 MB', isBold: true),
      ),
      const SizedBox(height: 16),
      const PanelRemark(
        OsmlSign.close,
        'The master file on the server is replaced by the MP3. This cannot be '
        'undone.',
        ink: .error,
        isBold: true,
        indent: 24,
        signAt: 8,
        width: 330,
      ),
      const Padding(
        padding: EdgeInsets.only(left: 24),
        child: PanelWords(
          'Downloads update when each device syncs.',
          step: .detail,
          color: .textMuted,
        ),
      ),
      const SizedBox(height: 12),
      SizedBox(
        height: 44,
        // The chip has 6 pixels before its tick.
        child: Transform.translate(
          offset: const Offset(-6, 0),
          child: const Chip(
            label: 'I understand',
            isChosen: true,
            onTap: _drop,
          ),
        ),
      ),
    ],
  ),
);

Widget _convertedTrack(ui.Image cover) => Row(
  crossAxisAlignment: CrossAxisAlignment.start,
  children: [
    const SizedBox(width: 2),
    RawImage(image: cover, width: 64, height: 64),
    const SizedBox(width: 12),
    // The words begin 14 pixels after the cover. The longest line needs 2
    // pixels of the margin to fit on a wide window.
    Expanded(
      child: Transform.translate(
        offset: const Offset(2, 0),
        child: const Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 3,
          children: [
            PanelWords('“Second Sky”', isBold: true),
            PanelWords(
              'Mira Velde  ·  Salt and Signal',
              step: .detail,
              color: .textMuted,
              maxLines: 1,
            ),
            PanelWords(
              'Now FLAC · 16 bit · 44.1 kHz · 35 MB',
              step: .detail,
              color: .textMuted,
            ),
          ],
        ),
      ),
    ),
  ],
);

/// [names] side by side under a [caption]. The buttons are placeholders for
/// a choice of one.
List<Widget> _choice(
  String caption,
  List<String> names, {
  required String chosen,
}) => [
  Padding(
    padding: _besideEdge,
    child: PanelWords(
      caption,
      step: .detail,
      color: .firstInk,
      isBold: true,
      letterSpacing: 1.4,
    ),
  ),
  const SizedBox(height: 6),
  Row(
    spacing: 10,
    children: [
      for (final name in names)
        Expanded(
          child: SizedBox(
            height: 44,
            child: Button(
              label: name,
              kind: name == chosen ? .primary : .outlined,
              onTap: _drop,
            ),
          ),
        ),
    ],
  ),
];
