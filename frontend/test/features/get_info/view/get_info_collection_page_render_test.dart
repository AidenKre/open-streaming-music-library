import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/get_info/get_info.dart';
import 'package:frontend/features/get_info/get_info_viewmodel.dart';
import 'package:frontend/features/get_info/viewmodel/get_info_prompts.dart';
import 'package:frontend/models/app/confirm_prompt.dart';
import 'package:frontend/models/app/toast_message.dart';
import 'package:frontend/models/artist_merge_preview.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/ui/common/confirm_prompt.dart';
import 'package:frontend/ui/design/dialog.dart';
import 'package:frontend/ui/design/page_frame_scope.dart';

import '../../../helpers/app_fonts.dart';
import '../../../ui/shell/sample_app_frame.dart';
import 'get_info_collection_stage.dart';
import 'get_info_page_stage.dart' show compactWindow, factsOn, wideWindow;

/// The pages of an album and an artist in the frame of the app, with the sample
/// content of the approved pages.
void main() {
  setUpAll(loadAppFonts);

  _albumTests();
  _mixedTests();
  _artistTests();
  _mergeTests();
  _serverTests();
  _savingTests();
  _questionTests();
  _unknownSizeTests();
}

const _covers = {0, 1, 2, 3, 22};

Future<void> _draw(
  WidgetTester tester,
  GetInfoCollectionState state, {
  required String name,
  List<Size> windows = const [compactWindow, wideWindow],
  double textScale = 1,
  ToastMessage? toast,
  bool isOffline = false,
  Future<void> Function()? prepare,
  required void Function(Size window) expectDrawn,
}) => drawInSampleFrame(
  tester,
  collectionPage(scopeOf(state)),
  page: 'get_info_collection',
  name: name,
  windows: windows,
  textScale: textScale,
  covers: _covers,
  overrides: collectionFakes(state),
  toast: toast,
  isOffline: isOffline,
  prepare: (_) async => prepare?.call(),
  expectDrawn: expectDrawn,
);

void _albumTests() {
  testWidgets('the page of an album stands where the approved pages have it', (
    tester,
  ) async {
    await _draw(
      tester,
      albumState(),
      name: 'album',
      expectDrawn: (window) => expectTextsAt(
        tester,
        window == compactWindow
            ? const {
                'Salt and Signal  ·  Mira Velde': Offset(18, 108),
                'ALBUM METADATA': Offset(18, 146),
                'Applies to all 11 tracks': Offset(48, 184),
                'and track number.': Offset(18, 565),
                'INFO': Offset(18, 600),
              }
            : const {
                'Salt and Signal  ·  Mira Velde': Offset(48, 143),
                'ALBUM METADATA': Offset(50, 190),
                'Applies to all 11 tracks': Offset(80, 230),
                "change one track, open that track's Get info.": Offset(
                  50,
                  537,
                ),
                'INFO': Offset(662, 190),
                'Tracks': Offset(662, 234),
                'Convert all 11 tracks to another format.': Offset(664, 494),
                'Update master files on server': Offset(664, 561),
              },
      ),
    );
  });
}

void _mixedTests() {
  for (final scale in [1.0, 1.3]) {
    testWidgets('a genre that differs among the tracks is shown whole, at '
        '${scale}x', (tester) async {
      const text = 'Tracks have multiple genres: Electronic, Ambient, Folk';
      await _draw(
        tester,
        albumState(mixed: multipleGenres),
        name: 'album_mixed',
        windows: scale == 1
            ? const [compactWindow, wideWindow]
            : const [compactWindow],
        textScale: scale,
        expectDrawn: (window) {
          final shown = find.text(text);
          expect(shown, findsOneWidget);
          expect(
            tester.getSize(shown).height,
            window == compactWindow ? greaterThan(30) : lessThan(30),
          );
          if (window == compactWindow && scale == 1) {
            expectTextsAt(tester, const {'type one here.': Offset(18, 495)});
          }
        },
      );
    });
  }
}

void _artistTests() {
  testWidgets('the page of an artist stands where the approved pages have it', (
    tester,
  ) async {
    await _draw(
      tester,
      artistState(),
      name: 'artist',
      expectDrawn: (window) => expectTextsAt(
        tester,
        window == compactWindow
            ? const {
                'ARTIST': Offset(18, 146),
                'Renames the artist on 56 tracks': Offset(48, 184),
                'On 5 albums and 7 singles.': Offset(18, 336),
                'INFO': Offset(18, 369),
              }
            : const {
                'ARTIST': Offset(50, 190),
                'WHERE THE NAME CHANGES': Offset(50, 380),
                'Paper Hearts': Offset(100, 468),
              },
      ),
    );
  });
}

final _merge = ArtistMergePreview(
  into: const ArtistScope(artistId: 5),
  intoName: 'Halcyon Pier',
  changedTracks: 56,
  movedAlbums: 5,
  movedSingles: 7,
  tracksAfterwards: 110,
  renamedAlbums: const [
    RenamedAlbum(
      albumId: 1,
      oldName: 'Night Glass',
      newName: 'Night Glass (Mira Velde)',
    ),
  ],
);

void _drop() {}

Future<void> _ask(WidgetTester tester, ConfirmPrompt prompt) async {
  final page = tester.element(find.byType(GetInfoCollectionPage));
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

void _mergeTests() {
  testWidgets('the question of a merge over the page of the artist', (
    tester,
  ) async {
    await _draw(
      tester,
      artistState(edit: const {'artist': 'Halcyon Pier'}),
      name: 'merge',
      prepare: () => _ask(
        tester,
        mergePrompt(
          _merge,
          oldName: 'Mira Velde',
          onConfirm: _drop,
          onCancel: _drop,
        ),
      ),
      expectDrawn: (_) => expect(find.byType(Dialog), findsOneWidget),
    );
  });
}

void _serverTests() {
  for (final (state, window) in [
    (albumState(isServerSaving: true, serverProgress: 0.4), compactWindow),
    (artistState(isServerSaving: true, serverProgress: 0.4), wideWindow),
  ]) {
    testWidgets('the server is still saving, ${window.width} wide', (
      tester,
    ) async {
      await _draw(
        tester,
        state,
        name: 'server_saving',
        windows: [window],
        expectDrawn: (_) => expect(
          find.text('The server is saving the changes.'),
          findsOneWidget,
        ),
      );
    });
  }
}

void _savingTests() {
  for (final (name, state, window) in [
    (
      'saving_album',
      albumState(edit: const {'genre': 'Folk'}, isSaving: true),
      wideWindow,
    ),
    (
      'saving_artist',
      artistState(edit: const {'artist': 'Mira'}, isSaving: true),
      compactWindow,
    ),
  ]) {
    testWidgets('the page while $name', (tester) async {
      await _draw(
        tester,
        state,
        name: name,
        windows: [window],
        expectDrawn: (_) {
          if (window == compactWindow) return;
          expectButtonsAt(tester, const {
            'Cancel': Rect.fromLTWH(972, 130, 120, 44),
            'Save': Rect.fromLTWH(1104, 130, 112, 44),
          });
        },
      );
    });
  }

  for (final (name, state, window) in [
    ('queued_album', albumState(), compactWindow),
    ('queued_artist', artistState(), wideWindow),
  ]) {
    testWidgets('the page after a save that waits, $name', (tester) async {
      const message = 'Saved — will sync when online';
      await _draw(
        tester,
        state,
        name: name,
        windows: [window],
        toast: const ToastMessage(message),
        isOffline: true,
        expectDrawn: (_) =>
            expect(find.text(message).hitTestable(), findsOneWidget),
      );
    });
  }
}

void _questionTests() {
  for (final (name, state, prompt) in [
    (
      'discard_album',
      albumState(edit: const {'genre': 'Folk'}),
      discardChangesPrompt(onConfirm: _drop),
    ),
    (
      'discard_artist',
      artistState(edit: const {'artist': 'Mira'}),
      discardChangesPrompt(onConfirm: _drop),
    ),
    (
      'file_write_album',
      albumState(edit: const {'genre': 'Folk'}, writesFile: true),
      fileWritePrompt(files: 11, onConfirm: _drop, onCancel: _drop),
    ),
  ]) {
    testWidgets('the question $name over the page', (tester) async {
      await _draw(
        tester,
        state,
        name: name,
        windows: const [compactWindow],
        prepare: () => _ask(tester, prompt),
        expectDrawn: (_) => expect(find.byType(Dialog), findsOneWidget),
      );
    });
  }
}

void _unknownSizeTests() {
  for (final (name, state) in [
    ('unknown_size_album', albumState(facts: albumFacts(serverBytes: null))),
    ('unknown_size_artist', artistState(facts: artistFacts(serverBytes: null))),
  ]) {
    testWidgets('the page with a size that is not known, $name', (
      tester,
    ) async {
      await _draw(
        tester,
        state,
        name: name,
        windows: const [wideWindow],
        expectDrawn: (_) => expect(
          factsOn(tester).map((row) => row.$1),
          isNot(contains('Size')),
        ),
      );
    });
  }
}
