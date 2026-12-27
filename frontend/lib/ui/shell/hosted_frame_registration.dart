import 'package:flutter/widgets.dart';
import 'package:frontend/ui/design/page_frame_scope.dart';
import 'package:frontend/ui/shell/app_root.dart';

/// The [FrameRegistration] of a frame that is the root of a session host, for
/// a place inside that frame. While anything on the host lies over the frame,
/// its bars leave nothing clear for a panel and take no room from a toast.
class HostedFrameRegistration extends StatefulWidget {
  const HostedFrameRegistration({
    super.key,
    required this.opener,
    required this.bottomHeight,
    required this.child,
  });

  final DestinationOpener opener;

  /// [FrameRegistration.bottomHeight] while nothing covers the frame.
  final double bottomHeight;

  final Widget child;

  @override
  State<HostedFrameRegistration> createState() =>
      _HostedFrameRegistrationState();
}

class _HostedFrameRegistrationState extends State<HostedFrameRegistration> {
  bool _isCovered = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _isCovered = !(ModalRoute.isCurrentOf(context) ?? true);
    // A panel that is open follows the area, and may be built already.
    final area = PageFrameScope.panelAreaOf(context);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) area.setBarCovered(_isCovered);
    });
  }

  @override
  Widget build(BuildContext context) => FrameRegistration(
    opener: widget.opener,
    area: PageFrameScope.panelAreaOf(context),
    bottomHeight: _isCovered ? 0 : widget.bottomHeight,
    child: widget.child,
  );
}
