import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/get_info/get_info.dart';
import 'package:frontend/features/get_info/get_info_viewmodel.dart';
import 'package:frontend/features/get_info/viewmodel/get_info_prompts.dart';
import 'package:frontend/models/app/confirm_prompt.dart';
import 'package:frontend/models/app/toast_message.dart';
import 'package:frontend/models/editable_fields.dart';
import 'package:frontend/ui/common/confirm_prompt.dart';
import 'package:frontend/ui/common/tag_form.dart';
import 'package:frontend/ui/design/dialog.dart';
import 'package:frontend/ui/design/page_frame_scope.dart';
import 'package:frontend/ui/design/switch.dart';

import '../../../helpers/app_fonts.dart';
import '../../../helpers/text_fields.dart';
import '../../../ui/common/approved_tag_forms.dart';
import '../../../ui/common/tag_form_stage.dart' show fieldLabelled;
import '../../../ui/design/choosing.dart' show targetNamed;
import '../../../ui/shell/sample_app_frame.dart';
import 'get_info_page_stage.dart';

/// The page in the frame of the app, with the sample content of the approved
/// pages.
void main() {
  setUpAll(loadAppFonts);

  _approvedTests();
  _singleTests();
  _withoutBellTests();
  _narrowTests();
  _scrolledTests();
  _factTests();
  _editingTests();
  _savingTests();
  _toastTests();
  _questionTests();
}

/// Draws the page in [state] at each of [windows], as
/// `get_info_<name>_<width>w_1x.png`, and has [expectDrawn] look at it once
/// [prepare] is done.
Future<void> _draw(
  WidgetTester tester,
  GetInfoState state, {
  required String name,
  List<Size> windows = const [compactWindow, wideWindow],
  ToastMessage? toast,
  bool isOffline = false,
  bool hasBell = true,
  Future<void> Function()? prepare,
  required void Function(Size window) expectDrawn,
}) => drawInSampleFrame(
  tester,
  infoPage(),
  page: 'get_info',
  name: name,
  windows: windows,
  overrides: infoFakes(state),
  toast: toast,
  isOffline: isOffline,
  hasBell: hasBell,
  prepare: (_) async => prepare?.call(),
  expectDrawn: expectDrawn,
);

void _approvedTests() {
  testWidgets('the page stands where the approved pages have it', (
    tester,
  ) async {
    await _draw(
      tester,
      infoState(),
      name: 'view_only',
      expectDrawn: (window) {
        _expectFields(tester, window);
        window == compactWindow
            ? _expectCompactHead(tester)
            : _expectWide(tester);
      },
    );
  });
}

/// 'Tin Lantern' of the approved pages, a track with no album.
final _single = infoState(
  isSingle: true,
  // A single is read without the two numbers.
  tags: [
    for (final tag in defaultEditableTrackFields)
      if (tag.key != 'track_number' && tag.key != 'disc_number') tag,
  ],
  stored: const {
    'title': 'Tin Lantern',
    'artist': 'Mira Velde',
    'album_artist': 'Mira Velde',
    'album': null,
    'genre': 'Electronic',
    'year': 2019,
    'date': null,
  },
  facts: const GetInfoFacts(
    codec: 'FLAC',
    bitrateKbps: 940,
    sampleRateHz: 44100,
    bitDepth: 16,
    length: Duration(minutes: 3, seconds: 7),
    channels: 2,
    serverBytes: 22000000,
    isOnDevice: false,
    deviceBytes: null,
    deviceQuality: null,
    path: 'New Music/Tin Lantern.flac',
  ),
);

void _singleTests() {
  testWidgets('the page of a single stands where the approved pages have it', (
    tester,
  ) async {
    await _draw(
      tester,
      _single,
      name: 'single',
      expectDrawn: (window) {
        expect(factsOn(tester).map((row) => row.$1), const [
          'Codec',
          'Quality',
          'Duration',
          'Channels',
          'Size',
          'On this device',
          'Path',
        ]);
        expectTextsAt(
          tester,
          window == compactWindow
              ? const {
                  'Tin Lantern  ·  single': Offset(18, 108),
                  'No track or disc number: a single has no': Offset(18, 678),
                }
              : const {
                  'TRACK  ·  DISC': Offset(64, 574),
                  'None: a single has no album, so no track or disc number. '
                      'Type': Offset(
                    64,
                    600,
                  ),
                  'Path': Offset(662, 474),
                },
        );
      },
    );
  });
}

void _withoutBellTests() {
  testWidgets('without a bell Cancel and Edit stand where the approved compact '
      'page has them', (tester) async {
    await _draw(
      tester,
      infoState(),
      name: 'without_bell',
      windows: const [compactWindow],
      hasBell: false,
      expectDrawn: (_) => expectButtonsAt(tester, const {
        'Cancel': Rect.fromLTWH(180, 4, 100, 44),
        'Edit': Rect.fromLTWH(288, 4, 88, 44),
      }),
    );
  });
}

void _narrowTests() {
  testWidgets('where the buttons only just miss the room beside the bell, the '
      'title stands as high as on the approved page', (tester) async {
    await _draw(
      tester,
      infoState(),
      name: 'narrow',
      windows: const [Size(368, 844)],
      expectDrawn: (_) =>
          expectTextsAt(tester, const {'Night Drive': Offset(18, 108)}),
    );
  });
}

/// Of the fields that the approved page has, those before the two numbers: the
/// server gives these a longer name.
void _expectFields(WidgetTester tester, Size window) {
  final approved = approvedGetInfoForms.singleWhere(
    (form) => form.screen == window,
  );
  for (final (:frame, :label, :text) in [
    for (final field in approved.fields)
      if (field.label case final label?)
        if (label != 'Track' && label != 'Disc')
          (frame: field.frame, label: label, text: field.text),
  ]) {
    final field = fieldLabelled(label);
    expect(
      tester.getRect(field).bottomRight,
      offsetMoreOrLessEquals(frame.bottomRight, epsilon: 3),
      reason: label,
    );
    expect(shownIn(tester, field), text);
  }
}

void _expectCompactHead(WidgetTester tester) {
  expectButtonsAt(tester, const {'Back': Rect.fromLTWH(10, 4, 95.8, 44)});
  expectTextsAt(tester, const {
    'Night Drive': Offset(18, 108),
    'METADATA': Offset(18, 146),
  });
}

/// The approved page has one row in the place of three.
void _expectWide(WidgetTester tester) {
  const moreRows = 80.0;
  expectButtonsAt(tester, const {
    'Back': Rect.fromLTWH(40, 72, 103.6, 44),
    'Cancel': Rect.fromLTWH(972, 130, 120, 44),
    'Edit': Rect.fromLTWH(1104, 130, 112, 44),
    'Convert...': Rect.fromLTWH(1046, 522 + moreRows, 170, 44),
  });
  expectTextsAt(tester, const {
    'Night Drive': Offset(48, 143),
    'METADATA': Offset(50, 190),
    'INFO': Offset(662, 190),
    'Codec': Offset(662, 234),
    'FLAC': Offset(1180, 234),
    'Path': Offset(662, 474 + moreRows),
    'Convert this track to another format.': Offset(664, 534 + moreRows),
    'Update master file on server': Offset(664, 601 + moreRows),
    'Rewrites the tags in the master file on the server; it may move': Offset(
      664,
      640 + moreRows,
    ),
  });
}

/// Scrolls the page to its end.
Future<void> _scrollToEnd(WidgetTester tester) async {
  final page = tester.state<ScrollableState>(
    find
        .descendant(
          of: find.byType(GetInfoPage),
          matching: find.byType(Scrollable),
        )
        .first,
  );
  page.position.jumpTo(page.position.maxScrollExtent);
  await tester.pumpAndSettle();
}

/// How far the line that reads [text] is below the one that reads INFO.
double _belowInfo(WidgetTester tester, String text) =>
    linesReading(tester, text).last.top -
    linesReading(tester, 'INFO').single.top;

void _scrolledTests() {
  testWidgets('the end of a compact page has its parts as far apart as the '
      'approved page', (tester) async {
    await _draw(
      tester,
      infoState(),
      name: 'end',
      windows: const [compactWindow],
      prepare: () => _scrollToEnd(tester),
      expectDrawn: (_) {
        // The approved page has one row in the place of three, and no row for
        // the channels, the size, the device and the path. The device takes two
        // lines.
        const moreRows = 6 * 36.0 + 10;
        expect(_belowInfo(tester, 'Codec'), closeTo(42, 3));
        expect(_belowInfo(tester, 'Bitrate'), closeTo(78, 3));
        expect(
          _belowInfo(tester, 'Convert this track to another format.'),
          closeTo(156 + moreRows, 3),
        );
        expect(_belowInfo(tester, 'CONVERT...'), closeTo(199 + moreRows, 3));
      },
    );
  });

  testWidgets('the end of a compact page that is edited has the switch for '
      'the file on the server', (tester) async {
    await _draw(
      tester,
      infoState(edit: const {'title': 'Night'}, writesFile: true),
      name: 'editing_end',
      windows: const [compactWindow],
      prepare: () => _scrollToEnd(tester),
      expectDrawn: (_) =>
          expect(find.byType(Switch).hitTestable(), findsOneWidget),
    );
  });
}

void _factTests() {
  for (final (name, state, rows) in [
    ('unknown', infoState(facts: unknownFacts), 7),
    ('downloaded', infoState(facts: downloadedFacts), 9),
    ('no_convert', infoState(offersConvert: false), 9),
  ]) {
    testWidgets('the facts of a page in the state $name', (tester) async {
      await _draw(
        tester,
        state,
        name: name,
        windows: const [wideWindow],
        expectDrawn: (_) => expect(factsOn(tester), hasLength(rows)),
      );
    });
  }

  testWidgets('the page while the track is read', (tester) async {
    await _draw(
      tester,
      loadingInfo,
      name: 'loading',
      expectDrawn: (_) => expect(find.byType(TagForm), findsNothing),
    );
  });
}

const _artists = ['Mira Velde', 'Miranda Okafor', 'Mirage'];

void _editingTests() {
  testWidgets('the suggestions stand below the field that is typed in', (
    tester,
  ) async {
    await _draw(
      tester,
      infoState(edit: const {'artist': null}),
      name: 'suggestions',
      prepare: () async {
        final artist = fieldLabelled('Artist');
        await tester.showKeyboard(artist);
        await tester.pump();
        await typeIn(tester, artist, 'mir');
        await changeInfo(
          tester,
          infoState(
            edit: const {'artist': 'mir'},
            suggestions: (key: 'artist', texts: _artists),
          ),
        );
        await tester.pumpAndSettle();
      },
      expectDrawn: (_) {
        for (final name in _artists) {
          expect(targetNamed(name).hitTestable(), findsOneWidget);
        }
      },
    );
  });

  testWidgets('a field that was emptied stays empty', (tester) async {
    await _draw(
      tester,
      infoState(edit: const {'genre': null}),
      name: 'empty_field',
      windows: const [compactWindow],
      expectDrawn: (_) =>
          expect(shownIn(tester, fieldLabelled('Genre')), isEmpty),
    );
  });
}

void _savingTests() {
  testWidgets('Cancel and Save stand where the approved wide page has its two '
      'buttons, also while a save runs', (tester) async {
    await _draw(
      tester,
      infoState(edit: const {'title': 'Night Drive II'}, isSaving: true),
      name: 'saving',
      expectDrawn: (window) {
        if (window == compactWindow) return;
        expectButtonsAt(tester, const {
          'Cancel': Rect.fromLTWH(972, 130, 120, 44),
          'Save': Rect.fromLTWH(1104, 130, 112, 44),
        });
      },
    );
  });
}

void _toastTests() {
  final saved = infoState(stored: {...nightDrive, 'title': 'Night Drive II'});
  for (final (name, state, message, window) in [
    ('saved', saved, 'Saved', compactWindow),
    ('queued', saved, 'Saved — will sync when online', compactWindow),
    (
      'save_failed',
      infoState(edit: const {'title': 'Night Drive II'}),
      "Couldn't save the changes.",
      wideWindow,
    ),
  ]) {
    testWidgets('the page after a save that is $name', (tester) async {
      await _draw(
        tester,
        state,
        name: name,
        windows: [window],
        toast: ToastMessage(message),
        isOffline: name == 'queued',
        expectDrawn: (_) {
          expect(find.text(message).hitTestable(), findsOneWidget);
          expect(shownIn(tester, fieldLabelled('Title')), 'Night Drive II');
        },
      );
    });
  }
}

void _drop() {}

void _questionTests() {
  for (final (name, prompt, isSaving) in [
    ('discard', discardChangesPrompt(onConfirm: _drop), false),
    (
      'file_write',
      fileWritePrompt(files: 1, onConfirm: _drop, onCancel: _drop),
      true,
    ),
  ]) {
    testWidgets('the question $name over the page', (tester) async {
      await _draw(
        tester,
        infoState(
          edit: const {'title': 'Night Drive II'},
          isSaving: isSaving,
          writesFile: isSaving,
        ),
        name: name,
        prepare: () => _ask(tester, prompt),
        expectDrawn: (_) => expect(find.byType(Dialog), findsOneWidget),
      );
    });
  }
}

Future<void> _ask(WidgetTester tester, ConfirmPrompt prompt) async {
  final page = tester.element(find.byType(GetInfoPage));
  unawaited(
    Navigator.of(page, rootNavigator: true).push(
      ConfirmPromptRoute(
        area: PageFrameScope.panelAreaOf(page),
        prompt: prompt,
        onConfirm: _drop,
        onCancel: _drop,
      ),
    ),
  );
  await tester.pumpAndSettle();
}
