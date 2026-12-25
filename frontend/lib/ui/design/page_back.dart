import 'package:flutter/widgets.dart';

/// Asks [onBack] first when the route of [child] is to pop: it answers true
/// when it did a step of the page's own way back.
///
/// The route pops when it answers false, unless another part of the route
/// refuses that, as a [PopScope] in [child] can. Without it the route pops like
/// any other.
class PageBack extends StatefulWidget {
  const PageBack({super.key, required this.onBack, required this.child});

  final bool Function()? onBack;
  final Widget child;

  @override
  State<PageBack> createState() => _PageBackState();
}

class _PageBackState extends State<PageBack> {
  late final _entry = _BackEntry(_wasAskedToPop);
  ModalRoute<Object?>? _route;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _entry.canPopNotifier.value = widget.onBack == null;
    final route = ModalRoute.of(context);
    if (route == _route) return;
    _route?.unregisterPopEntry(_entry);
    _route = route?..registerPopEntry(_entry);
  }

  @override
  void didUpdateWidget(PageBack oldWidget) {
    super.didUpdateWidget(oldWidget);
    _entry.canPopNotifier.value = widget.onBack == null;
  }

  @override
  void dispose() {
    _route?.unregisterPopEntry(_entry);
    _entry.canPopNotifier.dispose();
    super.dispose();
  }

  void _wasAskedToPop(bool didPop, Object? result) {
    final onBack = widget.onBack;
    // Without a step of its own the page did not refuse: another part of the
    // route did.
    if (didPop || onBack == null || onBack()) return;
    final navigator = Navigator.of(context);
    if (navigator.canPop() && !_othersRefuse) navigator.pop(result);
  }

  /// Whether a part of the route other than this one refuses the pop. They have
  /// been told of it, so the route is not asked to pop once more.
  bool get _othersRefuse =>
      _entry.canPopNotifier.leftOut(() => _route?.popDisposition) == .doNotPop;

  @override
  Widget build(BuildContext context) => widget.child;
}

class _BackEntry extends PopEntry<Object?> {
  _BackEntry(this._onPop);

  final void Function(bool didPop, Object? result) _onPop;

  @override
  final _CanPop canPopNotifier = _CanPop();

  @override
  void onPopInvokedWithResult(bool didPop, Object? result) =>
      _onPop(didPop, result);
}

/// Whether the page lets its route pop.
class _CanPop extends ValueNotifier<bool> {
  _CanPop() : super(true);

  bool _isLeftOut = false;

  @override
  bool get value => _isLeftOut || super.value;

  /// What [ask] answers when this refuses nothing. Nobody is told of a change,
  /// for there is none.
  T leftOut<T>(T Function() ask) {
    _isLeftOut = true;
    try {
      return ask();
    } finally {
      _isLeftOut = false;
    }
  }
}
