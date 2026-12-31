import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:frontend/features/notifications/notifications_viewmodel.dart';
import 'package:frontend/models/activity/activity_item.dart';

/// Records what the views ask for.
class FakeNotificationsCommands implements NotificationsCommands {
  final calls = <String>[];

  @override
  void openPopup() => calls.add('open pop-up');

  @override
  void closePopup() => calls.add('close');

  @override
  void openItem(String id) => calls.add('open $id');

  @override
  void dismissBanner(String id) => calls.add('dismiss $id');

  @override
  void dismissMoreBanners() => calls.add('dismiss more');
}

NotificationRow notificationRow(
  String id,
  String title, {
  ActivitySeverity severity = ActivitySeverity.info,
  String? detail,
  double? progress,
  bool isOver = false,
  bool leadsSomewhere = true,
}) => NotificationRow(
  id: id,
  severity: severity,
  title: title,
  detail: detail,
  progress: progress,
  isOver: isOver,
  leadsSomewhere: leadsSomewhere,
);

/// The notifications in a given state, over [commands].
List<Override> notificationFakes(
  FakeNotificationsCommands commands, {
  List<NotificationRow> rows = const [],
  NotificationRow? banner,
  List<NotificationRow> moreBanners = const [],
}) => [
  notificationsStateProvider.overrideWithBuild(
    (_, _) => NotificationsState(
      isPopupOpen: false,
      rows: rows,
      banner: banner,
      moreBanners: moreBanners,
    ),
  ),
  notificationsCommandsProvider.overrideWithValue(commands),
];
