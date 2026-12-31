import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show ProviderListenable;
import 'package:frontend/features/stats/stats_viewmodel.dart';
import 'package:frontend/features/stats/view/stats_picker_grid.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/panel_paper.dart';
import 'package:frontend/ui/design/tokens.dart';

/// The period picker, on a sheet of paper [width] wide: a page of days, months
/// or years, with buttons to turn it, one for the current period and one to
/// close it.
class StatsPickerSheet extends ConsumerStatefulWidget {
  const StatsPickerSheet({
    super.key,
    required this.state,
    required this.commands,
    required this.width,
  });

  /// Those of the page under the sheet.
  final ProviderListenable<PeriodState> state;
  final ProviderListenable<PeriodCommands> commands;

  final double width;

  @override
  ConsumerState<StatsPickerSheet> createState() => _StatsPickerSheetState();
}

class _StatsPickerSheetState extends ConsumerState<StatsPickerSheet> {
  static const _margins = PaperMargins(
    side: 12,
    top: 16,
    bottom: 16,
    belowName: 0,
  );

  /// The last state with a picker, which stays drawn while the sheet closes.
  PeriodState? _shown;

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(widget.state);
    final commands = ref.watch(widget.commands);
    if (state.picker != null) _shown = state;
    final shown = _shown;
    if (shown == null) return const SizedBox.shrink();
    final picker = shown.picker!;
    final form = PickerForm.of(shown.frame);
    return PanelBox(
      name: 'Choose a ${shown.frame.label.toLowerCase()}',
      sizeIn: (_, room) => Size(widget.width, room.height),
      builder: (_) => PanelPaper(
        margins: _margins,
        name: null,
        foot: _foot(shown, commands),
        child: Column(
          crossAxisAlignment: .stretch,
          children: [
            _Head(picker, commands, form: form),
            StatsPickerGrid(picker, commands, form: form),
          ],
        ),
      ),
    );
  }

  Widget _foot(PeriodState state, PeriodCommands commands) => Row(
    mainAxisAlignment: .spaceBetween,
    children: [
      Flexible(
        child: Button(
          label: state.frame.currentLabel!,
          enabled: state.period!.canGoToCurrent,
          onTap: commands.pressCurrentPeriod,
        ),
      ),
      SizedBox(
        width: 110,
        child: Button(label: 'Close', onTap: commands.closePicker),
      ),
    ],
  );
}

/// The name of the page between the buttons that turn it.
class _Head extends StatelessWidget {
  const _Head(this.picker, this.commands, {required this.form});

  final StatsPicker picker;
  final PeriodCommands commands;
  final PickerForm form;

  static const _signWidth = 44.0;

  @override
  Widget build(BuildContext context) => Row(
    children: [
      SizedBox(
        width: _signWidth,
        child: Button.signOnly(
          sign: .back,
          label: 'Previous ${form.pageWord}',
          kind: .quiet,
          onTap: commands.pressPickerPrevious,
        ),
      ),
      Expanded(
        child: Text(
          picker.title,
          textAlign: .center,
          style: context.osml
              .type(.body)
              .copyWith(
                color: context.osml.color(.text),
                fontWeight: OsmlWeight.strong,
              ),
        ),
      ),
      SizedBox(
        width: _signWidth,
        child: Button.signOnly(
          sign: .forward,
          label: 'Next ${form.pageWord}',
          enabled: picker.canGoNext,
          onTap: commands.pressPickerNext,
        ),
      ),
    ],
  );
}
