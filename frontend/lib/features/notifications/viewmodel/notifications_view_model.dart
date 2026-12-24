import 'package:frontend/features/notifications/viewmodel/notifications_commands.dart';
import 'package:frontend/features/notifications/viewmodel/notifications_state.dart';
import 'package:frontend/models/app/view_model.dart';
import 'package:riverpod/riverpod.dart';

/// The bell, the banners and the pop-up: three views of the one activity feed.
class NotificationsViewModel extends ViewModel<NotificationsState>
    implements NotificationsCommands {
  @override
  NotificationsState build() => throw UnimplementedError();

  @override
  void openPopup() => throw UnimplementedError();

  @override
  void closePopup() => throw UnimplementedError();

  @override
  void openItem(String id) => throw UnimplementedError();

  @override
  void dismissBanner(String id) => throw UnimplementedError();

  @override
  void dismissMoreBanners() => throw UnimplementedError();
}

final notificationsStateProvider =
    NotifierProvider<NotificationsViewModel, NotificationsState>(
      NotificationsViewModel.new,
    );

final notificationsCommandsProvider = Provider<NotificationsCommands>(
  (ref) => ref.watch(notificationsStateProvider.notifier),
);
