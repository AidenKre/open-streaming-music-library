import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/album/album.dart';
import 'package:frontend/models/app/confirm_prompt.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/effects_queue.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/playback/playback_issue_bus.dart';
import 'package:frontend/services/settings_service.dart';
import 'package:frontend/ui/design/dialog.dart' as osml;
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/toast.dart';
import 'package:frontend/ui/design/tokens.dart';
import 'package:frontend/ui/session_controller.dart';
import 'package:frontend/ui/shell/app_frame.dart';
import 'package:frontend/ui/shell/detail_pages.dart';

import '../../helpers/frame_parts.dart';
import '../../helpers/pump_app.dart';
import '../../helpers/signed_in_app.dart';
import 'signed_in_stage.dart';

late SignedInStage _stage;

/// What the app root does around the session: problems of the playback, the
/// theme, and the icons of the status bar.
void main() {
  _stage = SignedInStage();
  _playbackProblemTests();
  _themeTests();
  _statusBarTests();
}

void _playbackProblemTests() {
  testWidgets('a source that fails shows one toast during a session, and none '
      'after the sign-out', (tester) async {
    await _stage.show(tester, home: signInGate());
    final scope = scopeOf(tester);
    final told = <int, String>{};
    scope.listen(effectsQueueProvider, (_, queue) {
      for (final QueuedEffect(:id, :effect) in queue) {
        if (effect case ToastEffect(:final toast)) told[id] = toast.message;
      }
    });
    Future<void> fail() async {
      scope
          .read(playbackIssueBusProvider)
          .publish(const PlaybackSourceFailed('d1', SourceFailureKind.unknown));
      await tester.pumpAndSettle();
    }

    await fail();
    const words = 'Playback of Kept Song failed. The reason is not known.';
    expect(told.values, [words]);
    expect(find.widgetWithText(Toast, words), findsOneWidget);

    _stage.session.set(SessionPhase.serverAddress);
    await tester.pumpAndSettle();
    expect(find.byType(AppFrame), findsNothing);
    await fail();
    expect(told, hasLength(1));

    _stage.session.set(SessionPhase.live);
    await tester.pumpAndSettle();
    await fail();
    expect(told.values, [words, words]);
    await teardownTree(tester);
  });
}

OsmlTokens _tokensAt(WidgetTester tester, Finder place) =>
    OsmlTheme.of(tester.element(place));

Future<void> _choose(WidgetTester tester, AppThemeChoice theme) async {
  unawaited(
    scopeOf(tester).read(settingsProvider.notifier).set(Setting.theme, theme),
  );
  await tester.pumpAndSettle();
}

void _themeTests() {
  testWidgets('another theme changes the tokens of the frame, of what is above '
      'it and of a question, with no new sign-in and the same page open', (
    tester,
  ) async {
    await _stage.show(tester, home: signInGate());
    await tapFrameTab(tester, 'Library');
    await tester.tap(find.text('Downloaded Artist'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Kept Album'));
    await tester.pumpAndSettle();
    final frame = find.byType(AppFrame);
    final page = tester.element(find.byType(AlbumPage));
    expect(_tokensAt(tester, frame), same(OsmlTokens.dark));

    await _choose(tester, AppThemeChoice.light);
    expect(_tokensAt(tester, frame), same(OsmlTokens.light));
    expect(tester.element(find.byType(AlbumPage)), same(page));
    expect(_stage.session.calls, ['start', 'activated']);

    scopeOf(tester)
        .read(promptCommandsProvider)
        .publish(
          ConfirmPrompt(
            title: 'Delete?',
            body: 'It is gone for good.',
            confirmLabel: 'Delete',
            onConfirm: () {},
            onCancel: () {},
          ),
        );
    await tester.pumpAndSettle();
    final question = find.byType(osml.Dialog);
    expect(_tokensAt(tester, question), same(OsmlTokens.light));

    await _choose(tester, AppThemeChoice.dark);
    expect(_tokensAt(tester, frame), same(OsmlTokens.dark));
    await teardownTree(tester);
  });
}

void _statusBarTests() {
  for (final (theme, icons) in const [
    (AppThemeChoice.dark, Brightness.light),
    (AppThemeChoice.light, Brightness.dark),
  ]) {
    testWidgets('in the ${theme.name} theme the status bar has ${icons.name} '
        'icons over the frame, also after Back from an old page, and dark ones '
        'over that page and once signed out', (tester) async {
      void expectIcons(Brightness color) =>
          expect(SystemChrome.latestStyle?.statusBarIconBrightness, color);

      await _stage.show(
        tester,
        safeArea: const EdgeInsets.only(top: 47),
        home: signInGate(),
      );
      await _choose(tester, theme);
      expectIcons(icons);

      effectsOf(tester).open(const OpenArtist(ArtistScope(artistId: 1)));
      await tester.pumpAndSettle();
      expect(find.byType(ArtistDetailPage), findsOneWidget);
      expectIcons(Brightness.dark);

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byType(ArtistDetailPage), findsNothing);
      expectIcons(icons);

      _stage.session.set(SessionPhase.serverAddress);
      await tester.pumpAndSettle();
      expect(find.byType(AppFrame), findsNothing);
      expectIcons(Brightness.dark);
      await teardownTree(tester);
    });
  }
}
