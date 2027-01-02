import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/get_info/get_info.dart';
import 'package:frontend/features/get_info/get_info_viewmodel.dart';
import 'package:frontend/models/editable_fields.dart';
import 'package:frontend/ui/common/tag_form.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/switch.dart';

import '../../../helpers/app_fonts.dart';
import '../../../helpers/text_fields.dart';
import '../../../ui/common/approved_tag_forms.dart' show nightDrive;
import '../../../ui/common/tag_form_stage.dart' show fieldLabelled;
import '../../../ui/design/buttons.dart' show buttonNamed;
import '../fake_get_info_commands.dart';
import 'get_info_page_stage.dart';

/// What the page says of a track, what it offers, and which command each part
/// sends.
void main() {
  setUpAll(loadAppFonts);

  _factTests();
  _viewOnlyTests();
  _restTests();
  _numberAndPathTests();
  _editTests();
  _turnTests();
  _savingTests();
  _fileWriteTests();
  _convertTests();
  _backTests();
  _singleTests();
}

void _factTests() {
  testWidgets('the file on the server and the download have a row each, with '
      'its own size', (tester) async {
    await showInfo(tester, infoState(facts: downloadedFacts));
    expect(factsOn(tester), const [
      ('Codec', 'FLAC'),
      ('Bitrate', '960 kbps'),
      ('Sample rate', '44.1 kHz'),
      ('Bit depth', '16 bit'),
      ('Duration', '4:12'),
      ('Channels', '2 (stereo)'),
      ('Size', '30 MB'),
      ('On this device', 'Downloaded · 192 kbps · 6.0 MB'),
      ('Path', '/music/Night Drive.m4a'),
    ]);
  });

  testWidgets('a size and a bit depth that are not known have no row, and any '
      'other unknown value says so', (tester) async {
    await showInfo(tester, infoState(facts: unknownFacts));
    expect(factsOn(tester), const [
      ('Codec', 'Unknown'),
      ('Bitrate', 'Unknown'),
      ('Sample rate', 'Unknown'),
      ('Duration', 'Unknown'),
      ('Channels', 'Unknown'),
      ('On this device', 'Streamed, not downloaded'),
    ]);
  });

  testWidgets('a damaged download is not called streamed', (tester) async {
    const facts = GetInfoFacts(
      codec: null,
      bitrateKbps: null,
      sampleRateHz: null,
      bitDepth: null,
      length: null,
      channels: null,
      serverBytes: null,
      isOnDevice: false,
      isDownloadDamaged: true,
      deviceBytes: 400,
      deviceQuality: null,
      path: '/music/a.flac',
    );
    await showInfo(tester, infoState(facts: facts));
    expect(
      factsOn(tester),
      containsAllInOrder(const [
        ('On this device', 'Downloaded, but the file looks damaged'),
        ('Path', '/music/a.flac'),
      ]),
    );
  });

  testWidgets('a bitrate that is really 0 is shown, and a download of an '
      'unknown size and quality is only named', (tester) async {
    const facts = GetInfoFacts(
      codec: 'FLAC',
      bitrateKbps: 0,
      sampleRateHz: 48000,
      bitDepth: 24,
      length: Duration(hours: 1, seconds: 5),
      channels: 6,
      serverBytes: 0,
      isOnDevice: true,
      deviceBytes: null,
      deviceQuality: null,
      path: '/music/a.flac',
    );
    await showInfo(tester, infoState(facts: facts));
    expect(factsOn(tester), const [
      ('Codec', 'FLAC'),
      ('Bitrate', '0 kbps'),
      ('Sample rate', '48 kHz'),
      ('Bit depth', '24 bit'),
      ('Duration', '1:00:05'),
      ('Channels', '6'),
      ('Size', '0 bytes'),
      ('On this device', 'Downloaded'),
      ('Path', '/music/a.flac'),
    ]);
  });
}

bool _canPress(WidgetTester tester, String label) {
  final button = tester.widget<Button>(buttonNamed(label));
  return button.enabled && !button.isBusy;
}

TagForm _form(WidgetTester tester) => tester.widget(find.byType(TagForm));

void _viewOnlyTests() {
  testWidgets('a page that is not edited has its tags in fields that cannot be '
      'typed in, and offers Edit', (tester) async {
    final commands = await showInfo(tester, infoState());
    expect(shownIn(tester, fieldLabelled('Album')), 'Salt and Signal');
    expect(_form(tester).isReadOnly, isTrue);
    expect(buttonNamed('Save'), findsNothing);

    await tester.tap(buttonNamed('Edit'));
    expect(commands.calls, ['edit']);
  });

  testWidgets('without a tag that can be edited the page has only the facts', (
    tester,
  ) async {
    for (final width in const [390.0, 1280.0]) {
      await showInfo(tester, infoState(tags: const []), width: width);
      expect(factsOn(tester), hasLength(8));
      expect(buttonNamed('Edit'), findsNothing);
      expect(buttonNamed('Cancel'), findsNothing);
      expect(find.bySemanticsLabel('Metadata'), findsNothing);
      expect(find.byType(Switch), findsNothing);
    }
  });
}

void _editTests() {
  testWidgets('what is typed is sent with its tag, and the suggestions stand '
      'below that field', (tester) async {
    final commands = await showInfo(
      tester,
      infoState(
        edit: const {'artist': 'M'},
        suggestions: (key: 'artist', texts: const ['Mirage']),
      ),
    );
    final artist = fieldLabelled('Artist');
    expect(shownIn(tester, artist), 'M');
    await tester.showKeyboard(artist);
    await tester.pump();
    await typeIn(tester, artist, 'i');
    await tester.pumpAndSettle();
    expect(commands.calls, ['artist: Mi']);

    await tester.tap(find.text('Mirage'));
    expect(commands.calls, ['artist: Mi', 'artist: Mirage']);
  });

  testWidgets('Cancel and Save are offered while the page is edited', (
    tester,
  ) async {
    for (final width in const [390.0, 1280.0]) {
      final commands = await showInfo(
        tester,
        infoState(edit: const {}),
        width: width,
      );
      expect(buttonNamed('Edit'), findsNothing);
      await tester.tap(buttonNamed('Cancel'));
      await tester.tap(buttonNamed('Save'));
      expect(commands.calls, ['cancel', 'save'], reason: '$width');
    }
  });
}

void _turnTests() {
  testWidgets('a window that gets wide and narrow again while a tag is typed '
      'leaves the caret, the focus and the keyboard in its field', (
    tester,
  ) async {
    final commands = await showInfo(
      tester,
      infoState(stored: const {'artist': 'Mira Velde'}, edit: const {}),
    );
    final artist = fieldLabelled('Artist');
    await tester.showKeyboard(artist);
    tester.testTextInput.updateEditingValue(
      const TextEditingValue(
        text: 'Mira Velde',
        selection: TextSelection.collapsed(offset: 4),
      ),
    );
    await tester.pump();

    for (final (width, letter, text, caret) in const [
      (1280.0, 'n', 'Miran Velde', 5),
      (390.0, 'd', 'Mirand Velde', 6),
      (1000.0, 'a', 'Miranda Velde', 7),
    ]) {
      tester.view.physicalSize = Size(width, 2400);
      await tester.pump();
      expect(tester.testTextInput.isVisible, isTrue, reason: '$width');

      await typeIn(tester, artist, letter);
      expect(commands.calls.last, 'artist: $text');
      await changeInfo(tester, infoState(edit: {'artist': text}));
      expect(shownIn(tester, artist), text);
      expect(caretIn(tester, artist), caret);
    }
  });
}

void _savingTests() {
  testWidgets('while a save runs nothing can be typed, turned, cancelled or '
      'saved again', (tester) async {
    await showInfo(
      tester,
      infoState(edit: const {'title': 'Night'}, isSaving: true),
    );
    expect(_form(tester).isReadOnly, isTrue);
    expect(tester.widget<Button>(buttonNamed('Save')).isBusy, isTrue);
    expect(_canPress(tester, 'Cancel'), isFalse);
    expect(tester.widget<Switch>(find.byType(Switch)).enabled, isFalse);
  });
}

void _fileWriteTests() {
  testWidgets('the switch for the file on the server shows what is set, and '
      'sends the other', (tester) async {
    for (final isOn in const [false, true]) {
      final commands = await showInfo(
        tester,
        infoState(edit: const {}, writesFile: isOn),
      );
      expect(tester.widget<Switch>(find.byType(Switch)).isOn, isOn);
      await tester.tap(find.byType(Switch));
      expect(commands.calls, ['writes the file: ${!isOn}']);
    }
  });
}

void _restTests() {
  testWidgets('while nothing is edited Cancel and the switch of a wide page '
      'are drawn as ones that can be used', (tester) async {
    await showInfo(tester, infoState());
    expect(_canPress(tester, 'Cancel'), isTrue);
    expect(find.byType(Switch), findsNothing);

    await showInfo(tester, infoState(), width: 1280);
    expect(_canPress(tester, 'Cancel'), isTrue);
    expect(tester.widget<Switch>(find.byType(Switch)).enabled, isTrue);
  });
}

void _numberAndPathTests() {
  testWidgets('Track and Disc read with their totals until the page is edited, '
      'and hold the bare number while it is', (tester) async {
    List<String> shown() => [
      for (final label in const ['Track', 'Disc'])
        shownIn(tester, fieldLabelled(label)),
    ];

    await showInfo(tester, infoState());
    expect(shown(), ['2 of 11', '1 of 1']);

    await showInfo(tester, infoState(edit: const {}));
    expect(shown(), ['2', '1']);

    await showInfo(
      tester,
      infoState(edit: const {'track_number': 7}, isSaving: true),
    );
    expect(shown(), ['7', '1']);

    await showInfo(tester, infoState(trackTotal: null, discTotal: 2));
    expect(shown(), ['2', '1 of 2']);
  });

  testWidgets('a track that is only streamed has no Path row', (tester) async {
    await showInfo(tester, infoState());
    expect(factsOn(tester).last.$1, 'On this device');
  });
}

void _convertTests() {
  testWidgets('Convert and its sentence are there only where it is offered', (
    tester,
  ) async {
    const sentence = 'Convert this track to another format.';
    final commands = await showInfo(tester, infoState());
    expect(find.text(sentence), findsOneWidget);
    await tester.tap(buttonNamed('Convert...'));
    expect(commands.calls, ['convert']);

    await showInfo(tester, infoState(offersConvert: false));
    expect(find.text(sentence), findsNothing);
    expect(buttonNamed('Convert...'), findsNothing);
  });
}

/// Shows the page in [state] on top of another one.
Future<FakeGetInfoCommands> _showOnTop(
  WidgetTester tester,
  GetInfoState state,
) async {
  final commands = await showInfo(
    tester,
    state,
    home: const Text('page below'),
  );
  final navigator = tester.state<NavigatorState>(find.byType(Navigator));
  navigator
      .push(PageRouteBuilder<void>(pageBuilder: (_, _, _) => infoPage()))
      .ignore();
  await tester.pumpAndSettle();
  return commands;
}

void _backTests() {
  for (final (what, state) in [
    ('changes are not saved', infoState(edit: const {'title': 'Night'})),
    ('a save runs', infoState(edit: const {}, isSaving: true)),
  ]) {
    testWidgets('while $what the page is asked before Back leaves it', (
      tester,
    ) async {
      final commands = await _showOnTop(tester, state);
      commands.staysOnBack = true;
      await tester.tap(buttonNamed('Back'));
      await tester.pumpAndSettle();
      expect(commands.calls, ['back']);
      expect(find.byType(GetInfoPage), findsOneWidget);
    });
  }

  testWidgets('with nothing to lose the page can be left by a swipe, and Back '
      'asks nothing', (tester) async {
    final commands = await _showOnTop(tester, infoState(edit: const {}));
    final route = ModalRoute.of(tester.element(find.byType(GetInfoPage)))!;
    expect(route.popDisposition, RoutePopDisposition.pop);
    await tester.tap(buttonNamed('Back'));
    await tester.pumpAndSettle();
    expect(commands.calls, isEmpty);
    expect(find.byType(GetInfoPage), findsNothing);
  });
}

void _singleTests() {
  testWidgets('a single has its audio in one row, with the bitrate where the '
      'file has no bit depth, and without what is not known', (tester) async {
    const lossy = GetInfoFacts(
      codec: 'AAC',
      bitrateKbps: 256,
      sampleRateHz: 44100,
      bitDepth: null,
      length: null,
      channels: null,
      serverBytes: null,
      isOnDevice: false,
      deviceBytes: null,
      deviceQuality: null,
      path: null,
    );
    for (final (facts, quality) in [
      (streamedFacts, 'FLAC · 16 bit · 44.1 kHz'),
      (lossy, 'AAC · 256 kbps · 44.1 kHz'),
      (unknownFacts, 'Unknown'),
    ]) {
      await showInfo(tester, infoState(isSingle: true, facts: facts));
      final rows = factsOn(tester);
      expect(rows[1], ('Quality', quality));
      expect(
        rows.map((row) => row.$1),
        isNot(anyOf(contains('Bitrate'), contains('Sample rate'))),
      );
    }
  });

  testWidgets('a single says that it is one, what stands in the fields it has '
      'no value for, and why it has no numbers', (tester) async {
    final tags = [
      for (final tag in defaultEditableTrackFields)
        if (tag.key != 'track_number' && tag.key != 'disc_number') tag,
    ];
    final state = infoState(
      isSingle: true,
      tags: tags,
      stored: {...nightDrive, 'album': null, 'date': null},
    );
    await showInfo(tester, state);
    expect(find.text('Night Drive  ·  single'), findsOneWidget);
    expect(tester.widget<TagForm>(find.byType(TagForm)).hints, const {
      'album': 'No album',
      'date': 'unknown',
    });
    expect(
      find.text(
        'No track or disc number: a single has no album. Type an album name '
        'to move it into that album.',
      ),
      findsOneWidget,
    );

    await showInfo(tester, state, width: 1280);
    expect(
      find.text(
        'None: a single has no album, so no track or disc number. Type an '
        'album name to move it into that album.',
      ),
      findsOneWidget,
    );
  });
}
