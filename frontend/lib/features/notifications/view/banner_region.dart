import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/features/notifications/notifications_viewmodel.dart';
import 'package:frontend/features/notifications/view/severity_look.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/more_notices_row.dart';
import 'package:frontend/ui/design/notice_banner.dart';
import 'package:frontend/ui/design/osml_theme.dart';

/// The banner of the most severe notification and, when there are more, one
/// row for them. Takes no room without a banner.
class BannerRegion extends ConsumerWidget {
  const BannerRegion({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final (banner, more) = ref.watch(
      notificationsStateProvider.select(
        (now) => (now.banner, now.moreBanners.length),
      ),
    );
    if (banner == null) return const SizedBox.shrink();
    final commands = ref.read(notificationsCommandsProvider);
    return OsmlLayoutBuilder(
      builder: (context, layout) {
        final side = layout.responsive<double>(compact: 10, wide: 0);
        final top = layout.responsive<double>(compact: 8, wide: 0);
        final bottom = more > 0 ? 4.0 : 6.0;
        return ColoredBox(
          color: context.osml.color(.background),
          child: Padding(
            padding: EdgeInsets.fromLTRB(side, top, side, bottom),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _bannerOf(banner, commands),
                if (more > 0) ...[
                  const SizedBox(height: 4),
                  MoreNoticesRow(
                    count: more,
                    onTap: commands.openPopup,
                    onDismiss: commands.dismissMoreBanners,
                  ),
                ],
              ],
            ),
          ),
        );
      },
    );
  }

  static Widget _bannerOf(
    NotificationRow row,
    NotificationsCommands commands,
  ) => NoticeBanner(
    severity: noticeSeverityOf(row.severity),
    title: row.title,
    detail: row.detail,
    progress: switch (row.progress) {
      null => null,
      final part => (part: part),
    },
    onTap: commands.openPopup,
    onDismiss: () => commands.dismissBanner(row.id),
  );
}
