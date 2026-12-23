import 'package:flutter/widgets.dart';
import 'package:frontend/ui/design/more_notices_row.dart';
import 'package:frontend/ui/design/notice_banner.dart';
import 'package:frontend/ui/design/toast.dart';

/// Where a text of an approved page begins, how wide it is, and where the
/// middle of its height is, from the top left corner of the part.
typedef DrawnLine = ({String text, double left, double width, double middle});

/// A part where an approved page has it. [endTarget] is the middle of what is
/// pressed at its right end, from the top left corner of the part.
typedef DrawnNotice = ({
  Rect at,
  Widget part,
  List<DrawnLine> lines,
  Offset endTarget,
});

/// The toast or the notices of an approved page.
class ApprovedNotices {
  const ApprovedNotices(this.name, this.screen, this.parts);

  final String name;
  final Size screen;
  final List<DrawnNotice> parts;
}

void _ignore() {}

const _compact = Size(390, 844);

/// The screen of the approved wide pages.
const wide = Size(1280, 800);

const _playsNext = '“Hollow Road” plays next.';
const _afterNightDrive = 'After “Night Drive”.';
const _addedAfterNightDrive = 'Added to the queue, after “Night Drive”.';
const _tracksCanPlay = 'Only 70 downloaded tracks can play';
const _tracksPlay = 'Only 70 downloaded tracks play';

Widget _toast(String detail) => Toast(
  key: const ValueKey('toast'),
  title: _playsNext,
  detail: detail,
  action: (label: 'Undo', sign: .undo, onTap: _ignore),
  onEnd: _ignore,
);

Widget _offline(String detail) => NoticeBanner(
  severity: .warning,
  title: 'Offline',
  detail: detail,
  onDismiss: _ignore,
);

const _more = MoreNoticesRow(count: 2, onTap: _ignore, onDismiss: _ignore);

final approvedNotices = [
  ApprovedNotices('album_playnext', _compact, [
    (
      at: const Rect.fromLTWH(10, 648, 370, 58),
      part: _toast(_afterNightDrive),
      lines: const [
        (text: _playsNext, left: 16, width: 210.1, middle: 17.4),
        (text: _afterNightDrive, left: 16, width: 160, middle: 37),
        (text: '<-', left: 294.8, width: 15.2, middle: 27.1),
        (text: 'UNDO', left: 317.6, width: 30.4, middle: 27.1),
      ],
      endTarget: const Offset(321.4, 29),
    ),
  ]),
  ApprovedNotices('album_playnext', wide, [
    (
      at: const Rect.fromLTWH(466, 650, 754, 58),
      part: _toast(_addedAfterNightDrive),
      lines: const [
        (text: _playsNext, left: 16, width: 225, middle: 18),
        (text: _addedAfterNightDrive, left: 16, width: 320.1, middle: 37),
        (text: '<-', left: 674.6, width: 16.4, middle: 27.6),
        (text: 'UNDO', left: 699.2, width: 32.8, middle: 27.6),
      ],
      endTarget: const Offset(703.3, 29),
    ),
  ]),
  ApprovedNotices('banners', _compact, [
    (
      at: const Rect.fromLTWH(10, 598, 370, 58),
      part: _offline(_tracksCanPlay),
      lines: const [
        (text: 'x', left: 17.7, width: 12.6, middle: 29),
        (text: 'Offline', left: 44, width: 63, middle: 18),
        (text: _tracksCanPlay, left: 44, width: 272, middle: 38),
        (text: 'x', left: 338.2, width: 7.6, middle: 29.6),
      ],
      endTarget: const Offset(342, 29),
    ),
    (
      at: const Rect.fromLTWH(10, 662, 370, 44),
      part: _more,
      lines: const [
        (text: '+', left: 17, width: 10.1, middle: 22),
        (text: '2 more notifications', left: 40, width: 180, middle: 22),
        (text: '>', left: 299, width: 9, middle: 21),
        (text: 'x', left: 342.2, width: 7.6, middle: 22.6),
      ],
      endTarget: const Offset(346, 22),
    ),
  ]),
  ApprovedNotices('banners', wide, [
    (
      at: const Rect.fromLTWH(880, 612, 336, 58),
      part: _offline(_tracksPlay),
      lines: const [
        (text: 'x', left: 21.7, width: 12.6, middle: 29),
        (text: 'Offline', left: 48, width: 63, middle: 18),
        (text: _tracksPlay, left: 48, width: 240, middle: 38),
        (text: 'x', left: 306.2, width: 7.6, middle: 29.6),
      ],
      endTarget: const Offset(310, 29),
    ),
    (
      at: const Rect.fromLTWH(880, 676, 336, 44),
      part: _more,
      lines: const [
        (text: '+', left: 17, width: 10.1, middle: 22),
        (text: '2 more notifications', left: 40, width: 180, middle: 22),
        (text: '>', left: 265, width: 9, middle: 21),
        (text: 'x', left: 308.2, width: 7.6, middle: 22.6),
      ],
      endTarget: const Offset(312, 22),
    ),
  ]),
];
