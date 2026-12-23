import 'package:flutter/material.dart';
import 'package:frontend/ui/shell/shell_chrome.dart';

/// The banners above the bar at the bottom. Each banner decides its own
/// visibility; their MEASURED heights tell the region whether it fits in
/// [maxHeight]. When it doesn't, the region is capped, scrolls, and shows a
/// 'Notifications (n)' label counting the banners actually shown, in
/// [countStyle] on [ground].
class ShellBannerRegion extends StatefulWidget {
  const ShellBannerRegion({
    super.key,
    required this.maxHeight,
    required this.ground,
    required this.countStyle,
    required this.banners,
  });

  final double maxHeight;
  final Color ground;
  final TextStyle? countStyle;

  /// Two of the same type need keys.
  final List<Widget> banners;

  @override
  State<ShellBannerRegion> createState() => _ShellBannerRegionState();
}

class _ShellBannerRegionState extends State<ShellBannerRegion> {
  final _heights = <Key, double>{};

  Key _keyOf(Widget banner) => ValueKey(banner.key ?? banner.runtimeType);

  @override
  Widget build(BuildContext context) {
    final shown = {for (final b in widget.banners) _keyOf(b)};
    _heights.removeWhere((k, _) => !shown.contains(k));
    final content = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final banner in widget.banners)
          MeasuredSize(
            key: _keyOf(banner),
            onChange: (size) {
              if (mounted) {
                setState(() => _heights[_keyOf(banner)] = size.height);
              }
            },
            child: banner,
          ),
      ],
    );
    final total = _heights.values.fold<double>(0, (a, b) => a + b);
    final isCapped = total > widget.maxHeight;
    final count = _heights.values.where((h) => h > 0).length;
    // The heights are known a frame late: until then, and while the banners
    // fit, they stand in the same scroll view without the label.
    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: widget.maxHeight),
      child: Material(
        type: isCapped ? MaterialType.canvas : MaterialType.transparency,
        color: isCapped ? widget.ground : null,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (isCapped)
              ConstrainedBox(
                constraints: BoxConstraints(maxHeight: widget.maxHeight),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 2),
                  child: Text(
                    'Notifications ($count)',
                    style: widget.countStyle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
            Flexible(
              child: SingleChildScrollView(primary: false, child: content),
            ),
          ],
        ),
      ),
    );
  }
}
