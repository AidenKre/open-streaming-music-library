import 'package:flutter/rendering.dart' show ScrollCacheExtent;
import 'package:flutter/widgets.dart';

import 'page_frame_scope.dart';
import 'page_spec.dart';
import 'scrollbar.dart';
import 'text_scale_cap.dart';

/// For scroll views of covers: they build one screen past the visible one, so
/// those covers load ahead and no others.
const ScrollCacheExtent coverScrollCacheExtent = ScrollCacheExtent.viewport(1);

/// The one frame of every page: draws [spec] as a header and, below it, the
/// slivers of its body, in one scroll view with an [OsmlScrollbar] that builds
/// ahead as [coverScrollCacheExtent] says.
///
/// The header scrolls away with the body, but for what the spec says stays. The
/// template has no ground: what lies behind the page shows through, and the
/// body is not drawn behind what stays. It keeps clear of the padding of
/// [MediaQuery], and holds all text in it as [OsmlTextScaleCap] does.
///
/// From the [PageFrameScope] above it takes the bell, the place for the bottom
/// slot, the offset to start at and whether the scrollbar shows at first. It
/// tells the scope each new offset, and goes to its top when the scope's count
/// rises. Without a scope it starts at its top; without a place for it, it
/// draws the bottom slot itself, along its lower edge and below the end of the
/// body.
///
/// While the slim head stays shown, or stays hidden, scrolling builds neither
/// that nor the header again.
class PageTemplate extends StatefulWidget {
  const PageTemplate(this.spec, {super.key});

  final PageSpec spec;

  @override
  State<PageTemplate> createState() => _PageTemplateState();
}

class _PageTemplateState extends State<PageTemplate> {
  @override
  Widget build(BuildContext context) => throw UnimplementedError();
}
