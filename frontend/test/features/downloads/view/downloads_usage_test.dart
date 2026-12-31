import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/downloads_usage.dart';
import 'package:frontend/ui/design/progress_bar.dart';

import '../../../helpers/app_fonts.dart';
import 'changed_downloads_samples.dart';
import 'downloads_page_stage.dart';

/// What the page says of the room that the downloads take.
void main() {
  setUpAll(loadAppFonts);

  _wideTests();
  _compactTests();
}

const _withoutSize = DownloadsUsage(trackCount: 70, bytes: null, quality: null);
const _none = DownloadsUsage(trackCount: 0, bytes: 0, quality: null);

Future<void> _show(
  WidgetTester tester,
  DownloadsUsage? usage, {
  int? volumeBytes = approvedVolumeBytes,
  required double width,
}) => showDownloads(
  tester,
  downloadsState(usage: usage, volumeBytes: volumeBytes),
  width: width,
);

void _wideTests() {
  testWidgets('a wide page shows the room, its bar and the tracks, and leaves '
      'out what is not known', (tester) async {
    for (final (usage, volumeBytes, room, bars, tracks) in const [
      (
        approvedUsage,
        approvedVolumeBytes,
        ['352 MB of 32 GB'],
        [0.011],
        '70 tracks downloaded at 192 kbps',
      ),
      (
        approvedUsage,
        null,
        ['352 MB'],
        <double>[],
        '70 tracks downloaded at 192 kbps',
      ),
      (
        _withoutSize,
        approvedVolumeBytes,
        <String>[],
        <double>[],
        '70 tracks downloaded',
      ),
    ]) {
      await _show(tester, usage, volumeBytes: volumeBytes, width: 1280);
      expect(find.text('On this device'), findsOneWidget);
      expect(find.text(tracks), findsOneWidget);
      expect([
        for (final line in downloadsLines(tester))
          if (RegExp(r'\b(MB|GB|bytes)\b').hasMatch(line.text)) line.text,
      ], room);
      expect([
        for (final bar in tester.widgetList<ProgressBar>(
          find.byType(ProgressBar),
        ))
          bar.value,
      ], bars);
    }
  });
}

void _compactTests() {
  for (final width in [390.0, 800.0]) {
    testWidgets('at ${width.round()} px one line says the number of tracks '
        'and the room, as far as it is known, and none is there without a '
        'track', (tester) async {
      for (final (usage, volumeBytes, said) in const [
        (
          approvedUsage,
          approvedVolumeBytes,
          ['70 tracks  ·  352 MB of 32 GB on this device'],
        ),
        (approvedUsage, null, ['70 tracks  ·  352 MB on this device']),
        (_withoutSize, approvedVolumeBytes, ['70 tracks on this device']),
        (_none, approvedVolumeBytes, <String>[]),
        (null, approvedVolumeBytes, <String>[]),
      ]) {
        await _show(tester, usage, volumeBytes: volumeBytes, width: width);
        expect([
          for (final line in downloadsLines(tester))
            if (line.text.contains('on this device')) line.text,
        ], said);
        expect(find.byType(ProgressBar), findsNothing);
      }
    });
  }

  testWidgets('a wide page shows the room from the first track on', (
    tester,
  ) async {
    const one = DownloadsUsage(trackCount: 1, bytes: 900, quality: 'original');
    for (final (usage, titles) in const [(one, 1), (_none, 0), (null, 0)]) {
      await _show(tester, usage, width: 1280);
      expect(find.text('On this device'), findsNWidgets(titles));
      expect(
        find.text('1 track downloaded in original quality'),
        findsNWidgets(titles),
      );
    }
  });
}
