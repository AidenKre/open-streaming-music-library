import 'package:frontend/models/app/value_equal.dart';
import 'package:frontend/models/suggestions.dart' show SuggestionRail;
import 'package:frontend/services/quality_presets.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Which of the two colour sets the app draws.
enum AppThemeChoice { dark, light }

/// How album covers are drawn inside the app; the system's playback artwork
/// stays the original picture whatever is chosen.
enum CoverStyle {
  /// ASCII characters in the picture's own colours.
  asciiFullColor,

  /// ASCII characters in the picture's colours, toned down.
  asciiMutedColor,

  /// ASCII characters in the text colour and the two ink colours of the dark
  /// theme, whichever theme the app has.
  asciiThemeInks,

  /// The picture itself.
  plain,
}

/// The settings kept on this device only, each declared here and nowhere else:
/// its stored key, how it is stored and its default.
///
/// The stream quality is not one of them: its default belongs to the server
/// (`SettingsNotifier.setStreamQualityFull`).
enum Setting<T extends Object> {
  /// Applies to later downloads; files already on the device stay as they are.
  downloadQuality<String>(
    'settings.downloadQuality',
    _QualityPreset(),
    defaultValue: originalQuality,
  ),

  /// Whether the app tells of downloads whose track changed on the server.
  notifyStaleDownloads<bool>(
    'settings.notifyStaleDownloads',
    _Flag(),
    defaultValue: true,
  ),

  /// Copied into each new upload run when its files are chosen.
  importWithoutReview<bool>(
    'uploads.import_without_review',
    _Flag(),
    defaultValue: false,
  ),

  showRediscover<bool>(
    'settings.home.showRediscover',
    _Flag(),
    defaultValue: true,
  ),
  showMoreFromArtists<bool>(
    'settings.home.showMoreFromArtists',
    _Flag(),
    defaultValue: true,
  ),
  theme<AppThemeChoice>(
    'settings.theme',
    _Choice(AppThemeChoice.values),
    defaultValue: AppThemeChoice.dark,
  ),

  /// The user's rain switch. Reduce motion and battery saver also keep rain
  /// off, without changing this value.
  rain<bool>('settings.rain', _Flag(), defaultValue: true),

  /// The user's own switch; the operating system's setting is not folded in.
  reduceMotion<bool>('settings.reduceMotion', _Flag(), defaultValue: false),
  batterySaver<bool>('settings.batterySaver', _Flag(), defaultValue: false),
  coverStyle<CoverStyle>(
    'settings.coverStyle',
    _Choice(CoverStyle.values),
    defaultValue: CoverStyle.asciiFullColor,
  );

  const Setting(this.key, this._kind, {required this.defaultValue});

  final String key;
  final _SettingKind<T> _kind;
  final T defaultValue;

  /// The value in [prefs], or the default when there is none or it is not one
  /// of this setting's values.
  T read(SharedPreferences prefs) =>
      _kind.parse(prefs.get(key)) ?? defaultValue;

  /// Throws when [value] is not one of this setting's values, or when the
  /// device refuses the write.
  Future<void> write(SharedPreferences prefs, T value) async {
    final stored = _kind.format(value);
    if (_kind.parse(stored) == null) {
      throw ArgumentError.value(value, name, 'not a value of this setting');
    }
    final saved = await (stored is bool
        ? prefs.setBool(key, stored)
        : prefs.setString(key, stored as String));
    if (!saved) throw StateError('$name could not be saved');
  }
}

/// The setting that says whether a suggestion rail is shown on Home.
Setting<bool> shownSettingOf(SuggestionRail rail) => switch (rail) {
  SuggestionRail.rediscover => Setting.showRediscover,
  SuggestionRail.moreFromArtists => Setting.showMoreFromArtists,
};

/// How the values of a kind of setting are stored: as a bool or a String.
abstract class _SettingKind<T extends Object> {
  const _SettingKind();

  /// Null when [stored] is not a value of this kind.
  T? parse(Object? stored);

  Object format(T value);
}

class _Flag extends _SettingKind<bool> {
  const _Flag();

  @override
  bool? parse(Object? stored) => stored is bool ? stored : null;

  @override
  Object format(bool value) => value;
}

/// One of an enum's values, stored by name.
class _Choice<E extends Enum> extends _SettingKind<E> {
  const _Choice(this.values);

  final List<E> values;

  @override
  E? parse(Object? stored) => values.asNameMap()[stored];

  @override
  Object format(E value) => value.name;
}

class _QualityPreset extends _SettingKind<String> {
  const _QualityPreset();

  @override
  String? parse(Object? stored) =>
      stored is String && isValidQuality(stored) ? stored : null;

  @override
  Object format(String value) => value;
}

/// Whether a stream quality change is persistent or session-only.
enum QualityChangeKind { full, temporary }

/// The value of every [Setting], and the stream quality.
class AppSettings extends ValueEqual {
  /// Every [Setting] at its default.
  const AppSettings({this.persistedStreamQuality = originalQuality})
    : temporaryStreamQuality = null,
      streamQualityChangeKind = null,
      _values = const {};

  /// Every [Setting] as stored in [prefs].
  AppSettings.stored(
    SharedPreferences prefs, {
    required this.persistedStreamQuality,
  }) : temporaryStreamQuality = null,
       streamQualityChangeKind = null,
       _values = {
         for (final setting in Setting.values) setting: setting.read(prefs),
       };

  const AppSettings._(
    this.persistedStreamQuality,
    this.temporaryStreamQuality,
    this.streamQualityChangeKind,
    this._values,
  );

  /// The default stream quality, kept in step with the server.
  final String persistedStreamQuality;

  /// Session-only stream quality override. Reverts on restart.
  final String? temporaryStreamQuality;

  /// Tracks what kind of change last updated the stream quality, so the
  /// QueuePlayer can decide how much of the playlist to rebuild.
  final QualityChangeKind? streamQualityChangeKind;

  final Map<Setting<Object>, Object> _values;

  /// Effective stream quality: temporary override takes precedence.
  String get streamQuality => temporaryStreamQuality ?? persistedStreamQuality;

  T get<T extends Object>(Setting<T> setting) =>
      (_values[setting] ?? setting.defaultValue) as T;

  AppSettings withValue<T extends Object>(Setting<T> setting, T value) =>
      AppSettings._(
        persistedStreamQuality,
        temporaryStreamQuality,
        streamQualityChangeKind,
        {..._values, setting: value},
      );

  /// Replaces all three parts of the stream quality; one left out is null.
  AppSettings withStreamQuality({
    required String persisted,
    String? temporary,
    QualityChangeKind? changeKind,
  }) => AppSettings._(persisted, temporary, changeKind, _values);

  /// A setting that is not in [_values] equals one stored at its default.
  @override
  List<Object?> get fields => [
    persistedStreamQuality,
    temporaryStreamQuality,
    streamQualityChangeKind,
    for (final setting in Setting.values)
      _values[setting] ?? setting.defaultValue,
  ];
}
