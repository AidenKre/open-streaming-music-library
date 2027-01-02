import 'dart:math';

import 'package:flutter/widgets.dart';

enum _Part { topBar, page, docked, banners }

/// The [page] below the [topBar], if there is one, and above the [banners] or
/// under them. At the right of the page, as high as it, stands what is
/// [docked], in the width it asks for.
///
/// The [banners] get the width of the page, at most [maxBannersHeight] and no
/// more than leaves the [page] its [minPageHeight]. The [page] takes the rest,
/// which is less than that only where the bars around it leave less. Where
/// [bannersLieOverPage] it goes on under them.
class FramePageArea extends StatelessWidget {
  const FramePageArea({
    super.key,
    required this.topBar,
    required this.page,
    this.docked,
    required this.minPageHeight,
    required this.banners,
    this.bannersLieOverPage = false,
    required this.maxBannersHeight,
  });

  final Widget? topBar;
  final Widget page;
  final Widget? docked;
  final double minPageHeight;
  final Widget banners;
  final bool bannersLieOverPage;
  final double maxBannersHeight;

  @override
  Widget build(BuildContext context) => CustomMultiChildLayout(
    delegate: _PageAreaLayout(
      minPageHeight: minPageHeight,
      maxBannersHeight: maxBannersHeight,
      bannersLieOverPage: bannersLieOverPage,
    ),
    children: [
      if (topBar case final topBar?) LayoutId(id: _Part.topBar, child: topBar),
      LayoutId(id: _Part.page, child: page),
      if (docked case final docked?) LayoutId(id: _Part.docked, child: docked),
      LayoutId(id: _Part.banners, child: banners),
    ],
  );
}

class _PageAreaLayout extends MultiChildLayoutDelegate {
  _PageAreaLayout({
    required this.minPageHeight,
    required this.maxBannersHeight,
    required this.bannersLieOverPage,
  });

  final double minPageHeight;
  final double maxBannersHeight;
  final bool bannersLieOverPage;

  @override
  void performLayout(Size size) {
    double heightOf(_Part part, {required double width, double? atMost}) =>
        layoutChild(
          part,
          BoxConstraints.tightFor(
            width: width,
          ).copyWith(maxHeight: max(0, atMost ?? size.height)),
        ).height;

    final pageTop = hasChild(_Part.topBar)
        ? heightOf(_Part.topBar, width: size.width)
        : 0.0;
    final room = size.height - pageTop;
    final pageWidth = size.width - _layOutDocked(size.width, room);
    final bannersHeight = heightOf(
      _Part.banners,
      width: pageWidth,
      atMost: min(maxBannersHeight, room - minPageHeight),
    );
    final pageHeight = bannersLieOverPage ? room : room - bannersHeight;
    layoutChild(_Part.page, BoxConstraints.tight(Size(pageWidth, pageHeight)));
    positionChild(_Part.page, Offset(0, pageTop));
    if (hasChild(_Part.docked)) {
      positionChild(_Part.docked, Offset(pageWidth, pageTop));
    }
    positionChild(_Part.banners, Offset(0, size.height - bannersHeight));
  }

  /// The width that what is docked takes of [width].
  double _layOutDocked(double width, double height) => !hasChild(_Part.docked)
      ? 0
      : layoutChild(
          _Part.docked,
          BoxConstraints.tightFor(height: height).copyWith(maxWidth: width),
        ).width;

  @override
  bool shouldRelayout(_PageAreaLayout old) =>
      minPageHeight != old.minPageHeight ||
      maxBannersHeight != old.maxBannersHeight ||
      bannersLieOverPage != old.bannersLieOverPage;
}
