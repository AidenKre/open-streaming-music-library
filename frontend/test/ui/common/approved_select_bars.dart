import 'package:flutter/widgets.dart';
import 'package:frontend/ui/common/row_action.dart';
import 'package:frontend/ui/common/select_bar.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/sign.dart';

import '../design/approved_screens.dart';
import 'select_bar_samples.dart';

void _ignore() {}

void _ignorePlace(Rect _) {}

const _download = RowAction(label: 'Download 3 albums', onTap: _ignore);
const _convert = RowAction(label: 'Convert 3 albums…', onTap: _ignore);
const _delete = RowAction(
  label: 'Delete 10 downloads',
  sign: .close,
  onTap: _ignore,
);
const _quality = (spokenLabel: 'Quality', onTap: _ignorePlace);

/// What a button of an approved page is for, and where the page has it.
typedef DrawnButton = ({ButtonKind kind, Rect at});

DrawnButton _button(ButtonKind kind, double left, double top, double width) =>
    (kind: kind, at: Rect.fromLTWH(left, top, width, 44));

/// The select bar of an approved page, and where the page has it. [lines] are
/// its texts, and the sign of the button that opens a menu, each with the top
/// left corner of its letters. [buttons] are its buttons by their label.
class DrawnSelectBar {
  const DrawnSelectBar._(
    this.page, {
    required this.screen,
    required this.at,
    required String secondLine,
    required this.lines,
    required List<RowAction> actions,
    SelectBarMenu? menu,
    RowAction? destructive,
    required this.buttons,
  }) : _secondLine = secondLine,
       _actions = actions,
       _menu = menu,
       _destructive = destructive;

  final String page;
  final Size screen;
  final Rect at;
  final String _secondLine;
  final Map<String, Offset> lines;
  final List<RowAction> _actions;
  final SelectBarMenu? _menu;
  final RowAction? _destructive;
  final Map<String, DrawnButton> buttons;

  SelectBar get bar => SelectBar(
    count: 3,
    secondLine: _secondLine,
    actions: _actions,
    menu: _menu,
    destructive: _destructive,
    exit: .cancel,
    onExit: _ignore,
  );
}

/// A bar that ends at the tabs of a compact page.
DrawnSelectBar _onCompact(
  String page, {
  double top = 662,
  required String secondLine,
  required List<RowAction> actions,
  SelectBarMenu? menu,
  RowAction? destructive,
  required Map<String, DrawnButton> buttons,
}) => DrawnSelectBar._(
  page,
  screen: compact,
  at: Rect.fromLTRB(0, top, 390, 788),
  secondLine: secondLine,
  lines: {
    OsmlSign.ticked.characters: Offset(18, top + 23),
    '3 selected': Offset(52, top + 19),
    secondLine: Offset(52, top + 37),
    if (menu != null) OsmlSign.openMenu.characters: Offset(347.3, top + 81),
  },
  actions: actions,
  menu: menu,
  destructive: destructive,
  buttons: {'Cancel': _button(.quiet, 258, top + 16, 116), ...buttons},
);

/// The buttons 'Play', 'Play next' and 'Queue' of a compact page.
Map<String, DrawnButton> _threeOnCompact(double top) => {
  'Play': _button(.primary, 16, top, 112.7),
  'Play next': _button(.outlined, 138.7, top, 112.7),
  'Queue': _button(.outlined, 261.3, top, 112.7),
};

DrawnSelectBar _onWide(
  String page, {
  required String secondLine,
  required List<RowAction> actions,
  SelectBarMenu? menu,
  required Map<String, DrawnButton> buttons,
}) => DrawnSelectBar._(
  page,
  screen: wide,
  at: const Rect.fromLTRB(0, 726, 1280, 800),
  secondLine: secondLine,
  lines: {
    OsmlSign.ticked.characters: const Offset(44, 742),
    '3 selected': const Offset(84, 744),
    secondLine: const Offset(84, 767),
    if (menu != null) OsmlSign.openMenu.characters: const Offset(1065.3, 757),
  },
  actions: actions,
  menu: menu,
  buttons: {'Cancel': _button(.quiet, 1110, 744, 130), ...buttons},
);

final _threeOnWide = {
  'Play': _button(.primary, 656, 744, 132),
  'Play next': _button(.outlined, 802, 744, 150),
  'Queue': _button(.outlined, 966, 744, 130),
};

final approvedSelectBars = [
  for (final (page, onCompact, onWide) in const [
    ('album_select', 'Salt and Signal', 'Tracks on Salt and Signal'),
    ('albums_select', 'Albums', 'Albums  ·  32 tracks'),
    ('artists_select', 'Artists', 'Artists  ·  113 tracks'),
  ]) ...[
    _onCompact(
      page,
      secondLine: onCompact,
      actions: samplePlayActions,
      buttons: _threeOnCompact(730),
    ),
    _onWide(
      page,
      secondLine: onWide,
      actions: samplePlayActions,
      buttons: _threeOnWide,
    ),
  ],
  _onCompact(
    'albums_pickdl',
    secondLine: 'Albums',
    actions: const [_download],
    menu: _quality,
    buttons: {
      'Download 3 albums': _button(.primary, 16, 730, 304),
      'Quality': _button(.outlined, 330, 730, 44),
    },
  ),
  _onWide(
    'albums_pickdl',
    secondLine: 'Albums  ·  21 tracks to download  ·  about 121 MB',
    actions: const [_download],
    menu: _quality,
    buttons: {
      'Download 3 albums': _button(.primary, 810.2, 744, 219.8),
      'Quality': _button(.outlined, 1044, 744, 52),
    },
  ),
  _onCompact(
    'albums_pickcv',
    secondLine: 'Albums',
    actions: const [_convert],
    buttons: {'Convert 3 albums…': _button(.primary, 16, 730, 358)},
  ),
  _onWide(
    'albums_pickcv',
    secondLine: 'Albums  ·  32 tracks  ·  FLAC now about 922 MB',
    actions: const [_convert],
    buttons: {'Convert 3 albums…': _button(.primary, 876.2, 744, 219.8)},
  ),
  // This page is drawn with its texts 4 pixels further to the right than all
  // the others. They stand here where the others have them.
  _onCompact(
    'downloaded_select',
    top: 608,
    secondLine: 'Albums',
    actions: samplePlayActions,
    destructive: _delete,
    buttons: {
      ..._threeOnCompact(676),
      'Delete 10 downloads': _button(.destructive, 16, 730, 358),
    },
  ),
];
