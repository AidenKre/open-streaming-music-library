import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:frontend/ui/common/status_line.dart';

/// Why something failed or cannot be done: a [sentence] that comes into view
/// and that a screen reader says when it appears.
class AnnouncedFailure extends StatelessWidget {
  const AnnouncedFailure(this.sentence, {super.key});

  final String sentence;

  @override
  Widget build(BuildContext context) => KeptInView(
    sentence,
    child: Semantics(
      container: true,
      liveRegion: true,
      child: StatusLine.failed(sentence),
    ),
  );
}

/// Scrolls to [child] when it comes with a [sentence] or gets another one: the
/// sheet may be too low for all that is on it.
class KeptInView extends StatefulWidget {
  const KeptInView(this.sentence, {super.key, required this.child});

  final String? sentence;
  final Widget child;

  @override
  State<KeptInView> createState() => _KeptInViewState();
}

class _KeptInViewState extends State<KeptInView> {
  @override
  void initState() {
    super.initState();
    _bringIntoView();
  }

  @override
  void didUpdateWidget(KeptInView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.sentence != oldWidget.sentence) _bringIntoView();
  }

  void _bringIntoView() {
    if (widget.sentence == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(
        Scrollable.ensureVisible(context, alignmentPolicy: .keepVisibleAtEnd),
      );
    });
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
