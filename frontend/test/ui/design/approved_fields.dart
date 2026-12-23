import 'package:flutter/widgets.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/sign.dart';
import 'package:frontend/ui/design/text_field.dart';

/// A text field as an approved picture has it.
class DrawnField {
  const DrawnField(
    this.frame, {
    this.label,
    this.hint,
    this.text = '',
    this.size = TextFieldSize.regular,
    this.hasFocus = false,
    this.isObscured = false,
    this.sign,
    this.note,
    this.hasClearButton = false,
  });

  /// Its frame, without the label.
  final Rect frame;

  final String? label;
  final String? hint;
  final String text;
  final TextFieldSize size;
  final bool hasFocus;
  final bool isObscured;
  final OsmlSign? sign;
  final String? note;
  final bool hasClearButton;

  /// How far its first letter is from the left of the frame.
  double get indent => switch ((sign, size)) {
    (null, _) => 16,
    (_, TextFieldSize.large) => 62,
    _ => 46,
  };

  /// How far the top of its label is above the frame.
  double get _labelRoom => switch ((label, size)) {
    (null, _) => 0,
    (_, TextFieldSize.tall) => 22,
    _ => 24,
  };
}

/// The text fields of an approved page of one size.
class FieldPage {
  const FieldPage(
    this.name,
    this.screen,
    this.fields, {
    this.themes = const ['dark'],
    this.times = const {'t00': Duration.zero},
  });

  final String name;
  final Size screen;
  final List<DrawnField> fields;

  /// The themes it was approved in.
  final List<String> themes;

  /// When it is drawn, by the name of the picture.
  final Map<String, Duration> times;
}

const _phone = Size(390, 844);
const _desktop = Size(1280, 800);

/// The times of the frames of a page that moves.
const _moving = {
  't00': Duration.zero,
  't13': Duration(milliseconds: 1300),
  't26': Duration(milliseconds: 2600),
  't39': Duration(milliseconds: 3900),
};

/// Approved pages that show each size and state of a text field.
final fieldPages = [
  FieldPage('login', _phone, _signIn(16, 254, 358), times: _moving),
  FieldPage('login', _desktop, _signIn(416, 322, 448), times: _moving),
  const FieldPage('get_info', _phone, [
    DrawnField(
      Rect.fromLTWH(16, 210, 358, 44),
      label: 'Title',
      text: 'Night Drive',
    ),
    DrawnField(
      Rect.fromLTWH(16, 292, 358, 44),
      label: 'Artist',
      text: 'Mira Velde',
    ),
    DrawnField(
      Rect.fromLTWH(16, 374, 358, 44),
      label: 'Album artist',
      text: 'Mira Velde',
    ),
    DrawnField(
      Rect.fromLTWH(16, 456, 358, 44),
      label: 'Album',
      text: 'Salt and Signal',
    ),
    DrawnField(
      Rect.fromLTWH(16, 538, 358, 44),
      label: 'Genre',
      text: 'Electronic',
    ),
    DrawnField(Rect.fromLTWH(16, 620, 171, 44), label: 'Year', text: '2019'),
    DrawnField(
      Rect.fromLTWH(203, 620, 171, 44),
      label: 'Release date',
      text: '2019-03-08',
    ),
  ]),
  const FieldPage('get_info', _desktop, [
    DrawnField(
      Rect.fromLTWH(48, 254, 552, 44),
      label: 'Title',
      text: 'Night Drive',
    ),
    DrawnField(
      Rect.fromLTWH(48, 336, 270, 44),
      label: 'Artist',
      text: 'Mira Velde',
    ),
    DrawnField(
      Rect.fromLTWH(330, 336, 270, 44),
      label: 'Album artist',
      text: 'Mira Velde',
    ),
    DrawnField(
      Rect.fromLTWH(48, 418, 270, 44),
      label: 'Album',
      text: 'Salt and Signal',
    ),
    DrawnField(
      Rect.fromLTWH(330, 418, 270, 44),
      label: 'Genre',
      text: 'Electronic',
    ),
    DrawnField(Rect.fromLTWH(48, 500, 270, 44), label: 'Year', text: '2019'),
    DrawnField(
      Rect.fromLTWH(330, 500, 270, 44),
      label: 'Release date',
      text: '2019-03-08',
    ),
    DrawnField(
      Rect.fromLTWH(48, 582, 270, 44),
      label: 'Track',
      text: '2 of 11',
    ),
    DrawnField(Rect.fromLTWH(330, 582, 270, 44), label: 'Disc', text: '1 of 1'),
  ]),
  const FieldPage(
    'search',
    _phone,
    [
      DrawnField(
        Rect.fromLTWH(14, 20, 362, 46),
        hint: 'Search music',
        text: 'mira',
        size: .large,
        hasFocus: true,
        sign: .search,
        hasClearButton: true,
      ),
    ],
    themes: ['dark', 'light'],
  ),
  const FieldPage(
    'search',
    _desktop,
    [
      DrawnField(
        Rect.fromLTWH(64, 84, 1152, 50),
        hint: 'Search artists, albums, tracks',
        text: 'mira',
        size: .large,
        hasFocus: true,
        sign: .search,
        note: _found,
        hasClearButton: true,
      ),
    ],
    themes: ['dark', 'light'],
  ),
  // Beside the docked queue.
  const FieldPage('search_dock', _desktop, [
    DrawnField(
      Rect.fromLTWH(64, 84, 752, 50),
      hint: 'Search artists, albums, tracks',
      text: 'mira',
      size: .large,
      hasFocus: true,
      sign: .search,
      note: _found,
      hasClearButton: true,
    ),
  ]),
  const FieldPage(
    'albums',
    _phone,
    [
      DrawnField(
        Rect.fromLTWH(16, 114, 358, 44),
        hint: 'Search albums',
        sign: .search,
        hasClearButton: true,
      ),
    ],
    themes: ['dark', 'light'],
  ),
  const FieldPage(
    'albums',
    _desktop,
    [
      DrawnField(
        Rect.fromLTWH(1012, 64, 228, 38),
        hint: 'Search albums',
        size: .low,
        sign: .search,
        hasClearButton: true,
      ),
    ],
    themes: ['dark', 'light'],
  ),
  const FieldPage('settings_search', _phone, [
    DrawnField(
      Rect.fromLTWH(16, 58, 358, 44),
      hint: 'Search settings',
      text: 'download',
      sign: .search,
      hasClearButton: true,
    ),
  ]),
];

const _found = '1 artist  ·  5 albums  ·  7 singles  ·  56 tracks';

/// The three fields of the sign-in page, the first at [left] and [top].
List<DrawnField> _signIn(double left, double top, double width) => [
  DrawnField(
    Rect.fromLTWH(left, top, width, 48),
    label: 'Server',
    text: 'music.example.net',
    size: .tall,
  ),
  DrawnField(
    Rect.fromLTWH(left, top + 94, width, 48),
    label: 'Username',
    text: 'mira',
    size: .tall,
    hasFocus: true,
  ),
  DrawnField(
    Rect.fromLTWH(left, top + 188, width, 48),
    label: 'Password',
    text: 'sunday-ride',
    size: .tall,
    isObscured: true,
  ),
];

/// The fields of [page], each where the approved picture has it.
class ApprovedFields extends StatelessWidget {
  const ApprovedFields(this.page, {super.key});

  final FieldPage page;

  @override
  Widget build(BuildContext context) => OsmlLayoutBuilder(
    builder: (_, _) => Stack(
      children: [
        for (final field in page.fields)
          Positioned(
            left: field.frame.left,
            top: field.frame.top - field._labelRoom,
            width: field.frame.width,
            child: TextField(
              label: field.label,
              hint: field.hint,
              text: field.text,
              onChanged: (_) {},
              size: field.size,
              autofocus: field.hasFocus,
              isObscured: field.isObscured,
              sign: field.sign,
              note: field.note,
              hasClearButton: field.hasClearButton,
            ),
          ),
      ],
    ),
  );
}
