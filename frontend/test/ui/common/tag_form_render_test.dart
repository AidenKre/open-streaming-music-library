import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app_info.dart';
import 'package:frontend/ui/common/tag_form.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/tokens.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/osml_app.dart';
import '../../helpers/pressables.dart';
import '../../helpers/render_capture.dart';
import '../../helpers/text_fields.dart';
import '../design/approved_fields.dart';
import '../design/approved_places.dart';
import '../design/approved_screens.dart';
import '../design/choosing.dart' show targetNamed;
import '../design/print_piece.dart';
import 'approved_tag_forms.dart';
import 'tag_form_stage.dart';

void main() {
  setUpAll(loadAppFonts);

  _approvedTests();
  _stateTests();
}

void _approvedTests() {
  for (final (forms, makePage) in [
    (approvedGetInfoForms, readOnlyGetInfoPage),
    (approvedReviewForms, reviewPage),
  ]) {
    for (final drawn in forms) {
      testApprovedPlaces<DrawnTagForm>(
        (theme) =>
            'the tag fields of the ${drawn.name} page at '
            '${drawn.screen.width.round()} stand where the approved ones do, '
            '$theme',
        page: 'tag_form_${drawn.name}',
        screen: drawn.screen,
        parts: [drawn],
        placeOf: (drawn) => atOwnHeight(drawn.at, makePage().form),
        expectAsApproved: _expectAsApproved,
        themes: approvedThemes(isApprovedInLight: false),
      );
    }
  }
}

void _expectAsApproved(WidgetTester tester, Finder _, DrawnTagForm drawn) {
  expect(find.byType(TagForm), findsOne);
  expect(labelsOfFields(tester), hasLength(drawn.fields.length));
  for (final DrawnField(:frame, :label, :text) in drawn.fields) {
    final field = fieldLabelled(label!);
    final (below, place) = (tester.getRect(field), frame);
    expect(
      Rect.fromLTRB(below.left, below.top + 24, below.right, below.bottom),
      // The approved review has the year 6 pixels narrower than the track.
      rectMoreOrLessEquals(place, epsilon: 3.1),
      reason: label,
    );
    expect(shownIn(tester, field), text, reason: label);
  }
}

/// A state of a form, and what brings it about once it is shown.
typedef _State = ({
  TagFormPage Function() page,
  Future<void> Function(WidgetTester tester)? enter,
});

const _genres = 'Tracks have multiple genres: Electronic, Ambient, Folk';
const _artists = ['Mira Velde', 'Miranda Okafor', 'Mirage'];

final _states = <String, _State>{
  'empty': (page: () => getInfoPage(stored: const {}), enter: null),
  'filled': (page: getInfoPage, enter: null),
  'suggestions': (
    page: () =>
        getInfoPage(stored: {...nightDrive, 'artist': ''})
          ..suggestions = (key: 'artist', texts: _artists),
    enter: _openSuggestions,
  ),
  'several_genres': (
    page: () => TagFormPage(
      fields: const [
        albumField,
        albumArtistField,
        yearField,
        dateField,
        genreField,
      ],
      stored: {...nightDrive, 'genre': null},
      compact: const TagLayout([
        TagLine(['album']),
        TagLine(['album_artist']),
        TagLine(['genre']),
        TagLine(['year', 'date']),
      ]),
      wide: const TagLayout([
        TagLine(['album', 'album_artist']),
        TagLine(['genre']),
        TagLine(['year', 'date']),
      ]),
      mixed: const {'genre': _genres},
      helpers: const {
        'genre': "Keeps each track's own genre unless you type one here.",
      },
    ),
    enter: null,
  ),
  'read_only': (page: readOnlyGetInfoPage, enter: null),
  'one_more': (
    page: () => getInfoPage(stored: {...nightDrive, 'composer': 'Ada Holm'})
      ..fields = const [
        FieldDescriptor(key: 'composer', label: 'Composer', valueType: 'text'),
        ...trackFields,
      ],
    enter: null,
  ),
  'review': (page: reviewPage, enter: null),
  'review_all_fields': (
    page: () => reviewPage()
      ..fields = trackFields
      ..stored = {
        ...lateRain,
        'album_artist': 'The Quiet Engines',
        'date': '2018-10-05',
        'genre': 'Post-rock',
        'disc_number': 1,
      },
    enter: null,
  ),
};

Future<void> _openSuggestions(WidgetTester tester) async {
  final artist = fieldLabelled('Artist');
  await tester.showKeyboard(artist);
  await tester.pump();
  await typeIn(tester, artist, 'mir');
  await pressKey(tester, LogicalKeyboardKey.arrowDown);
  await tester.pumpAndSettle();
  for (final name in _artists) {
    expect(targetNamed(name), findsOne);
  }
}

void _stateTests() {
  for (final MapEntry(key: name, value: state) in _states.entries) {
    for (final screen in [compact, wide]) {
      testWidgets(
        'the state $name of a tag form fits at both text sizes at '
        '${screen.width.round()}',
        (tester) => _drawState(tester, name, state, screen),
      );
    }
  }
}

Future<void> _drawState(
  WidgetTester tester,
  String name,
  _State state,
  Size screen,
) => captureRenders(
  tester,
  page: 'tag_form_states',
  state: name,
  widths: [screen.width],
  height: screen.height,
  textScales: const [1, 1.3],
  builder: (_) {
    final page = state.page();
    return osmlApp(
      OsmlTokens.dark,
      OsmlLayoutBuilder(
        builder: (_, _) => SingleChildScrollView(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
          child: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: screen == wide ? 552 : 358,
              child: page.form,
            ),
          ),
        ),
      ),
    );
  },
  beforeCapture: (tester) async {
    await tester.pump();
    await state.enter?.call(tester);
    expect(tester.takeException(), isNull);
    final labels = labelsOfFields(tester);
    expect(labels, isNotEmpty);
    for (final label in labels) {
      // The list below it is drawn over the page.
      if (label == 'Artist' && state.enter != null) continue;
      expectLinesFit(tester, fieldLabelled(label!), name: label);
    }
  },
);
