import 'dart:ui';

import 'package:frontend/ui/common/tag_form.dart';

import '../design/approved_fields.dart';
import '../design/approved_screens.dart';
import 'tag_form_stage.dart';

/// A form as an approved page has it.
typedef DrawnTagForm = ({
  String name,
  Size screen,

  /// Where the form is on the page.
  Rect at,
  List<DrawnField> fields,
});

const getInfoLines = TagLayout([
  TagLine(['title']),
  TagLine(['artist']),
  TagLine(['album_artist']),
  TagLine(['album']),
  TagLine(['genre']),
  TagLine(['year', 'date']),
  TagLine(['track_number', 'disc_number']),
]);

const getInfoLinesWide = TagLayout([
  TagLine(['title']),
  TagLine(['artist', 'album_artist']),
  TagLine(['album', 'genre']),
  TagLine(['year', 'date']),
  TagLine(['track_number', 'disc_number']),
]);

/// The first two lines stand beside the cover.
const reviewLines = TagLayout([
  TagLine(['title'], indent: 110),
  TagLine(['artist'], indent: 110),
  TagLine(['album']),
  TagLine(['year', 'track_number']),
], isTight: true);

const reviewLinesWide = TagLayout([
  TagLine(['title']),
  TagLine(['artist']),
  TagLine(['album']),
  TagLine(['year']),
  TagLine(['track_number']),
]);

/// A track in the lines of Get info, to be edited.
TagFormPage getInfoPage({Map<String, Object?> stored = nightDrive}) =>
    TagFormPage(
      fields: trackFields,
      stored: stored,
      compact: getInfoLines,
      wide: getInfoLinesWide,
    );

/// As the approved page has it, which is not being edited.
TagFormPage readOnlyGetInfoPage() => getInfoPage(
  stored: {...nightDrive, 'track_number': '2 of 11', 'disc_number': '1 of 1'},
)..isReadOnly = true;

/// An uploaded file in the lines of the review, with the fields the approved
/// page has.
TagFormPage reviewPage() => TagFormPage(
  fields: const [titleField, artistField, albumField, yearField, trackField],
  stored: lateRain,
  compact: reviewLines,
  wide: reviewLinesWide,
);

const nightDrive = <String, Object?>{
  'title': 'Night Drive',
  'artist': 'Mira Velde',
  'album': 'Salt and Signal',
  'album_artist': 'Mira Velde',
  'year': 2019,
  'date': '2019-03-08',
  'genre': 'Electronic',
  'track_number': 2,
  'disc_number': 1,
};

const lateRain = <String, Object?>{
  'title': 'Late Rain',
  'artist': 'The Quiet Engines',
  'album': 'Signal Drift',
  'year': 2018,
  'track_number': 4,
};

final approvedGetInfoForms = <DrawnTagForm>[
  (
    name: 'get_info',
    screen: compact,
    at: const Rect.fromLTWH(16, 186, 358, 560),
    fields: [
      ..._getInfoFields(compact),
      // Behind the player on the approved page.
      const DrawnField(
        Rect.fromLTWH(16, 702, 171, 44),
        label: 'Track',
        text: '2 of 11',
      ),
      const DrawnField(
        Rect.fromLTWH(203, 702, 171, 44),
        label: 'Disc',
        text: '1 of 1',
      ),
    ],
  ),
  (
    name: 'get_info',
    screen: wide,
    at: const Rect.fromLTWH(48, 230, 552, 396),
    fields: _getInfoFields(wide),
  ),
];

List<DrawnField> _getInfoFields(Size screen) => fieldPages
    .singleWhere((page) => page.name == 'get_info' && page.screen == screen)
    .fields;

const approvedReviewForms = <DrawnTagForm>[
  (
    name: 'upload_review',
    screen: compact,
    at: Rect.fromLTWH(14, 146, 362, 278),
    fields: [
      DrawnField(
        Rect.fromLTWH(124, 170, 252, 44),
        label: 'Title',
        text: 'Late Rain',
      ),
      DrawnField(
        Rect.fromLTWH(124, 240, 252, 44),
        label: 'Artist',
        text: 'The Quiet Engines',
      ),
      DrawnField(
        Rect.fromLTWH(14, 310, 362, 44),
        label: 'Album',
        text: 'Signal Drift',
      ),
      DrawnField(Rect.fromLTWH(14, 380, 170, 44), label: 'Year', text: '2018'),
      DrawnField(Rect.fromLTWH(200, 380, 176, 44), label: 'Track', text: '4'),
    ],
  ),
  (
    name: 'upload_review',
    screen: wide,
    at: Rect.fromLTWH(280, 196, 380, 396),
    fields: [
      DrawnField(
        Rect.fromLTWH(280, 220, 380, 44),
        label: 'Title',
        text: 'Late Rain',
      ),
      DrawnField(
        Rect.fromLTWH(280, 302, 380, 44),
        label: 'Artist',
        text: 'The Quiet Engines',
      ),
      DrawnField(
        Rect.fromLTWH(280, 384, 380, 44),
        label: 'Album',
        text: 'Signal Drift',
      ),
      DrawnField(Rect.fromLTWH(280, 466, 380, 44), label: 'Year', text: '2018'),
      DrawnField(Rect.fromLTWH(280, 548, 380, 44), label: 'Track', text: '4'),
    ],
  ),
];
