import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

/// For a state that follows something that also changes while the tree is
/// built, when [setState] is refused.
mixin StateAfterBuild<W extends StatefulWidget> on State<W> {
  late Listenable _heard;

  /// What the widget gives to follow. The state changes over when it gives
  /// another.
  Listenable get followed;

  /// Reads [followed] into the fields of the state: at first, after each change
  /// and when it is another.
  void takeFollowed();

  @override
  void initState() {
    super.initState();
    _heard = followed..addListener(followedChanged);
    takeFollowed();
  }

  @override
  void didUpdateWidget(W oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (followed == _heard) return;
    _heard.removeListener(followedChanged);
    _heard = followed..addListener(followedChanged);
    takeFollowed();
  }

  @override
  void dispose() {
    _heard.removeListener(followedChanged);
    super.dispose();
  }

  /// Runs at once at a change. In the midst of a build the state takes it when
  /// the frame is drawn, and not at all when it has left the tree by then.
  @mustCallSuper
  void followedChanged() {
    final scheduler = SchedulerBinding.instance;
    if (scheduler.schedulerPhase == SchedulerPhase.persistentCallbacks) {
      scheduler.addPostFrameCallback((_) {
        if (mounted) setState(takeFollowed);
      });
    } else {
      setState(takeFollowed);
    }
  }
}
