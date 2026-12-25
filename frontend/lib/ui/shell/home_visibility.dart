import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/models/app/navigation.dart';
import 'package:frontend/services/app_lifecycle_service.dart';
import 'package:frontend/ui/home/home_suggestions_controller.dart';

/// Tells the [HomeSuggestionsControls] whether the root of Home is what the
/// tabs show and the app itself is visible: once after the first frame, and
/// then at each change. A page or a sheet above the frame changes nothing.
class HomeVisibility extends ConsumerStatefulWidget {
  const HomeVisibility({super.key, required this.child});

  final Widget child;

  @override
  ConsumerState<HomeVisibility> createState() => _HomeVisibilityState();
}

class _HomeVisibilityState extends ConsumerState<HomeVisibility> {
  late final AppLifecycleListener _lifecycle;
  late bool _isAppVisible;
  bool? _told;

  @override
  void initState() {
    super.initState();
    final atStart = WidgetsBinding.instance.lifecycleState;
    _isAppVisible = atStart == null
        ? ref.read(appIsInFrontProvider)
        : _isVisibleIn(atStart);
    _lifecycle = AppLifecycleListener(
      onStateChange: (state) {
        _isAppVisible = _isVisibleIn(state);
        _tell();
      },
    );
    ref.listenManual(navigationProvider.select(_isHomeShown), (_, _) {
      if (_told != null) _tell();
    });
    WidgetsBinding.instance.addPostFrameCallback((_) => _tell());
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    super.dispose();
  }

  static bool _isVisibleIn(AppLifecycleState state) =>
      state == .resumed || state == .inactive;

  static bool _isHomeShown(NavigationState now) =>
      now.tab == .home && now.pages.isEmpty;

  void _tell() {
    if (!mounted) return;
    final isVisible =
        _isAppVisible && _isHomeShown(ref.read(navigationProvider));
    if (isVisible == _told) return;
    _told = isVisible;
    ref.read(homeSuggestionsControlsProvider).setHomeVisible(isVisible);
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
