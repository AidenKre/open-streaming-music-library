import 'package:flutter/widgets.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/shell/shell_banner_region.dart';

/// The [banners] across the page area or, where the frame [isWide], in the
/// right column of the page. Beside the docked queue that column is narrower.
class FrameBannerColumn extends StatelessWidget {
  const FrameBannerColumn({
    super.key,
    required this.isWide,
    required this.isQueueDocked,
    required this.banners,
  });

  final bool isWide;
  final bool isQueueDocked;
  final List<Widget> banners;

  @override
  Widget build(BuildContext context) {
    final osml = context.osml;
    final (:width, :right) = switch (isWide) {
      false => (width: double.infinity, right: 0.0),
      true when isQueueDocked => (width: 284.0, right: 26.0),
      true => (width: 336.0, right: 64.0),
    };
    return Padding(
      padding: EdgeInsets.only(right: right),
      child: Align(
        alignment: Alignment.topRight,
        heightFactor: 1,
        child: SizedBox(
          width: width,
          child: LayoutBuilder(
            builder: (_, room) => ShellBannerRegion(
              maxHeight: room.maxHeight,
              ground: osml.color(.background),
              countStyle: osml
                  .type(.detail)
                  .copyWith(color: osml.color(.textMuted)),
              banners: banners,
            ),
          ),
        ),
      ),
    );
  }
}
