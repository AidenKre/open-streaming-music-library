import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/features/notifications/notifications_viewmodel.dart';
import 'package:frontend/models/count_text.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/text_scale_cap.dart';

/// The bell, with [count] beside it where there is one. It is as wide on a
/// wide layout with a number as without, so that what stands beside it stays.
class Bell extends StatelessWidget {
  const Bell({super.key, required this.count, required this.onTap});

  final int? count;
  final VoidCallback onTap;

  /// Its width from the wide class on, and the most it takes below.
  static const _wideWidth = 84.0;
  static const _narrowWidth = 64.0;

  @override
  Widget build(BuildContext context) => OsmlTextScaleCap(
    child: OsmlLayoutBuilder(
      builder: (context, layout) => layout.atLeast(.wide)
          ? SizedBox(width: _wideWidth * textScaleOf(context), child: _button())
          : ConstrainedBox(
              constraints: BoxConstraints(
                maxWidth: _narrowWidth * textScaleOf(context),
              ),
              child: _button(),
            ),
    ),
  );

  Widget _button() {
    final count = this.count;
    if (count == null) {
      return Button.signOnly(
        sign: .notifications,
        label: 'Notifications',
        kind: .quiet,
        onTap: onTap,
      );
    }
    return Button(
      label: '$count',
      spokenLabel: countText(count, '1 notification', 'notifications'),
      kind: .primary,
      sign: .notifications,
      onTap: onTap,
    );
  }
}

/// The bell of the frame: the number of the notifications, and a press opens
/// their pop-up.
class BellSection extends ConsumerWidget {
  const BellSection({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) => Bell(
    count: ref.watch(notificationsStateProvider.select((now) => now.bellCount)),
    onTap: ref.read(notificationsCommandsProvider).openPopup,
  );
}
