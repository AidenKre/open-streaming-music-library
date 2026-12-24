import 'package:frontend/features/notifications/viewmodel/notifications_commands.dart';
import 'package:frontend/features/notifications/viewmodel/notifications_state.dart';
import 'package:frontend/models/activity/activity_item.dart';
import 'package:frontend/models/app/effects_queue.dart';
import 'package:frontend/models/app/view_model.dart';
import 'package:frontend/services/activity/activity_feed.dart';
import 'package:riverpod/riverpod.dart';

/// The bell, the banners and the pop-up: three views of the one activity feed.
class NotificationsViewModel extends ViewModel<NotificationsState>
    implements NotificationsCommands {
  bool _isPopupOpen = false;

  @override
  NotificationsState build() => _stateOf(ref.watch(activityFeedProvider));

  NotificationsState _stateOf(List<ActivityItem> items) {
    final sorted = _mostSevereFirst(items);
    final banners = [
      for (final item in sorted)
        if (!item.cleared && !item.dismissedFromBanner) _rowOf(item),
    ];
    return NotificationsState(
      isPopupOpen: _isPopupOpen,
      rows: [for (final item in sorted) _rowOf(item)],
      banner: banners.firstOrNull,
      moreBanners: [...banners.skip(1)],
    );
  }

  @override
  void openPopup() => _setPopupOpen(true);

  @override
  void closePopup() {
    if (!_isPopupOpen) return;
    final over = [
      for (final row in state.rows)
        if (row.isOver) row.id,
    ];
    over.forEach(_feed.dismissFromBanner);
    _setPopupOpen(false);
  }

  void _setPopupOpen(bool isOpen) {
    _isPopupOpen = isOpen;
    state = _stateOf(ref.read(activityFeedProvider));
  }

  @override
  void openItem(String id) {
    final destination = ref
        .read(activityFeedProvider)
        .where((item) => item.id == id)
        .firstOrNull
        ?.destination;
    if (destination == null) return;
    ref.read(effectsCommandsProvider).open(destination);
  }

  @override
  void dismissBanner(String id) {
    final NotificationsState(:banner, :moreBanners) = state;
    // The feed drops an item that is over when it is dismissed.
    if ([?banner, ...moreBanners].any((row) => row.id == id)) {
      _feed.dismissFromBanner(id);
    }
  }

  @override
  void dismissMoreBanners() {
    for (final row in state.moreBanners) {
      _feed.dismissFromBanner(row.id);
    }
  }

  ActivityFeedCommands get _feed => ref.read(activityFeedCommandsProvider);
}

/// [items] by severity, those of one severity in the order they have, and what
/// is over at the end.
List<ActivityItem> _mostSevereFirst(List<ActivityItem> items) => [
  for (final severity in ActivitySeverity.values.reversed)
    ...items.where((item) => !item.cleared && item.severity == severity),
  ...items.where((item) => item.cleared),
];

NotificationRow _rowOf(ActivityItem item) => NotificationRow(
  id: item.id,
  severity: item.severity,
  title: item.title,
  detail: item.detail,
  progress: item.progress,
  isOver: item.cleared,
  leadsSomewhere: item.destination != null,
);

final notificationsStateProvider =
    NotifierProvider<NotificationsViewModel, NotificationsState>(
      NotificationsViewModel.new,
    );

final notificationsCommandsProvider = Provider<NotificationsCommands>(
  (ref) => ref.watch(notificationsStateProvider.notifier),
);
