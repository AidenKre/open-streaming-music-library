import 'dart:async';
import 'dart:developer' as developer;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:riverpod/riverpod.dart';

/// How the app learns which audio codecs the device decodes.
enum CodecDiscovery {
  /// The device decodes every codec the server serves.
  decodesAll,

  /// It differs from device to device, so the device is asked.
  askDevice,

  /// The app has no playback engine here.
  noEngine,

  /// There is no way to find out.
  unknown,
}

/// The program that shows this computer's files.
enum FileManager {
  /// Of macOS.
  finder,

  /// Of Windows.
  explorer,

  /// Whichever one the Linux desktop has, asked over D-Bus.
  freedesktop,
}

/// What this device and build offer. Everything in the app that depends on
/// the platform asks here; nothing else reads it.
@immutable
class Capabilities {
  /// [localeName] stands in for the device's own.
  const Capabilities({
    required TargetPlatform platform,
    bool isWeb = false,
    String? localeName,
  }) : _platform = platform,
       _isWeb = isWeb,
       _localeName = localeName;

  Capabilities.ofThisDevice()
    : this(platform: defaultTargetPlatform, isWeb: kIsWeb);

  final TargetPlatform _platform;
  final bool _isWeb;
  final String? _localeName;

  bool get _isDesktop => switch (_platform) {
    TargetPlatform.macOS ||
    TargetPlatform.windows ||
    TargetPlatform.linux => true,
    TargetPlatform.iOS ||
    TargetPlatform.android ||
    TargetPlatform.fuchsia => false,
  };

  bool get offersAddFolder => _isDesktop;

  /// People do not expect a long press here, so a menu it opens needs a
  /// button too.
  bool get needsMenuButton => _isDesktop;

  /// People use touch here, where nothing can hover, so the menu button of a
  /// row does not wait for a pointer.
  bool get showsRowMenuButtonAlways => !_isDesktop;

  /// People use a mouse here, so a scrollbar shows before one has moved.
  bool get showsScrollbarAtFirst => _isDesktop;

  /// A menu opens beside what it belongs to. Elsewhere it is a sheet at the
  /// bottom, in reach of a thumb.
  bool get anchorsMenus => _isDesktop;

  /// A visible window without focus still counts as in front. Elsewhere,
  /// losing focus means something covers the app.
  bool get unfocusedWindowIsInFront => _isDesktop;

  /// The app is started by opening it. Android also starts it without its
  /// screen, for a headset or a car.
  bool get startsInFront => _isWeb || _platform != TargetPlatform.android;

  CodecDiscovery get codecDiscovery {
    if (_isWeb) return CodecDiscovery.unknown;
    return switch (_platform) {
      // AVFoundation decodes all of them on iOS 13+ and macOS 10.13+.
      TargetPlatform.iOS || TargetPlatform.macOS => CodecDiscovery.decodesAll,
      TargetPlatform.android => CodecDiscovery.askDevice,
      // just_audio has no implementation bundled for these.
      TargetPlatform.windows ||
      TargetPlatform.linux ||
      TargetPlatform.fuchsia => CodecDiscovery.noEngine,
    };
  }

  /// The documents folder is the app's own. On Linux and Windows it is the
  /// person's Documents folder.
  bool get documentsFolderIsPrivate =>
      _platform != TargetPlatform.linux && _platform != TargetPlatform.windows;

  /// The temporary folder is the app's or the user's own. On Linux it is the
  /// world-writable /tmp.
  bool get temporaryFolderIsPrivate => _platform != TargetPlatform.linux;

  /// `chmod` can restrict a file to its owner. iOS and Android cannot start
  /// processes, and their app folders are private already.
  bool get canRestrictFilesWithChmod =>
      !_isWeb &&
      (_platform == TargetPlatform.macOS || _platform == TargetPlatform.linux);

  /// Secure storage outlives an uninstall, so a fresh install can find the
  /// previous one's items.
  bool get secureStorageSurvivesUninstall =>
      !_isWeb && _platform == TargetPlatform.iOS;

  /// A folder the person picked can still be read after the app restarts. The
  /// macOS sandbox drops the access.
  bool get keepsFolderAccessAfterRestart => _platform != TargetPlatform.macOS;

  /// The app may reach another computer only over https.
  bool get requiresHttps =>
      _platform == TargetPlatform.iOS || _platform == TargetPlatform.macOS;

  bool get canSaveThroughPanel => !_isWeb && _isDesktop;

  /// The save panel itself asks before replacing a file. GTK's does not.
  bool get savePanelConfirmsReplace =>
      !_isWeb &&
      (_platform == TargetPlatform.macOS ||
          _platform == TargetPlatform.windows);

  /// Where a file can be shown in its folder; null where the app cannot open
  /// one.
  FileManager? get fileManager {
    if (_isWeb) return null;
    return switch (_platform) {
      TargetPlatform.macOS => FileManager.finder,
      TargetPlatform.windows => FileManager.explorer,
      TargetPlatform.linux => FileManager.freedesktop,
      TargetPlatform.iOS ||
      TargetPlatform.android ||
      TargetPlatform.fuchsia => null,
    };
  }

  /// The share sheet takes files. share_plus cannot share them on Linux.
  bool get canShareFiles =>
      !_isWeb &&
      _platform != TargetPlatform.linux &&
      _platform != TargetPlatform.fuchsia;

  /// The person's first language and region (`en_US`). Asked every time: they
  /// can change it while the app runs.
  String get localeName =>
      _localeName ??
      ServicesBinding.instance.platformDispatcher.locale.toString();

  /// Flutter's accessibility features leave out the system's reduce-motion
  /// setting, so the app's own runner has to tell it.
  bool get flutterOmitsReduceMotion =>
      !_isWeb && _platform == TargetPlatform.macOS;
}

/// Overridden with the value `main` made.
final capabilitiesProvider = Provider<Capabilities>(
  (ref) => Capabilities.ofThisDevice(),
);

/// Whether the operating system asks apps to reduce motion.
class SystemReduceMotion extends Notifier<bool> {
  /// To the macOS runner. It answers `reducesMotion`, and calls `changed` with
  /// the new answer.
  @visibleForTesting
  static const channel = MethodChannel('osml/reduce_motion');

  /// What the runner said last; null until it says something.
  bool? _toldByRunner;

  @override
  bool build() {
    _toldByRunner = null;
    if (ref.watch(capabilitiesProvider).flutterOmitsReduceMotion) {
      // Not cleared on dispose: the next scope is built before this one goes,
      // and its handler would be the one cleared.
      channel.setMethodCallHandler((call) async => _told(call.arguments));
      unawaited(_askRunner());
    }
    return _current;
  }

  void accessibilityFeaturesChanged() => state = _current;

  bool get _current {
    // iOS sets only the first, Android and Linux only the second.
    final flags =
        ServicesBinding.instance.platformDispatcher.accessibilityFeatures;
    return flags.reduceMotion ||
        flags.disableAnimations ||
        (_toldByRunner ?? false);
  }

  Future<void> _askRunner() async {
    try {
      final answer = await channel.invokeMethod<bool>('reducesMotion');
      // A change heard meanwhile is newer.
      if (_toldByRunner == null) _told(answer);
    } catch (error) {
      developer.log(
        'The reduce-motion setting could not be read; taken as off',
        name: 'SystemReduceMotion',
        error: error,
      );
    }
  }

  void _told(Object? reduced) {
    if (!ref.mounted) return;
    _toldByRunner = reduced == true;
    state = _current;
  }
}

final systemReduceMotionProvider = NotifierProvider<SystemReduceMotion, bool>(
  SystemReduceMotion.new,
);
