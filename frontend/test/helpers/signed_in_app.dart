import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/ui/design/panel_area.dart';
import 'package:frontend/ui/session/session_host.dart';
import 'package:frontend/ui/shell/app_root.dart';
import 'package:frontend/ui/shell/destination_switch.dart';
import 'package:frontend/ui/shell/signed_in_frame.dart';
import 'package:frontend/ui/shell/tab_navigators.dart';
import 'package:frontend/ui/startup_gate.dart';

/// The app as someone who is signed in has it: the frame in the session host,
/// below the app root. Needs the providers of a session.
///
/// [root] stands in place of the frame. Destinations from the effects queue
/// are opened as the frame opens them.
Widget signedInApp({Widget? root}) => AppRoot(
  child: root == null ? _signedIn : _sessionHost(_FrameStandIn(child: root)),
);

/// The signed-in app without the bars of the frame. [page] is the root of every
/// tab, and what it opens comes above it.
Widget signedInAppWith(Widget page) =>
    signedInApp(root: TabNavigators(rootOf: (_) => page));

/// The sign-in gate, which shows the signed-in app during a live session.
Widget signInGate() => AppRoot(child: StartupGate(signedIn: _signedIn));

final _signedIn = _sessionHost(
  const SignedInFrame(markLettering: 'north radio', markLabel: 'North Radio'),
);

Widget _sessionHost(Widget root) => SessionHost(root: root, pageOf: pageToPush);

class _FrameStandIn extends ConsumerStatefulWidget {
  const _FrameStandIn({required this.child});

  final Widget child;

  @override
  ConsumerState<_FrameStandIn> createState() => _FrameStandInState();
}

class _FrameStandInState extends ConsumerState<_FrameStandIn>
    implements DestinationOpener {
  final _area = PanelArea();

  @override
  void dispose() {
    _area.dispose();
    super.dispose();
  }

  @override
  bool takesPlaceOfScreen(Destination destination) =>
      ref.read(destinationSwitchProvider)(destination).takesPlaceOfScreen;

  @override
  void open(Destination destination) =>
      openDestination(context, ref, destination);

  @override
  Widget build(BuildContext context) =>
      FrameRegistration(opener: this, area: _area, child: widget.child);
}
