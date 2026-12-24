import 'package:flutter/widgets.dart';
import 'package:frontend/scenarios/fakes/sample_library.dart';
import 'package:frontend/ui/common/job_row.dart';
import 'package:frontend/ui/design/button.dart';

import '../design/approved_screens.dart';
import '../design/sample_pictures.dart';

/// A button of an approved row, and where it stands.
typedef DrawnButton = ({String label, bool isMain, Rect at});

/// A job where an approved page has it. [lines] are the lines it types, each
/// with the top left corner of its letters, and [sign] is the middle of its
/// sign.
class DrawnJob {
  const DrawnJob({
    required this.at,
    this.album,
    required this.title,
    required this.details,
    this.status,
    this.part,
    required this.lines,
    required this.buttons,
    required this.sign,
    required this.progressLine,
    required this.rule,
  });

  final Rect at;

  /// Null for a row without a cover.
  final SamplePicture? album;
  final String title;
  final List<String> details;
  final JobStatus? status;

  /// The part that is done, null for a job that does not run.
  final double? part;

  final Map<String, Offset> lines;
  final List<DrawnButton> buttons;
  final Offset? sign;
  final Rect? progressLine;

  /// The left end of the rule under it, null where it has none.
  final Offset? rule;

  JobRow get row => JobRow(
    cover: switch (album) {
      null => null,
      final album => RawImage(image: sampleCover(album), fit: BoxFit.fill),
    },
    title: title,
    details: details,
    status: status,
    progress: part == null ? null : (part: part),
    buttons: [
      for (final button in buttons)
        Button(
          label: button.label,
          kind: button.isMain ? .primary : .outlined,
          size: .low,
          onTap: () {},
        ),
    ],
  );
}

/// The job rows of an approved page.
typedef DrawnJobs = ({
  String name,
  Size screen,
  bool isApprovedInLight,
  List<DrawnJob> jobs,
});

final approvedJobs = <DrawnJobs>[
  (
    name: 'conversions',
    screen: compact,
    isApprovedInLight: false,
    jobs: _conversionsOnCompact,
  ),
  (
    name: 'conversions',
    screen: wide,
    isApprovedInLight: false,
    jobs: _conversionsOnWide,
  ),
  (
    name: 'uploads',
    screen: compact,
    isApprovedInLight: true,
    jobs: _uploadsOnCompact,
  ),
  (
    name: 'uploads',
    screen: wide,
    isApprovedInLight: true,
    jobs: _uploadsOnWide,
  ),
  (
    name: 'deletions',
    screen: compact,
    isApprovedInLight: false,
    jobs: _deletionsOnCompact,
  ),
  (
    name: 'deletions',
    screen: wide,
    isApprovedInLight: false,
    jobs: _deletionsOnWide,
  ),
  (
    name: 'downloads',
    screen: compact,
    isApprovedInLight: false,
    jobs: _downloadsOnCompact,
  ),
  (
    name: 'downloads',
    screen: wide,
    isApprovedInLight: false,
    jobs: _downloadsOnWide,
  ),
];

/// How wide each button is on the wide pages. On the compact ones it is 2
/// pixels less.
const _buttonWidths = {
  'Cancel': 86.4,
  'Details': 95.8,
  'Dismiss': 95.8,
  'Review tags': 133.4,
  'Show file': 114.6,
  'Try again': 114.6,
  'Upload anyway': 152.2,
};

/// A row of a compact page. [titleLines] and [detailLines] are its texts as
/// they are broken there. With two buttons they stand under the texts.
DrawnJob _onCompact(
  double top, {
  required double height,
  SamplePicture? album,
  required List<String> titleLines,
  required List<String> details,
  required List<String> detailLines,
  JobStatus? status,
  double? part,
  required String button,
  String? secondButton,
}) {
  final left = album == null ? 44.0 : 68.0;
  final firstDetail = top + 6 + 18 * titleLines.length;
  final isSignInLine = album != null && status != null;
  final inRow = height - (part == null ? 0 : 12);
  final underTexts = firstDetail + 16 * detailLines.length + 2;
  Rect buttonAt(double left, double top, String label) =>
      Rect.fromLTWH(left, top, _buttonWidths[label]! - 2, 44);
  return DrawnJob(
    at: Rect.fromLTWH(14, top, 362, height),
    album: album,
    title: titleLines.join(' '),
    details: details,
    status: status,
    part: part,
    lines: {
      for (final (index, line) in titleLines.indexed)
        line: Offset(left, top + 3 + 18 * index),
      for (final (index, line) in detailLines.indexed)
        line: Offset(
          left + (isSignInLine && index == 0 ? 14 : 0),
          firstDetail + 16 * index,
        ),
      if (part != null) _percent(part): Offset(256.6, top + 3),
    },
    buttons: [
      if (secondButton == null)
        (
          label: button,
          isMain: false,
          at: buttonAt(
            378 - _buttonWidths[button]!,
            top + inRow / 2 - 22,
            button,
          ),
        )
      else ...[
        (label: button, isMain: true, at: buttonAt(left, underTexts, button)),
        (
          label: secondButton,
          isMain: false,
          at: buttonAt(
            left + _buttonWidths[button]! + 6,
            underTexts,
            secondButton,
          ),
        ),
      ],
    ],
    sign: switch (status) {
      null => null,
      _ when isSignInLine => Offset(left + 4, firstDetail + 8),
      _ => Offset(24, top + 18),
    },
    progressLine: part == null
        ? null
        : Rect.fromLTRB(left, top + height - 12, 374, top + height),
    rule: part == null ? Offset(left, top + height - 2) : null,
  );
}

/// A row of a wide page, in the column from [left] to [right].
DrawnJob _onWide(
  double top, {
  required double left,
  required double right,
  SamplePicture? album,
  required String title,
  required List<String> details,
  JobStatus? status,
  double? part,
  String? mainButton,
  String? button,
}) {
  final signColumn = left + (album == null ? 0 : 54);
  final texts = signColumn + (status == null ? 0 : 30);
  final buttons = <DrawnButton>[];
  var end = right;
  for (final (label, isMain) in [(button, false), (mainButton, true)]) {
    if (label == null) continue;
    final width = _buttonWidths[label]!;
    buttons.insert(0, (
      label: label,
      isMain: isMain,
      at: Rect.fromLTWH(end - width, top, width, 44),
    ));
    end -= width + 8;
  }
  const percentWidth = 27.0;
  return DrawnJob(
    at: Rect.fromLTWH(left, top, right - left, part == null ? 62 : 76),
    album: album,
    title: title,
    details: details,
    status: status,
    part: part,
    lines: {
      title: Offset(texts, top + 3),
      details.join('  ·  '): Offset(texts, top + 24),
      if (part != null) _percent(part): Offset(end - percentWidth, top + 13),
    },
    buttons: buttons,
    sign: status == null ? null : Offset(signColumn + 8, top + 18),
    progressLine: part == null
        ? null
        : Rect.fromLTRB(texts, top + 46, end - percentWidth - 32, top + 58),
    rule: Offset(texts, top + (part == null ? 50 : 64)),
  );
}

/// As the approved pages type [part]: they have whole percents only.
String _percent(double part) => '${(part * 100).round()}%';

final _conversionsOnCompact = [
  _onCompact(
    238,
    height: 78,
    album: .saltAndSignal,
    titleLines: ['Second Sky'],
    details: ['To MP3 320 kbps', '35 MB to about 12 MB'],
    detailLines: ['To MP3 320 kbps', '35 MB to about 12 MB'],
    part: 0.45,
    button: 'Cancel',
  ),
  for (final (top, title, sizes) in [
    (358.0, 'Copper Lines', '16 MB to about 5 MB'),
    (424.0, 'Long Field', '22 MB to about 7 MB'),
  ])
    _onCompact(
      top,
      height: 66,
      album: .quietHours,
      titleLines: [title],
      details: ['To MP3 320 kbps', sizes],
      detailLines: ['To MP3 320 kbps', sizes],
      button: 'Cancel',
    ),
  _onCompact(
    532,
    height: 66,
    album: .quietHours,
    titleLines: ['Paper Grass'],
    details: ['Converted to MP3', '320 kbps', '9 MB'],
    detailLines: ['Converted to MP3', '320 kbps  ·  9 MB'],
    status: .done,
    button: 'Dismiss',
  ),
  _onCompact(
    598,
    height: 92,
    album: .quietHours,
    titleLines: ['Clear Signal'],
    details: ['The conversion failed.'],
    detailLines: ['The conversion failed.'],
    status: .failed,
    button: 'Try again',
    secondButton: 'Dismiss',
  ),
];

final _conversionsOnWide = [
  _onWide(
    232,
    left: 48,
    right: 620,
    album: .saltAndSignal,
    title: 'Second Sky',
    details: ['To MP3 320 kbps', '35 MB to about 12 MB'],
    part: 0.45,
    button: 'Cancel',
  ),
  for (final (top, title, sizes) in [
    (364.0, 'Copper Lines', '16 MB to about 5 MB'),
    (426.0, 'Long Field', '22 MB to about 7 MB'),
  ])
    _onWide(
      top,
      left: 48,
      right: 620,
      album: .quietHours,
      title: title,
      details: ['To MP3 320 kbps', sizes],
      button: 'Cancel',
    ),
  for (final (top, title, size) in [
    (232.0, 'Paper Grass', '9 MB'),
    (356.0, 'Pale Fade', '12 MB'),
    (418.0, 'Silver Water', '7 MB'),
    (480.0, 'Morning Shore', '9 MB'),
  ])
    _onWide(
      top,
      left: 690,
      right: 1216,
      album: .quietHours,
      title: title,
      details: ['Converted to MP3', '320 kbps', size],
      status: .done,
      button: 'Dismiss',
    ),
  _onWide(
    294,
    left: 690,
    right: 1216,
    album: .quietHours,
    title: 'Clear Signal',
    details: ['The conversion failed.'],
    status: .failed,
    mainButton: 'Try again',
    button: 'Dismiss',
  ),
];

final _uploadsOnCompact = [
  for (final (top, title, sizes, part) in [
    (510.0, 'Still Air.flac', '5.3 MB of 18 MB', 0.3),
    (588.0, 'Open Light.flac', '19 MB of 24 MB', 0.78),
  ])
    _onCompact(
      top,
      height: 78,
      album: .signalDrift,
      titleLines: [title],
      details: ['Uploading', sizes],
      detailLines: ['Uploading', sizes],
      part: part,
      button: 'Cancel',
    ),
];

final _uploadsOnWide = [
  for (final (top, title, details, status, part, mainButton, button) in [
    (
      246.0,
      'Still Air.flac',
      ['Uploading', '5.3 MB of 18 MB'],
      null,
      0.3,
      null,
      'Cancel',
    ),
    (
      322.0,
      'Open Light.flac',
      ['Uploading', '19 MB of 24 MB'],
      null,
      0.78,
      null,
      'Cancel',
    ),
    (
      398.0,
      'Lantern Bus.flac',
      ['Waiting', '30 MB'],
      null,
      null,
      null,
      'Cancel',
    ),
    (
      460.0,
      'Late Rain.mp3',
      ['Ready for review', '5.4 MB'],
      JobStatus.done,
      null,
      'Review tags',
      null,
    ),
    (
      522.0,
      'Winter Gate.flac',
      ['Failed: this would take the library past its storage limit'],
      JobStatus.failed,
      null,
      null,
      'Show file',
    ),
    (
      584.0,
      'Low Hour.flac',
      ['Imported', '29 MB'],
      JobStatus.done,
      null,
      null,
      'Dismiss',
    ),
    (
      646.0,
      'Copper Sky.flac',
      ['Already on the server', 'not uploaded again'],
      JobStatus.skipped,
      null,
      null,
      'Upload anyway',
    ),
  ])
    _onWide(
      top,
      left: 48,
      right: 780,
      album: .signalDrift,
      title: title,
      details: details,
      status: status,
      part: part,
      mainButton: mainButton,
      button: button,
    ),
];

/// The titles of the tracks that are being deleted.
final _deleting = sampleLibrary.deleting.map((track) => track.title).join(', ');

final _deletionsOnCompact = [
  _onCompact(
    176,
    height: 66,
    titleLines: ['Deleting  ·  3 tracks'],
    details: [_deleting],
    detailLines: ['Salt Line, Velvet Notes,', 'Hollow Road'],
    status: .running,
    button: 'Details',
  ),
  _onCompact(
    284,
    height: 82,
    titleLines: ['Deleted  ·  3 tracks'],
    details: ['Paper Kite, Tin Mirror, Cold Porch', '2 Dec 2026, 5:12 PM'],
    detailLines: [
      'Paper Kite, Tin Mirror, Cold',
      'Porch',
      '2 Dec 2026, 5:12 PM',
    ],
    status: .done,
    button: 'Details',
  ),
  _onCompact(
    366,
    height: 100,
    titleLines: ['Some tracks were not', 'deleted  ·  2 tracks'],
    details: [
      'Amber Moon, Distant Road are still on the server.',
      '1 Dec 2026, 9:40 PM',
    ],
    detailLines: [
      'Amber Moon, Distant Road are',
      'still on the server.',
      '1 Dec 2026, 9:40 PM',
    ],
    status: .incomplete,
    button: 'Details',
  ),
  _onCompact(
    466,
    height: 66,
    titleLines: ['Deleted  ·  1 track'],
    details: ['Marble Stairs', '30 Nov 2026, 9:15 AM'],
    detailLines: ['Marble Stairs', '30 Nov 2026, 9:15 AM'],
    status: .done,
    button: 'Details',
  ),
  _onCompact(
    532,
    height: 82,
    titleLines: ['Deleted  ·  4 tracks'],
    details: [
      'Wire Choir, Sleeper Train, Folded Map, Neon Cathedral',
      '27 Nov 2026, 6:02 PM',
    ],
    detailLines: [
      'Wire Choir, Sleeper Train,',
      'Folded Map, Neon Cathedral',
      '27 Nov 2026, 6:02 PM',
    ],
    status: .done,
    button: 'Details',
  ),
  _onCompact(
    614,
    height: 66,
    titleLines: ['Deleted  ·  2 tracks'],
    details: ['Saltwater Clock, Kettle Song', '22 Nov 2026, 12:48 PM'],
    detailLines: ['Saltwater Clock, Kettle Song', '22 Nov 2026, 12:48 PM'],
    status: .done,
    button: 'Details',
  ),
];

final _deletionsOnWide = [
  for (final (top, title, details, status) in [
    (232.0, 'Deleting  ·  3 tracks', [_deleting], JobStatus.running),
    (
      348.0,
      'Deleted  ·  3 tracks',
      ['Paper Kite, Tin Mirror, Cold Porch', '2 Dec 2026, 5:12 PM'],
      JobStatus.done,
    ),
    (
      410.0,
      'Some tracks were not deleted  ·  2 tracks',
      [
        'Amber Moon, Distant Road are still on the server.',
        '1 Dec 2026, 9:40 PM',
      ],
      JobStatus.incomplete,
    ),
    (
      472.0,
      'Deleted  ·  1 track',
      ['Marble Stairs', '30 Nov 2026, 9:15 AM'],
      JobStatus.done,
    ),
    (
      534.0,
      'Deleted  ·  4 tracks',
      [
        'Wire Choir, Sleeper Train, Folded Map, Neon Cathedral',
        '27 Nov 2026, 6:02 PM',
      ],
      JobStatus.done,
    ),
    (
      596.0,
      'Deleted  ·  2 tracks',
      ['Saltwater Clock, Kettle Song', '22 Nov 2026, 12:48 PM'],
      JobStatus.done,
    ),
  ])
    _onWide(
      top,
      left: 48,
      right: 1216,
      title: title,
      details: details,
      status: status,
      button: 'Details',
    ),
];

final _downloadsOnCompact = [
  for (final (top, title, sizes, part) in [
    (226.0, 'Hollow Season', '3.4 MB of 5.6 MB', 0.6),
    (304.0, 'Orchard Rain', '5.7 MB of 6.3 MB', 0.9),
    (382.0, 'Still Shore', '1.2 MB of 4.7 MB', 0.25),
  ])
    _onCompact(
      top,
      height: 78,
      album: .paperOrchard,
      titleLines: [title],
      details: [sizes, 'Lantern Coast'],
      detailLines: [sizes, 'Lantern Coast'],
      part: part,
      button: 'Cancel',
    ),
  _onCompact(
    500,
    height: 66,
    album: .paperHearts,
    titleLines: ['Paper Hearts'],
    details: ['Album', '6 of 9 tracks', '32 MB'],
    detailLines: ['Album  ·  6 of 9 tracks', '32 MB'],
    button: 'Cancel',
  ),
  for (final (top, title, size) in [
    (566.0, 'Open Signal', '5.9 MB'),
    (616.0, 'Late Moon', '4.4 MB'),
  ])
    _onCompact(
      top,
      height: 50,
      album: .paperOrchard,
      titleLines: [title],
      details: [size, 'Lantern Coast'],
      detailLines: ['$size  ·  Lantern Coast'],
      button: 'Cancel',
    ),
];

final _downloadsOnWide = [
  for (final (top, title, sizes, part) in [
    (232.0, 'Hollow Season', '3.4 MB of 5.6 MB', 0.6),
    (308.0, 'Orchard Rain', '5.7 MB of 6.3 MB', 0.9),
    (384.0, 'Still Shore', '1.2 MB of 4.7 MB', 0.25),
  ])
    _onWide(
      top,
      left: 48,
      right: 620,
      album: .paperOrchard,
      title: title,
      details: ['Lantern Coast', sizes],
      part: part,
      button: 'Cancel',
    ),
  for (final (top, album, title, details) in [
    (
      520.0,
      SamplePicture.paperHearts,
      'Paper Hearts',
      ['Album', '6 of 9 tracks', '32 MB'],
    ),
    (
      582.0,
      SamplePicture.paperOrchard,
      'Open Signal',
      ['Lantern Coast', '5.9 MB'],
    ),
    (
      644.0,
      SamplePicture.paperOrchard,
      'Late Moon',
      ['Lantern Coast', '4.4 MB'],
    ),
  ])
    _onWide(
      top,
      left: 48,
      right: 620,
      album: album,
      title: title,
      details: details,
      button: 'Cancel',
    ),
  for (final (top, album, title, size) in [
    (250.0, SamplePicture.saltAndSignal, 'Soft Moon', '5.2 MB'),
    (312.0, SamplePicture.saltAndSignal, 'Second Sky', '7.0 MB'),
    (374.0, SamplePicture.saltAndSignal, 'Amber Garden', '4.9 MB'),
    (498.0, SamplePicture.paperHearts, 'Slow Light', '4.8 MB'),
    (560.0, SamplePicture.paperHearts, 'Lantern Gate', '4.5 MB'),
    (622.0, SamplePicture.paperHearts, 'Low Bridge', '4.3 MB'),
  ])
    _onWide(
      top,
      left: 690,
      right: 1216,
      album: album,
      title: title,
      details: ['Mira Velde', size, '192 kbps'],
      status: .done,
    ),
  _onWide(
    436,
    left: 690,
    right: 1216,
    album: .paperOrchard,
    title: 'Winter Road',
    details: ['Could not download this track.'],
    status: .failed,
    mainButton: 'Try again',
  ),
];
