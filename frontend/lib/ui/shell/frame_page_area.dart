import 'dart:math';

import 'package:flutter/widgets.dart';

enum _Part { topBar, page, banners }

/// The [page] below the [topBar], if there is one, and above the [banners],
/// all three as wide as this is.
///
/// The [banners] are laid out first, in at most [maxBannersHeight] and in no
/// more than leaves the [page] its [minPageHeight]. The [page] takes the rest,
/// which is less than that only where the bars around it leave less.
class FramePageArea extends StatelessWidget {
  const FramePageArea({
    super.key,
    required this.topBar,
    required this.page,
    required this.minPageHeight,
    required this.banners,
    required this.maxBannersHeight,
  });

  final Widget? topBar;
  final Widget page;
  final double minPageHeight;
  final Widget banners;
  final double maxBannersHeight;

  @override
  Widget build(BuildContext context) => CustomMultiChildLayout(
    delegate: _PageAreaLayout(
      minPageHeight: minPageHeight,
      maxBannersHeight: maxBannersHeight,
    ),
    children: [
      if (topBar case final topBar?) LayoutId(id: _Part.topBar, child: topBar),
      LayoutId(id: _Part.page, child: page),
      LayoutId(id: _Part.banners, child: banners),
    ],
  );
}

class _PageAreaLayout extends MultiChildLayoutDelegate {
  _PageAreaLayout({
    required this.minPageHeight,
    required this.maxBannersHeight,
  });

  final double minPageHeight;
  final double maxBannersHeight;

  @override
  void performLayout(Size size) {
    double heightOf(_Part part, {required double atMost}) => layoutChild(
      part,
      BoxConstraints.tightFor(
        width: size.width,
      ).copyWith(maxHeight: max(0, atMost)),
    ).height;

    final pageTop = hasChild(_Part.topBar)
        ? heightOf(_Part.topBar, atMost: size.height)
        : 0.0;
    final room = size.height - pageTop;
    final bannersHeight = heightOf(
      _Part.banners,
      atMost: min(maxBannersHeight, room - minPageHeight),
    );
    final pageHeight = room - bannersHeight;
    layoutChild(_Part.page, BoxConstraints.tight(Size(size.width, pageHeight)));
    positionChild(_Part.page, Offset(0, pageTop));
    positionChild(_Part.banners, Offset(0, pageTop + pageHeight));
  }

  @override
  bool shouldRelayout(_PageAreaLayout old) =>
      minPageHeight != old.minPageHeight ||
      maxBannersHeight != old.maxBannersHeight;
}
