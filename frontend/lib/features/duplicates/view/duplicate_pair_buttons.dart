import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/features/duplicates/duplicates_viewmodel.dart';
import 'package:frontend/features/duplicates/view/copy_letter.dart';
import 'package:frontend/features/duplicates/view/duplicates_measures.dart';
import 'package:frontend/models/duplicate_pair_status.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/reason_line.dart';

/// Below the copies: the Delete of each, and 'Not duplicates' or 'Restore',
/// which wide has between the two.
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

  static const _compactTop = 6.0;
  static const _wideTop = 18.0;
  static const _betweenDeletes = 10.0;
  static const _aboveDecide = 4.0;

  @override
  Widget build(BuildContext context) {
    final decide = _decide();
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
          : Column(
              crossAxisAlignment: .stretch,
              spacing: _aboveDecide,
              children: [
                Row(
                  crossAxisAlignment: .start,
                  spacing: _betweenDeletes,
                  children: [
                    for (final (copy, letter) in [
                      (pair.a, CopyLetter.a),
                      (pair.b, CopyLetter.b),
                    ])
                      Expanded(
                        child: DeleteCopyButton(
                          copy,
                          letter: letter,
                          fills: true,
                        ),
                      ),
                  ],
                ),
                decide,
              ],
            ),
    );
  }

  /// 'Not duplicates' for an open pair, 'Restore' for a dismissed one.
  Widget _decide() => ConstrainedBox(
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
}

/// Deletes [copy], and says how a deletion of the pair stands. The
/// button is left out where deleting is not offered; the sentence is not.
class DeleteCopyButton extends ConsumerWidget {
  const DeleteCopyButton(
    this.copy, {
    super.key,
    required this.letter,
    this.fills = false,
  });

  final DuplicateCopy copy;
  final CopyLetter letter;

  /// Whether it takes all the width it is given.
  final bool fills;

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
        label: 'Delete copy ${letter.letter}',
        spokenLabel: 'Delete ${letter.spoken(copy)}',
        kind: .destructive,
        enabled: canDelete,
        onTap: () => ref.read(copyActionsCommandsProvider).pressDelete(copy.id),
      ),
    );
    return Column(
      crossAxisAlignment: switch ((fills, letter)) {
        (true, _) => .stretch,
        (false, .a) => .start,
        (false, .b) => .end,
      },
      children: [if (offers) button, if (status != null) ReasonLine(status)],
    );
  }
}
