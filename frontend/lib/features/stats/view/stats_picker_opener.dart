import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show ProviderListenable;
import 'package:frontend/features/stats/stats_viewmodel.dart';
import 'package:frontend/features/stats/view/stats_measures.dart';
import 'package:frontend/features/stats/view/stats_picker.dart';
import 'package:frontend/ui/common/panel_while_open.dart';
import 'package:frontend/ui/design/anchored_route.dart';
import 'package:frontend/ui/design/menu.dart';
import 'package:frontend/ui/design/page_frame_scope.dart';

/// Opens the picker over the page for as long as the state has one, below the
/// buttons of the period: across a narrow page, and at the right end of a wide
/// one. [builder] puts the key it is given on those buttons.
class StatsPickerOpener extends ConsumerStatefulWidget {
  const StatsPickerOpener({
    super.key,
    required this.state,
    required this.commands,
    required this.measures,
    required this.builder,
  });

  /// Those of the page.
  final ProviderListenable<PeriodState> state;
  final ProviderListenable<PeriodCommands> commands;
  final StatsMeasures measures;
  final Widget Function(Key buttonsKey) builder;

  @override
  ConsumerState<StatsPickerOpener> createState() => _StatsPickerOpenerState();
}

class _StatsPickerOpenerState extends ConsumerState<StatsPickerOpener> {
  final _buttons = GlobalKey();
  bool _isAsked = false;

  static const _besideOnCompact = 10.0;
  static const _widthOnWide = 400.0;

  /// The room between the buttons and the picker, besides that which the menu
  /// route leaves.
  static const _belowButtonsOnCompact = 2.0;
  static const _belowButtonsOnWide = 6.0;

  @override
  Widget build(BuildContext context) {
    final isOpen = ref.watch(
      widget.state.select((state) => state.picker != null),
    );
    if (isOpen && !_isAsked) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _open();
      });
    }
    _isAsked = isOpen;
    return widget.builder(_buttons);
  }

  void _open() {
    final page = menuAnchorOf(context);
    final buttons = menuAnchorOf(_buttons.currentContext!);
    final isCompact = widget.measures == .compact;
    final width = isCompact ? page.width - 2 * _besideOnCompact : _widthOnWide;
    final left = isCompact
        ? page.left + _besideOnCompact
        : page.right - widget.measures.right - width;
    final below = isCompact ? _belowButtonsOnCompact : _belowButtonsOnWide;
    final anchor = Rect.fromLTRB(
      left,
      buttons.top,
      left + width,
      buttons.bottom + below,
    );
    openPanelWhile(
      context,
      ref,
      state: widget.state,
      isOpen: (state) => state.picker != null,
      route: () => AnchoredRoute(
        area: PageFrameScope.panelAreaOf(context),
        anchor: anchor,
        builder: (_) => StatsPickerSheet(
          state: widget.state,
          commands: widget.commands,
          width: width,
        ),
      ),
      onDismissed: () => ref.read(widget.commands).closePicker(),
    );
  }
}
