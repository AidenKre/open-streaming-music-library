import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/features/uploads/uploads_viewmodel.dart';
import 'package:frontend/features/uploads/view/uploads_measures.dart';
import 'package:frontend/models/count_text.dart';
import 'package:frontend/models/upload_filter.dart';
import 'package:frontend/models/upload_list_text.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/rule.dart';
import 'package:frontend/ui/design/spaced_capitals.dart';
import 'package:frontend/ui/design/switch.dart';
import 'package:frontend/ui/design/tokens.dart';

/// 'Filter' and the chips, each with how many files are under it. On a wide
/// layout they stand beside each other, with a rule below.
class UploadFilterRow extends StatelessWidget {
  const UploadFilterRow(
    this.chips, {
    super.key,
    required this.measures,
    required this.onChosen,
  });

  final List<UploadChip> chips;
  final UploadsMeasures measures;
  final ValueChanged<UploadFilter> onChosen;

  @override
  Widget build(BuildContext context) {
    const label = SpacedCapitals('Filter', ink: .textMuted);
    final buttons = Wrap(
      spacing: measures.chipGap,
      runSpacing: 2,
      children: [for (final chip in chips) _chip(chip)],
    );
    if (!measures.isWide) {
      return Padding(
        padding: EdgeInsets.only(
          left: measures.left,
          right: measures.right,
          top: UploadsMeasures.aboveFilter,
        ),
        child: Column(
          crossAxisAlignment: .start,
          children: [
            Padding(
              padding: EdgeInsets.only(left: context.osml.space(.xs)),
              child: label,
            ),
            buttons,
          ],
        ),
      );
    }
    return Column(
      crossAxisAlignment: .stretch,
      children: [
        Padding(
          padding: EdgeInsets.only(
            left: UploadsMeasures.filterLeft,
            right: measures.right,
          ),
          child: Row(
            crossAxisAlignment: .start,
            children: [
              Container(
                constraints: const BoxConstraints(minWidth: 68),
                padding: EdgeInsets.only(
                  top: UploadsMeasures.aboveFilterBeside,
                  right: context.osml.space(.sm),
                ),
                child: label,
              ),
              Expanded(child: buttons),
            ],
          ),
        ),
        Padding(
          padding: EdgeInsets.only(
            left: UploadsMeasures.ruleLeft,
            right: measures.right,
          ),
          child: const Rule(color: .borderStrong, seed: 14),
        ),
      ],
    );
  }

  Widget _chip(UploadChip chip) {
    final button = Button(
      label: '${uploadFilterLabel(chip.filter)} ${formatCount(chip.count)}',
      kind: chip.isChosen ? .primary : .outlined,
      onTap: () => onChosen(chip.filter),
    );
    return MergeSemantics(
      child: Semantics(
        selected: chip.isChosen,
        child: OsmlLayoutBuilder(
          builder: (context, layout) => SizedBox(
            width: button.widthAt(context, layout) - measures.chipTrim,
            child: button,
          ),
        ),
      ),
    );
  }
}

/// The switch 'Import without review' with its words before it.
class ImportSwitchRow extends ConsumerWidget {
  const ImportSwitchRow({super.key, required this.measures});

  final UploadsMeasures measures;

  static const _label = 'Import without review';

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isOn = ref.watch(
      uploadAddingStateProvider.select((adding) => adding.importWithoutReview),
    );
    final commands = ref.watch(uploadAddingCommandsProvider);
    final osml = context.osml;
    return Padding(
      padding: EdgeInsets.only(
        left: measures.left + osml.space(.xs),
        right: measures.switchRight,
        top: osml.space(.sm),
        bottom: osml.space(.sm),
      ),
      child: Row(
        children: [
          Expanded(
            child: ExcludeSemantics(
              child: Text(
                _label,
                style: osml
                    .type(.body)
                    .copyWith(
                      color: osml.color(.text),
                      fontWeight: OsmlWeight.label,
                    ),
              ),
            ),
          ),
          ConstrainedBox(
            constraints: const BoxConstraints(minWidth: 84),
            child: Switch(
              label: _label,
              isOn: isOn,
              onChanged: (isOn) => commands.setImportWithoutReview(isOn: isOn),
            ),
          ),
        ],
      ),
    );
  }
}
