import 'dart:ui' show Locale;

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/services/capabilities.dart';

import '../architecture/layering_rules.dart';

const _macOS = TargetPlatform.macOS;
const _windows = TargetPlatform.windows;
const _linux = TargetPlatform.linux;
const _iOS = TargetPlatform.iOS;
const _android = TargetPlatform.android;
const _fuchsia = TargetPlatform.fuchsia;
const _desktop = {_macOS, _windows, _linux};

typedef _Answer = bool Function(Capabilities);

/// Each yes-or-no answer with the platforms it is yes on, in an app and in a
/// browser.
final _answers =
    <String, (_Answer, {Set<TargetPlatform> app, Set<TargetPlatform> web})>{
      'offersAddFolder': (
        (c) => c.offersAddFolder,
        app: _desktop,
        web: _desktop,
      ),
      'needsMenuButton': (
        (c) => c.needsMenuButton,
        app: _desktop,
        web: _desktop,
      ),
      'showsRowMenuButtonAlways': (
        (c) => c.showsRowMenuButtonAlways,
        app: {_iOS, _android, _fuchsia},
        web: {_iOS, _android, _fuchsia},
      ),
      'showsScrollbarAtFirst': (
        (c) => c.showsScrollbarAtFirst,
        app: _desktop,
        web: _desktop,
      ),
      'anchorsMenus': ((c) => c.anchorsMenus, app: _desktop, web: _desktop),
      'unfocusedWindowIsInFront': (
        (c) => c.unfocusedWindowIsInFront,
        app: _desktop,
        web: _desktop,
      ),
      'startsInFront': (
        (c) => c.startsInFront,
        app: {_macOS, _windows, _linux, _iOS, _fuchsia},
        web: {..._desktop, _iOS, _android, _fuchsia},
      ),
      'documentsFolderIsPrivate': (
        (c) => c.documentsFolderIsPrivate,
        app: {_macOS, _iOS, _android, _fuchsia},
        web: {_macOS, _iOS, _android, _fuchsia},
      ),
      'temporaryFolderIsPrivate': (
        (c) => c.temporaryFolderIsPrivate,
        app: {_macOS, _windows, _iOS, _android, _fuchsia},
        web: {_macOS, _windows, _iOS, _android, _fuchsia},
      ),
      'canRestrictFilesWithChmod': (
        (c) => c.canRestrictFilesWithChmod,
        app: {_macOS, _linux},
        web: {},
      ),
      'secureStorageSurvivesUninstall': (
        (c) => c.secureStorageSurvivesUninstall,
        app: {_iOS},
        web: {},
      ),
      'keepsFolderAccessAfterRestart': (
        (c) => c.keepsFolderAccessAfterRestart,
        app: {_windows, _linux, _iOS, _android, _fuchsia},
        web: {_windows, _linux, _iOS, _android, _fuchsia},
      ),
      'requiresHttps': (
        (c) => c.requiresHttps,
        app: {_iOS, _macOS},
        web: {_iOS, _macOS},
      ),
      'canSaveThroughPanel': (
        (c) => c.canSaveThroughPanel,
        app: _desktop,
        web: {},
      ),
      'savePanelConfirmsReplace': (
        (c) => c.savePanelConfirmsReplace,
        app: {_macOS, _windows},
        web: {},
      ),
      'canShareFiles': (
        (c) => c.canShareFiles,
        app: {_macOS, _windows, _iOS, _android},
        web: {},
      ),
      'flutterOmitsReduceMotion': (
        (c) => c.flutterOmitsReduceMotion,
        app: {_macOS},
        web: {},
      ),
    };

Set<TargetPlatform> _yesOn(_Answer answer, {required bool isWeb}) => {
  for (final platform in TargetPlatform.values)
    if (answer(Capabilities(platform: platform, isWeb: isWeb))) platform,
};

void _localeTests() {
  group('localeName', () {
    tearDown(
      TestWidgetsFlutterBinding.ensureInitialized()
          .platformDispatcher
          .clearLocaleTestValue,
    );

    test("is the device's own at the time it is asked", () {
      final device =
          TestWidgetsFlutterBinding.ensureInitialized().platformDispatcher;
      const capabilities = Capabilities(platform: _iOS);

      device.localeTestValue = const Locale('en', 'US');
      expect(capabilities.localeName, 'en_US');
      device.localeTestValue = const Locale('de', 'DE');
      expect(capabilities.localeName, 'de_DE');
    });

    test('is the one passed in, whatever the device has', () {
      TestWidgetsFlutterBinding.ensureInitialized()
          .platformDispatcher
          .localeTestValue = const Locale(
        'en',
        'US',
      );

      expect(
        const Capabilities(platform: _iOS, localeName: 'en_GB').localeName,
        'en_GB',
      );
    });
  });
}

void _fileManagerTests() {
  test(
    'each computer has its own file manager, a phone and a browser none',
    () {
      Map<TargetPlatform, FileManager?> managers({required bool isWeb}) => {
        for (final platform in TargetPlatform.values)
          platform: Capabilities(platform: platform, isWeb: isWeb).fileManager,
      };

      expect(managers(isWeb: false), {
        _macOS: FileManager.finder,
        _windows: FileManager.explorer,
        _linux: FileManager.freedesktop,
        _iOS: null,
        _android: null,
        _fuchsia: null,
      });
      expect(managers(isWeb: true).values, everyElement(isNull));
    },
  );
}

void main() {
  _readsTests();
  _localeTests();
  _fileManagerTests();

  for (final MapEntry(key: name, value: (answer, :app, :web))
      in _answers.entries) {
    test(name, () {
      expect(_yesOn(answer, isWeb: false), app);
      expect(_yesOn(answer, isWeb: true), web, reason: 'in a browser');
    });
  }

  test('codecDiscovery', () {
    expect(
      {
        for (final platform in TargetPlatform.values)
          platform: Capabilities(platform: platform).codecDiscovery,
      },
      {
        _iOS: CodecDiscovery.decodesAll,
        _macOS: CodecDiscovery.decodesAll,
        _android: CodecDiscovery.askDevice,
        _windows: CodecDiscovery.noEngine,
        _linux: CodecDiscovery.noEngine,
        _fuchsia: CodecDiscovery.noEngine,
      },
    );
    for (final platform in TargetPlatform.values) {
      expect(
        Capabilities(platform: platform, isWeb: true).codecDiscovery,
        CodecDiscovery.unknown,
      );
    }
  });

  group('capabilitiesProvider', () {
    tearDown(() => debugDefaultTargetPlatformOverride = null);

    for (final platform in [_macOS, _iOS]) {
      test('answers for a device running ${platform.name}', () {
        debugDefaultTargetPlatformOverride = platform;
        final answers = ProviderContainer.test().read(capabilitiesProvider);
        for (final MapEntry(key: name, value: (answer, :app, web: _))
            in _answers.entries) {
          expect(answer(answers), app.contains(platform), reason: name);
        }
      });
    }
  });
}

void _readsTests() {
  // A test cannot run as if in a browser, so the code is asked.
  test('the platform and the browser are each read once, to pass on', () {
    final names = appSources.files['services/capabilities.dart']!.names;

    expect(names.where(const {'defaultTargetPlatform', 'kIsWeb'}.contains), [
      'defaultTargetPlatform',
      'kIsWeb',
    ]);
  });
}
