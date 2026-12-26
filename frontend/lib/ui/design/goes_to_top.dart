import 'package:flutter/widgets.dart';

import 'page_frame_scope.dart';

/// For a page that goes to its top when the frame asks for it: each time
/// [PageFrameScope.toTopCount] rises.
mixin GoesToTop<W extends StatefulWidget> on State<W> {
  int? _toTopCount;

  void scrollToTop();

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final before = _toTopCount;
    final count = _toTopCount = PageFrameScope.toTopCountOf(context);
    if (before != null && count != null && count > before) scrollToTop();
  }
}
