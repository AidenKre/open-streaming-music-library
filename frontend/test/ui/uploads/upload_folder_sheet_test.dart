// The folder sheet: what the walk found before anything is sent,
// the switch, Upload and Cancel. It only renders and forwards.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/byte_text.dart';
import 'package:frontend/services/uploads/upload_folder_walk.dart';
import 'package:frontend/ui/uploads/upload_folder_sheet.dart';

FolderWalkResult _walk(
  int files, {
  int bytes = 0,
  int other = 0,
  int unreadableFolders = 0,
  int unreadableAudioFiles = 0,
  int linksSkipped = 0,
  int archivesSkipped = 0,
}) => FolderWalkResult(
  audioFiles: [for (var i = 0; i < files; i++) File('/m/$i.flac')],
  bytesFound: bytes,
  otherFiles: other,
  unreadableFolders: unreadableFolders,
  unreadablePaths: [
    for (var i = 0; i < unreadableAudioFiles; i++) '/music/bad$i.flac',
  ],
  linksSkipped: linksSkipped,
  archivesSkipped: archivesSkipped,
);

Future<void> _show(
  WidgetTester tester,
  FolderWalkResult walk, {
  bool importWithoutReview = false,
  bool notThisUploadsFolder = false,
  ValueChanged<bool>? onSwitch,
  VoidCallback? onUpload,
  VoidCallback? onCancel,
}) => tester.pumpWidget(
  MaterialApp(
    home: Scaffold(
      body: UploadFolderSheet(
        result: walk,
        folderName: 'Music',
        notThisUploadsFolder: notThisUploadsFolder,
        importWithoutReview: importWithoutReview,
        onSwitch: onSwitch ?? (_) {},
        onUpload: onUpload ?? () {},
        onCancel: onCancel ?? () {},
      ),
    ),
  ),
);

void main() {
  testWidgets('a folder that is not the waiting upload\'s says so, and the '
      'button reads Upload as new', (tester) async {
    await _show(tester, _walk(2), notThisUploadsFolder: true);

    expect(
      find.text(
        "This isn't the folder this upload was added from. Uploading it "
        'starts a new upload, and the waiting upload stays as it is.',
      ),
      findsOneWidget,
    );
    expect(find.text('Upload as new'), findsOneWidget);
    expect(find.text('Upload'), findsNothing);
  });

  testWidgets('an ordinary pick shows no such sentence and the button '
      'reads Upload', (tester) async {
    await _show(tester, _walk(2));

    expect(find.textContaining("This isn't the folder"), findsNothing);
    expect(find.text('Upload'), findsOneWidget);
    expect(find.text('Upload as new'), findsNothing);
  });

  testWidgets('says how many audio files and how much data the folder holds', (
    tester,
  ) async {
    final bytes = (38.2 * 1024 * 1024 * 1024).round();
    await _show(tester, _walk(5012, bytes: bytes));

    expect(
      find.text('5,012 audio files (${formatBytes(bytes)}) in Music'),
      findsOneWidget,
    );
    expect(formatBytes(bytes), '38.20 GB');
  });

  testWidgets('one audio file reads in the singular', (tester) async {
    await _show(tester, _walk(1, bytes: 38 * 1024 * 1024));

    expect(
      find.text('1 audio file (${formatBytes(38 * 1024 * 1024)}) in Music'),
      findsOneWidget,
    );
  });

  testWidgets('other files ignored: plural, singular, and no line at 0', (
    tester,
  ) async {
    await _show(tester, _walk(2, other: 3));
    expect(find.text('3 other files ignored'), findsOneWidget);

    await _show(tester, _walk(2, other: 1));
    expect(find.text('1 other file ignored'), findsOneWidget);

    await _show(tester, _walk(2, other: 0));
    expect(find.textContaining('other file'), findsNothing);
  });

  testWidgets('unreadable folders: plural, singular, and no line at 0', (
    tester,
  ) async {
    await _show(tester, _walk(2, unreadableFolders: 2));
    expect(
      find.text(
        "2 folders couldn't be read in full, so not all of their "
        "files are included.",
      ),
      findsOneWidget,
    );

    await _show(tester, _walk(2, unreadableFolders: 1));
    expect(
      find.text(
        "1 folder couldn't be read in full, so not all of its files "
        "are included.",
      ),
      findsOneWidget,
    );

    await _show(tester, _walk(2));
    expect(find.textContaining("couldn't be read in full"), findsNothing);
  });

  testWidgets('unreadable audio files: plural, singular, and no line at 0', (
    tester,
  ) async {
    await _show(tester, _walk(2, unreadableAudioFiles: 3));
    expect(
      find.text("3 audio files couldn't be read and are not included."),
      findsOneWidget,
    );

    await _show(tester, _walk(2, unreadableAudioFiles: 1));
    expect(
      find.text("1 audio file couldn't be read and is not included."),
      findsOneWidget,
    );

    await _show(tester, _walk(2));
    expect(find.textContaining("couldn't be read and"), findsNothing);
  });

  testWidgets('linked items: plural, singular, and no line at 0', (
    tester,
  ) async {
    await _show(tester, _walk(2, linksSkipped: 4));
    expect(
      find.text('4 linked folders or files are not included.'),
      findsOneWidget,
    );

    await _show(tester, _walk(2, linksSkipped: 1));
    expect(
      find.text('1 linked folder or file is not included.'),
      findsOneWidget,
    );

    await _show(tester, _walk(2));
    expect(find.textContaining('linked folder'), findsNothing);
  });

  testWidgets('archives: plural with separators, singular, and no line at 0', (
    tester,
  ) async {
    await _show(tester, _walk(2, archivesSkipped: 2));
    expect(find.text('2 archives are not included.'), findsOneWidget);

    await _show(tester, _walk(2, archivesSkipped: 1));
    expect(find.text('1 archive is not included.'), findsOneWidget);

    await _show(tester, _walk(2, archivesSkipped: 1200));
    expect(find.text('1,200 archives are not included.'), findsOneWidget);

    await _show(tester, _walk(2));
    expect(find.byKey(const ValueKey('folder-sheet-archives')), findsNothing);
  });

  testWidgets('the switch shows the setting and a tap calls onSwitch', (
    tester,
  ) async {
    final changes = <bool>[];
    await _show(
      tester,
      _walk(1),
      importWithoutReview: true,
      onSwitch: changes.add,
    );

    final tile = find.byKey(
      const ValueKey('folder-sheet-import-without-review'),
    );
    expect(tester.widget<Switch>(tile).value, isTrue);
    expect(find.text('Import without review'), findsOneWidget);

    await tester.tap(tile);
    expect(changes, [false]);
  });

  testWidgets('Upload and Cancel call their callbacks', (tester) async {
    final calls = <String>[];
    await _show(
      tester,
      _walk(1),
      onUpload: () => calls.add('upload'),
      onCancel: () => calls.add('cancel'),
    );

    await tester.tap(find.text('Upload'));
    await tester.tap(find.text('Cancel'));

    expect(calls, ['upload', 'cancel']);
  });
}
