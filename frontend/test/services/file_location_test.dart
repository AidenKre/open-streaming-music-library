// Showing a file in its folder: what each computer's file manager is asked,
// and what the answer says. No program is started and no disk is read.
import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/services/capabilities.dart';
import 'package:frontend/services/file_location.dart';

const _linuxFolder = '/home/ann/My "Best" Music';
const _linuxFile = '$_linuxFolder/- it\'s 100%, #1.flac';
const _windowsFolder = r"C:\Ann's Music";
const _windowsFile = '$_windowsFolder\\- one, two.flac';
const _macFolder = '/Users/ann/My "Best" Music';
const _macFile = "$_macFolder/- it's one.flac";

const _markOnLinux = [
  'dbus-send',
  '--session',
  '--print-reply',
  '--dest=org.freedesktop.FileManager1',
  '/org/freedesktop/FileManager1',
  'org.freedesktop.FileManager1.ShowItems',
  'array:string:file:///home/ann/My%20%22Best%22%20Music/'
      "-%20it's%20100%25%2C%20%231.flac",
  'string:',
];

/// A computer whose disk holds [paths]. It writes down each command and each
/// question to Finder, the program or the method first.
class _Computer {
  _Computer(
    this.platform, {
    this.paths = const {},
    this.exitCodes = const {},
    this.missingPrograms = const {},
    this.finder = const {},
    this.ends = const {},
  }) {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(NativeFileLocation.channel, (
      call,
    ) async {
      asked.add([call.method, call.arguments as String]);
      return finder[call.method] ??
          (throw PlatformException(code: 'no', message: '${call.arguments}'));
    });
    addTearDown(
      () =>
          messenger.setMockMethodCallHandler(NativeFileLocation.channel, null),
    );
  }

  final TargetPlatform platform;
  final Set<String> paths;

  /// By program; 0 unless given.
  final Map<String, int> exitCodes;
  final Set<String> missingPrograms;

  /// Finder's answer by method; without one it fails.
  final Map<String, bool> finder;

  /// When a program ends, by program; at once unless given.
  final Map<String, Future<void>> ends;

  final asked = <List<String>>[];

  Future<ShowFileAnswer> show(String path) => NativeFileLocation(
    capabilities: Capabilities(platform: platform),
    exists: (path) async => paths.contains(path),
    runProcess: (executable, arguments) async {
      asked.add([executable, ...arguments]);
      if (missingPrograms.contains(executable)) {
        throw ProcessException(executable, arguments, 'not found', 2);
      }
      await ends[executable];
      return ProcessResult(1, exitCodes[executable] ?? 0, '', '');
    },
  ).show(path);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  _linuxTests();
  _openFileManagerTests();
  _windowsTests();
  _macTests();
  _privacyTests();
}

void _linuxTests() {
  group('on Linux', () {
    test('the desktop is asked to mark the file, by one address', () async {
      final computer = _Computer(
        TargetPlatform.linux,
        paths: {_linuxFolder, _linuxFile},
      );

      expect(await computer.show(_linuxFile), ShowFileAnswer.fileMarked);
      expect(computer.asked, [_markOnLinux]);
    });

    test('a file that is gone opens its folder', () async {
      final computer = _Computer(TargetPlatform.linux, paths: {_linuxFolder});

      expect(await computer.show(_linuxFile), ShowFileAnswer.folderOpened);
      expect(computer.asked, [
        ['xdg-open', _linuxFolder],
      ]);
    });

    test('a desktop that cannot mark a file opens its folder', () async {
      for (final computer in [
        _Computer(
          TargetPlatform.linux,
          paths: {_linuxFolder, _linuxFile},
          exitCodes: {'dbus-send': 1},
        ),
        _Computer(
          TargetPlatform.linux,
          paths: {_linuxFolder, _linuxFile},
          missingPrograms: {'dbus-send'},
        ),
      ]) {
        expect(await computer.show(_linuxFile), ShowFileAnswer.folderOpened);
        expect(computer.asked, [
          _markOnLinux,
          ['xdg-open', _linuxFolder],
        ]);
      }
    });

    test('a folder that does not open is said', () async {
      for (final computer in [
        _Computer(
          TargetPlatform.linux,
          paths: {_linuxFolder},
          exitCodes: {'xdg-open': 4},
        ),
        _Computer(
          TargetPlatform.linux,
          paths: {_linuxFolder},
          missingPrograms: {'xdg-open'},
        ),
      ]) {
        expect(await computer.show(_linuxFile), ShowFileAnswer.notOpened);
      }

      final withoutFolder = _Computer(TargetPlatform.linux);
      expect(await withoutFolder.show(_linuxFile), ShowFileAnswer.notOpened);
      expect(withoutFolder.asked, isEmpty);
    });
  });
}

void _openFileManagerTests() {
  testWidgets('on Linux a file manager that stays open is answered for after '
      'a few seconds, and one that fails before that is said', (tester) async {
    ShowFileAnswer? answer;
    void show({required Future<void> ends, int exitCode = 0}) {
      answer = null;
      final computer = _Computer(
        TargetPlatform.linux,
        paths: {_linuxFolder},
        exitCodes: {'xdg-open': exitCode},
        ends: {'xdg-open': ends},
      );
      unawaited(computer.show(_linuxFile).then((it) => answer = it));
    }

    show(ends: Completer<void>().future);
    await tester.pump(const Duration(seconds: 1));
    expect(answer, isNull);
    await tester.pump(const Duration(seconds: 9));
    expect(answer, ShowFileAnswer.folderOpened);

    // The person closes it later, and it ends with an error.
    final closed = Completer<void>();
    show(ends: closed.future, exitCode: 1);
    await tester.pump(const Duration(seconds: 10));
    closed.complete();
    await tester.pump();
    expect(answer, ShowFileAnswer.folderOpened);

    show(ends: Future.delayed(const Duration(seconds: 1)), exitCode: 4);
    await tester.pump(const Duration(seconds: 1));
    expect(answer, ShowFileAnswer.notOpened);
  });
}

void _windowsTests() {
  group('on Windows', () {
    // Explorer exits with 1 whatever it did.
    const exitCodes = {'explorer.exe': 1};

    test('Explorer is given the path as an argument of its own', () async {
      final computer = _Computer(
        TargetPlatform.windows,
        paths: {_windowsFolder, _windowsFile},
        exitCodes: exitCodes,
      );

      expect(await computer.show(_windowsFile), ShowFileAnswer.fileMarked);
      expect(computer.asked, [
        ['explorer.exe', '/select,', _windowsFile],
      ]);
    });

    test('a file that is gone opens its folder', () async {
      final computer = _Computer(
        TargetPlatform.windows,
        paths: {_windowsFolder},
        exitCodes: exitCodes,
      );

      expect(await computer.show(_windowsFile), ShowFileAnswer.folderOpened);
      expect(computer.asked, [
        ['explorer.exe', _windowsFolder],
      ]);
    });

    test('a folder that is gone is said, and Explorer, which would open '
        'another one, is not started', () async {
      final computer = _Computer(TargetPlatform.windows, exitCodes: exitCodes);

      expect(await computer.show(_windowsFile), ShowFileAnswer.notOpened);
      expect(computer.asked, isEmpty);
    });

    test(
      'a path Explorer would split at its comma is not given to it',
      () async {
        final computer = _Computer(
          TargetPlatform.windows,
          paths: {
            r'C:\Music',
            r'C:\Music\1,2.flac',
            r'C:\a,b',
            r'C:\a,b\3.flac',
          },
          exitCodes: exitCodes,
        );

        expect(
          await computer.show(r'C:\Music\1,2.flac'),
          ShowFileAnswer.folderOpened,
        );
        expect(await computer.show(r'C:\a,b\3.flac'), ShowFileAnswer.notOpened);
        expect(computer.asked, [
          ['explorer.exe', r'C:\Music'],
        ]);
      },
    );
  });
}

void _macTests() {
  group('on a Mac', () {
    // The sandbox may hide a file from the app that Finder still shows.
    test('Finder is asked for a file the app itself cannot see', () async {
      final computer = _Computer(
        TargetPlatform.macOS,
        finder: {'markFile': true},
      );

      expect(await computer.show(_macFile), ShowFileAnswer.fileMarked);
      expect(computer.asked, [
        ['markFile', _macFile],
      ]);
    });

    test('a file Finder does not find opens its folder', () async {
      final computer = _Computer(
        TargetPlatform.macOS,
        finder: {'markFile': false, 'openFolder': true},
      );

      expect(await computer.show(_macFile), ShowFileAnswer.folderOpened);
      expect(computer.asked, [
        ['markFile', _macFile],
        ['openFolder', _macFolder],
      ]);
    });

    test('a folder Finder does not open is said', () async {
      final computer = _Computer(
        TargetPlatform.macOS,
        finder: {'markFile': false, 'openFolder': false},
      );

      expect(await computer.show(_macFile), ShowFileAnswer.notOpened);
    });
  });
}

void _privacyTests() {
  test('where nothing works, or on a phone, the answer says so and the '
      'location is in no log line', () async {
    final logged = <String?>[];
    final saved = debugPrint;
    debugPrint = (String? message, {int? wrapWidth}) => logged.add(message);
    addTearDown(() => debugPrint = saved);

    await runZoned(
      () async {
        for (final (platform, folder, file) in [
          (TargetPlatform.linux, _linuxFolder, _linuxFile),
          (TargetPlatform.windows, _windowsFolder, _windowsFile),
          (TargetPlatform.macOS, _macFolder, _macFile),
          (TargetPlatform.iOS, _macFolder, _macFile),
          (TargetPlatform.android, _linuxFolder, _linuxFile),
        ]) {
          final device = _Computer(
            platform,
            paths: {folder, file},
            missingPrograms: {'dbus-send', 'xdg-open', 'explorer.exe'},
          );
          expect(
            await device.show(file),
            ShowFileAnswer.notOpened,
            reason: platform.name,
          );
          expect(
            device.asked,
            hasLength(
              Capabilities(platform: platform).fileManager == null ? 0 : 2,
            ),
            reason: platform.name,
          );
        }
      },
      zoneSpecification: ZoneSpecification(
        print: (_, _, _, line) => logged.add(line),
      ),
    );

    expect(logged, isEmpty);
  });
}
