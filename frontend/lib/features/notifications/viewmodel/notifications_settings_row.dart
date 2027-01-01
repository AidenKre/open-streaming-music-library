import 'package:frontend/features/notifications/viewmodel/notifications_view_model.dart';
import 'package:frontend/features/settings/settings_viewmodel.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:riverpod/riverpod.dart';

/// The row of Sync & storage in Settings that says how many notifications
/// there are, and opens their pop-up.
final notificationsSettingsRowProvider = Provider.autoDispose<SettingsRow>(
  (ref) => LinkRow(
    id: 'notifications',
    title: 'Notifications',
    subtitle: ref.watch(
      notificationsStateProvider.select((now) => now.attentionText),
    ),
    keywords: const ['alerts', 'bell'],
    destination: const OpenNotifications(),
  ),
);
