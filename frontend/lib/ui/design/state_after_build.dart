import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

/// For a state that follows something that also changes while the tree is
/// built, when [setState] is refused.
mixin StateAfterBuild<W extends StatefulWidget> on State<W> {
  /// As [setState], but in the midst of a build it waits until the frame is
  /// drawn. [change] does not run when this has left the tree by then.
  void setStateAfterBuild(VoidCallback change) {
    final scheduler = SchedulerBinding.instance;
    if (scheduler.schedulerPhase == SchedulerPhase.persistentCallbacks) {
      scheduler.addPostFrameCallback((_) {
        if (mounted) setState(change);
      });
    } else {
      setState(change);
    }
  }
}
