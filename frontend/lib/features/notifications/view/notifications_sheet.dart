import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/features/notifications/notifications_viewmodel.dart';
import 'package:frontend/features/notifications/view/notification_row_view.dart';
import 'package:frontend/ui/common/panel_while_open.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/keeps_focus_within.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/page_frame_scope.dart';
import 'package:frontend/ui/design/panel_route.dart';
import 'package:frontend/ui/design/rows_with_kept_focus.dart';
import 'package:frontend/ui/design/sheet.dart';

/// Shows the pop-up over the page of [context] for as long as the notifications
/// say that it is open.
void openNotifications(BuildContext context, WidgetRef ref) {
  openPanelWhile(
    context,
    ref,
    state: notificationsStateProvider.select((now) => now.isPopupOpen),
    isOpen: (isOpen) => isOpen,
    route: () => PanelRoute<void>(
      area: PageFrameScope.panelAreaOf(context),
      builder: (_) => const NotificationsSheet(),
    ),
    onDismissed: ref.read(notificationsCommandsProvider).closePopup,
  );
}

/// The pop-up that lists every notification. It follows the state while it is
/// open.
class NotificationsSheet extends ConsumerWidget {
  const NotificationsSheet({super.key});

  static const _name = 'Notifications';

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(notificationsStateProvider);
    final commands = ref.watch(notificationsCommandsProvider);
    final close = ConstrainedBox(
      constraints: const BoxConstraints(minWidth: 120, minHeight: 48),
      child: Button(label: 'Close', onTap: commands.closePopup),
    );
    return KeepsFocusWithin(
      child: state.rows.isEmpty
          ? _emptySheet(context, state.attentionText, close)
          : Sheet.sliver(
              name: _name,
              width: .wide,
              buttons: [close],
              aboveButtons: 12,
              sliver: rowsWithKeptFocus(
                state.rows,
                keyOf: (row) => ValueKey(row.id),
                rowOf: NotificationRowView.new,
              ),
            ),
    );
  }

  static Widget _emptySheet(BuildContext context, String text, Widget close) {
    final osml = context.osml;
    return Sheet(
      name: _name,
      width: .wide,
      buttons: [close],
      child: Text(
        text,
        style: osml.type(.body).copyWith(color: osml.color(.textMuted)),
      ),
    );
  }
}
