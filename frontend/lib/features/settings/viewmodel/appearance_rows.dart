import 'package:frontend/features/settings/settings_viewmodel.dart';
import 'package:frontend/services/allowed_motion.dart';
import 'package:frontend/services/settings_service.dart';
import 'package:riverpod/riverpod.dart';

/// The rows of Appearance in display order, those of other features first.
final appearanceRowsProvider = Provider.autoDispose<List<SettingsRow>>((ref) {
  final contributed = ref.watch(contributedSettingsRowsProvider);
  final reduceMotion = ref.watch(
    allowedMotionProvider.select((allowed) => allowed.reduceMotion),
  );
  final savesBattery = ref.watch(
    settingsProvider.select((settings) => settings.get(Setting.batterySaver)),
  );
  return [
    ...?contributed[SettingsSection.appearance],
    _reduceMotionRow(reduceMotion),
    _themeRow,
    _rainRow(
      offBecause: reduceMotion != ReduceMotion.off
          ? 'Off while Reduce motion is on.'
          : savesBattery
          ? 'Off while Battery saver is on.'
          : null,
    ),
    _batterySaverRow,
  ];
});

SwitchRow _reduceMotionRow(ReduceMotion reduceMotion) {
  final isForced = reduceMotion == ReduceMotion.forcedBySystem;
  return SwitchRow(
    Setting.reduceMotion,
    title: 'Reduce motion',
    subtitle: 'Stops the drift and the moving bars',
    compactSubtitle: 'Stops drift and moving bars',
    keywords: const ['animation', 'accessibility'],
    lockedReason: isForced ? 'Turned on in system settings.' : null,
    forcedValue: isForced ? true : null,
    standsOutWhenOn: true,
  );
}

final _themeRow = ChoiceRow(
  Setting.theme,
  title: 'Theme',
  keywords: const ['dark', 'light', 'colours', 'colors'],
  values: AppThemeChoice.values,
  labelOf: (theme) => switch (theme) {
    AppThemeChoice.dark => 'Dark',
    AppThemeChoice.light => 'Light',
  },
);

SwitchRow _rainRow({required String? offBecause}) => SwitchRow(
  Setting.rain,
  title: 'Rain',
  subtitle: 'Falls behind every page',
  keywords: const ['animation', 'background'],
  lockedReason: offBecause,
  forcedValue: offBecause == null ? null : false,
);

const _batterySaverRow = SwitchRow(
  Setting.batterySaver,
  title: 'Battery saver',
  subtitle: 'Stops the rain and all motion',
  keywords: ['animation', 'power'],
  standsOutWhenOn: true,
);
