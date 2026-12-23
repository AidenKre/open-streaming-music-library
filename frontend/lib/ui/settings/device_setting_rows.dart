import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/services/settings_service.dart';
import 'package:frontend/ui/settings_controller.dart';

/// Shown when the settings model could not load (it reads only this
/// device's saved preferences). The same sentence as the session's
/// unreadable-preferences notice.
const settingsUnreadableMessage =
    "This device's saved settings could not be read.";

/// Builds a row from the settings, once they are loaded.
class SettingsValue extends ConsumerWidget {
  const SettingsValue({super.key, required this.builder});

  final Widget Function(BuildContext, WidgetRef, AppSettings) builder;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return ref
        .watch(settingsProvider)
        .when(
          loading: () => const Padding(
            padding: EdgeInsets.all(16),
            child: Center(child: CircularProgressIndicator()),
          ),
          // A fixed sentence; the settings model logs the error's type.
          error: (_, _) => const Padding(
            padding: EdgeInsets.all(16),
            child: Text(settingsUnreadableMessage),
          ),
          data: (settings) => builder(context, ref, settings),
        );
  }
}

/// A switch for an on/off [Setting].
class SettingSwitch extends StatelessWidget {
  const SettingSwitch(
    this.setting, {
    super.key,
    required this.title,
    this.subtitle,
  });

  final Setting<bool> setting;
  final String title;
  final String? subtitle;

  @override
  Widget build(BuildContext context) {
    final subtitle = this.subtitle;
    return SettingsValue(
      builder: (context, ref, settings) => SwitchListTile(
        title: Text(title),
        subtitle: subtitle == null ? null : Text(subtitle),
        value: settings.get(setting),
        onChanged: (value) => saveSetting(context, ref, setting, value),
      ),
    );
  }
}

/// Saves [value], or says that it was not saved (the row then keeps showing
/// the old one).
Future<void> saveSetting<T extends Object>(
  BuildContext context,
  WidgetRef ref,
  Setting<T> setting,
  T value,
) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  try {
    await ref.read(settingsControlsProvider).set(setting, value);
  } on Object {
    messenger?.showSnackBar(
      const SnackBar(content: Text("Couldn't save this setting.")),
    );
  }
}
