import 'package:flutter/widgets.dart';
import 'package:frontend/ui/session/session_host.dart';
import 'package:frontend/ui/shell/app_shell.dart';
import 'package:frontend/ui/shell/destination_switch.dart';
import 'package:frontend/ui/startup_gate.dart';

/// The app as someone who is signed in has it: the shell in the session host.
/// [root] stands in place of the shell. Needs the providers of a session.
Widget signedInApp({Widget root = const AppShell()}) =>
    SessionHost(root: root, pageOf: pageToPush);

/// The sign-in gate, which shows the signed-in app during a live session.
Widget signInGate() => StartupGate(signedIn: signedInApp());
