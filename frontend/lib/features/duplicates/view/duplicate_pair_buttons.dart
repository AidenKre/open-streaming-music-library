import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/features/duplicates/duplicates_viewmodel.dart';
import 'package:frontend/features/duplicates/view/duplicate_copy_panel.dart';
import 'package:frontend/features/duplicates/view/duplicates_measures.dart';
import 'package:frontend/models/duplicate_pair_status.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/reason_line.dart';

/// Below the copies: 'Not duplicates' or 'Restore', and on wide the Delete of
/// each copy under its panel.
class DuplicatePairButtons extends StatelessWidget {
  const DuplicatePairButtons(
    this.state,
    this.commands, {
    super.key,
    required this.pair,
    required this.measures,
  });

  final DuplicatesState state;
  final DuplicatesCommands commands;
  final DuplicatePair pair;
  final DuplicatesMeasures measures;

  static const _compactTop = 8.0;
  static const _wideTop = 18.0;

  @override
  Widget build(BuildContext context) {
    final decide = ConstrainedBox(
      constraints: const BoxConstraints(
        minWidth: DuplicatesMeasures.decideWidth,
        minHeight: DuplicatesMeasures.buttonHeight,
      ),
      child: Button(
        label: switch (state.filter) {
          DuplicatePairStatus.open => 'Not duplicates',
          DuplicatePairStatus.dismissed => 'Restore',
        },
        kind: .primary,
        enabled: state.canDecide,
        onTap: () => switch (state.filter) {
          DuplicatePairStatus.open => commands.pressSetAside(pair.id),
          DuplicatePairStatus.dismissed => commands.pressRestore(pair.id),
        },
      ),
    );
    return Padding(
      padding: EdgeInsets.fromLTRB(
        measures.panelLeft,
        measures == .wide ? _wideTop : _compactTop,
        measures.panelRight,
        context.osml.space(.lg),
      ),
      child: measures == .wide
          ? Row(
              crossAxisAlignment: .start,
              children: [
                Expanded(child: DeleteCopyButton(pair.a, letter: .a)),
                decide,
                Expanded(child: DeleteCopyButton(pair.b, letter: .b)),
              ],
            )
          : decide,
    );
  }
}

/// 'Delete this copy' of [copy], and how a deletion of the pair stands. The
/// button is left out where deleting is not offered; the sentence is not.
class DeleteCopyButton extends ConsumerWidget {
  const DeleteCopyButton(
    this.copy, {
    super.key,
    required this.letter,
    this.beside,
  });

  final DuplicateCopy copy;
  final CopyLetter letter;

  /// Stands at the right end of the line of the button, on compact.
  final Widget? beside;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final (offers, canDelete, status) = ref.watch(
      copyActionsStateProvider.select(
        (state) => (state.offersDelete, state.canDelete, state.deleteStatus),
      ),
    );
    final button = ConstrainedBox(
      constraints: const BoxConstraints(
        minWidth: DuplicatesMeasures.deleteWidth,
      ),
      child: Button(
        label: 'Delete this copy',
        spokenLabel: 'Delete this copy, ${letter.spoken(copy)}',
        kind: .destructive,
        enabled: canDelete,
        onTap: () => ref.read(copyActionsCommandsProvider).pressDelete(copy.id),
      ),
    );
    return Column(
      crossAxisAlignment: letter == .a || beside != null ? .start : .end,
      children: [
        _line(offers ? button : null),
        if (status != null) ReasonLine(status),
      ],
    );
  }

  Widget _line(Widget? delete) {
    final edit = beside;
    if (edit == null) return delete ?? const SizedBox.shrink();
    // They go on in a second line where one has no room for both.
    return SizedBox(
      width: double.infinity,
      child: Wrap(
        alignment: .spaceBetween,
        children: [delete ?? const SizedBox.shrink(), edit],
      ),
    );
  }
}
