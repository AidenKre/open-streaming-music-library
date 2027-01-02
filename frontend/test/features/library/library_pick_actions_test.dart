import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/downloads/downloads_viewmodel.dart';
import 'package:frontend/features/library/library_viewmodel.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/destination_payloads.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/media_kind.dart';

import '../../helpers/run_async_until.dart';
import '../../helpers/short_timers.dart';
import '../../helpers/shown_states.dart';
import 'library_page_harness.dart';

const _notQueued = "Couldn't queue the downloads.";

/// The page in a pick for [purpose] with the album Moth picked, whose track
/// 'Dust' is on the device. The Downloaded filter was on before if
/// [wasFiltered].
Future<LibraryPageHarness> _picked(
  PickPurpose purpose, {
  bool wasFiltered = false,
}) async {
  final h = await LibraryPageHarness.create();
  await h.open();
  if (wasFiltered) h.commands.pressDownloaded();
  h.commands.openWith(OpenLibrary(pick: purpose));
  await h.pick(MediaKind.albums, ['Moth']);
  return h;
}

extension on LibraryPageHarness {
  DownloadQualityCommands get quality =>
      container.read(downloadQualityCommandsProvider);

  /// Presses the chevron and waits for the question. Gives the tracks it is
  /// about.
  Future<List<String>> question() async {
    commands.pressDownloadPickedQuality();
    final prompt = await container.shows(
      downloadQualityPromptProvider,
      (prompt) => prompt != null,
      describe: (_) => 'no question',
    );
    return _uuidsOf((prompt!.purpose as DownloadInQuality).scope);
  }

  /// Waits until nothing is under way, and expects that the pick is as it was.
  Future<void> staysPicked() async {
    await shows((state) => !state.isBusy);
    expect(state.mode, isA<PickMode>());
    expect(state.selectedIds, {'23'});
  }
}

List<String> _uuidsOf(LibraryScope scope) => [
  for (final track in (scope as TracksScope).tracks) track.uuidId,
];

void main() {
  _endTests();
  _downloadTests();
  _qualityTests();
  _convertTests();
  _failureTests();
  _goneTests();
  _cancelledTests();
}

void _endTests() {
  for (final (name, purpose, end)
      in <(String, PickPurpose, Future<void> Function(LibraryPageHarness))>[
        (
          'Cancel',
          PickPurpose.download,
          (h) async => h.commands.pressCancelPick(),
        ),
        (
          'Download',
          PickPurpose.download,
          (h) async => h.commands.pressDownloadPicked(),
        ),
        (
          'another quality',
          PickPurpose.download,
          (h) async {
            await h.question();
            h.quality.chooseQuality('128');
          },
        ),
        (
          'Convert',
          PickPurpose.convert,
          (h) async => h.commands.pressConvertPicked(),
        ),
      ]) {
    for (final wasFiltered in [true, false]) {
      test(
        '$name ends the pick, with the Downloaded filter '
        '${wasFiltered ? 'on' : 'off'} as before',
        withoutShortWaits(() async {
          final h = await _picked(purpose, wasFiltered: wasFiltered);
          h.commands.pressPickFilter();
          await end(h);
          final state = await h.shows((state) => state.mode is BrowseMode);
          expect(state.isDownloadedOnly, wasFiltered);
          expect(state.picked.counts, isEmpty);
          expect(state.selectedIds, isEmpty);
          await h.showsRows(wasFiltered ? ['Moth'] : ['Zinc', 'Moth', 'Air']);
        }),
      );
    }
  }
}

void _downloadTests() {
  test(
    'Download pressed twice queues the picks once in the default quality, and '
    'the pick stays until they are queued',
    withoutShortWaits(() async {
      final h = await _picked(PickPurpose.download);
      await h.pick(MediaKind.tracks, ['Ember', 'Glow']);
      final gate = Completer<void>();
      h.actions.downloadGate = gate.future;
      h.commands
        ..pressDownloadPicked()
        ..pressDownloadPicked()
        ..pressDownloadPickedQuality();
      await turnsUntil(() => h.actions.calls.isNotEmpty, reason: 'a download');
      expect(h.state.mode, const PickMode(PickPurpose.download));
      expect(h.state.isBusy, isTrue);
      gate.complete();
      await h.shows((state) => state.mode is BrowseMode && !state.isBusy);
      expect(h.actions.calls, ['download tracks(m2,m1,z1)']);
      expect(h.toasts, ['Downloads queued.']);
    }),
  );

  test(
    'with the filter on only the tracks that pass it are downloaded',
    withoutShortWaits(() async {
      final h = await _picked(PickPurpose.download);
      h.commands
        ..pressPickFilter()
        ..pressDownloadPicked();
      await h.shows((state) => state.mode is BrowseMode);
      expect(h.actions.calls, ['download tracks(m1)']);
    }),
  );
}

void _qualityTests() {
  test(
    'a chosen quality downloads the picks in it at once; without one nothing '
    'changes',
    withoutShortWaits(() async {
      final h = await _picked(PickPurpose.download);
      expect(await h.question(), ['m2', 'm1']);
      h.quality.cancelQuality();
      await h.staysPicked();
      expect(h.actions.calls, isEmpty);
      expect(h.toasts, isEmpty);

      await h.question();
      h.quality.chooseQuality('128');
      await h.shows((state) => state.mode is BrowseMode);
      expect(h.actions.calls, ['downloadAtQuality tracks(m2,m1) 128']);
      expect(h.toasts, ['Downloads queued.']);
    }),
  );
}

void _convertTests() {
  test(
    'Convert opens the conversion of the picked tracks, each once',
    withoutShortWaits(() async {
      final h = await _picked(PickPurpose.convert);
      await h.pick(MediaKind.tracks, ['Dust', 'Beam']);
      h.commands
        ..pressConvertPicked()
        ..pressConvertPicked();
      await h.shows((state) => state.mode is BrowseMode);
      final convert = h.destinations.single as OpenConvert;
      expect(_uuidsOf(convert.scope), ['m2', 'm1', 's2']);
    }),
  );
}

void _failureTests() {
  test(
    'a download that fails, or cannot be read, is told and the pick stays',
    withoutShortWaits(() async {
      final h = await _picked(PickPurpose.download);
      h.actions.downloadError = StateError('disk');
      h.commands.pressDownloadPicked();
      await turnsUntil(() => h.toasts.length == 1, reason: 'the first failure');
      await h.staysPicked();

      await h.question();
      h.quality.chooseQuality('320');
      await turnsUntil(() => h.toasts.length == 2, reason: 'the second one');
      await h.staysPicked();

      h.reads.areMembersFailing = true;
      h.commands.pressDownloadPickedQuality();
      await turnsUntil(() => h.toasts.length == 3, reason: 'the third one');
      await h.staysPicked();
      expect(h.toasts, [_notQueued, _notQueued, _notQueued]);
      expect(h.container.read(downloadQualityPromptProvider), isNull);
    }),
  );

  test(
    'picks to convert that cannot be read are told and stay, and with nothing '
    'picked Convert does nothing',
    withoutShortWaits(() async {
      final h = await _picked(PickPurpose.convert);
      h.reads.areMembersFailing = true;
      h.commands.pressConvertPicked();
      await turnsUntil(() => h.toasts.isNotEmpty, reason: 'a failure');
      expect(h.toasts, ['Could not start the conversion.']);
      await h.staysPicked();

      h.reads.areMembersFailing = false;
      await h.pick(MediaKind.albums, ['Moth']);
      h.commands.pressConvertPicked();
      expect(h.state.isBusy, isFalse);
      expect(h.destinations, isEmpty);
    }),
  );
}

/// The actions that read the picked tracks before they open something.
final _openingActions = <(String, PickPurpose, void Function(LibraryCommands))>[
  (
    'another quality',
    PickPurpose.download,
    (commands) => commands.pressDownloadPickedQuality(),
  ),
  ('Convert', PickPurpose.convert, (commands) => commands.pressConvertPicked()),
];

void _goneTests() {
  for (final (name, purpose, press) in _openingActions) {
    test(
      'after $name nothing is asked or opened when the picked tracks have left '
      'the library by the time they are read, and the page still picks',
      withoutShortWaits(() async {
        final h = await _picked(purpose);
        final gate = Completer<void>();
        h.reads.membersGate = gate.future;
        press(h.commands);
        await h.removeFromLibrary(['m1', 'm2']);
        gate.complete();
        await h.shows((state) => !state.isBusy);
        expect(h.container.read(downloadQualityPromptProvider), isNull);
        expect(h.destinations, isEmpty);
        expect(h.state.mode, PickMode(purpose));
      }),
    );
  }
}

void _cancelledTests() {
  for (final (name, purpose, press) in _openingActions) {
    test(
      'after $name, a pick cancelled while its tracks are read asks and opens '
      'nothing, and the next pick goes on',
      withoutShortWaits(() async {
        final h = await _picked(purpose);
        final gate = Completer<void>();
        h.reads.membersGate = gate.future;
        press(h.commands);
        h.commands
          ..pressCancelPick()
          ..openWith(OpenLibrary(pick: purpose));
        expect(h.state.isBusy, isTrue);
        gate.complete();
        await h.shows((state) => !state.isBusy);
        await h.container.pump();
        expect(h.container.read(downloadQualityPromptProvider), isNull);
        expect(h.destinations, isEmpty);
        expect(h.state.mode, PickMode(purpose));
      }),
    );
  }

  test(
    'a download queued after Cancel does not end the pick that was opened '
    'since',
    withoutShortWaits(() async {
      final h = await _picked(PickPurpose.download);
      final gate = Completer<void>();
      h.actions.downloadGate = gate.future;
      h.commands.pressDownloadPicked();
      await turnsUntil(() => h.actions.calls.isNotEmpty, reason: 'a download');
      h.commands
        ..pressCancelPick()
        ..openWith(const OpenLibrary(pick: PickPurpose.download));
      gate.complete();
      await h.shows((state) => !state.isBusy);
      expect(h.state.mode, const PickMode(PickPurpose.download));
    }),
  );
}
