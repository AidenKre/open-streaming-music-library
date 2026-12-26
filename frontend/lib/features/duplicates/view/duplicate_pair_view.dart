import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/features/duplicates/duplicates_viewmodel.dart';
import 'package:frontend/features/duplicates/view/duplicate_copy_panel.dart';
import 'package:frontend/features/duplicates/view/duplicate_pair_buttons.dart';
import 'package:frontend/features/duplicates/view/duplicate_pair_head.dart';
import 'package:frontend/features/duplicates/view/duplicates_measures.dart';
import 'package:frontend/models/byte_text.dart';
import 'package:frontend/models/ui/track_ui.dart';

/// The pair on screen: its place, the two copies and what can be done.
class DuplicatePairView extends ConsumerWidget {
  const DuplicatePairView(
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

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // The tracks change with the library, not with a preview.
    final (trackA, trackB) = ref.watch(
      copyActionsStateProvider.select(
        (state) =>
            (state.copies[pair.a.id]?.track, state.copies[pair.b.id]?.track),
      ),
    );
    final isWide = measures == .wide;
    final differInName =
        (pair.a.title, pair.a.artist) != (pair.b.title, pair.b.artist);
    Widget panel(CopyLetter letter, TrackUI? own, TrackUI? other) =>
        DuplicateCopyPanel(
          letter == .a ? pair.a : pair.b,
          letter: letter,
          track: own,
          fileFacts: _fileFacts(own, other),
          showsName: isWide || differInName,
          measures: measures,
        );
    final panels = [panel(.a, trackA, trackB), panel(.b, trackB, trackA)];
    return Column(
      crossAxisAlignment: .stretch,
      children: [
        DuplicatePairHead(
          state,
          commands,
          pair: pair,
          coverArtId: trackA?.coverArtId,
          measures: measures,
        ),
        Padding(
          padding: EdgeInsets.only(
            left: measures.panelLeft,
            right: measures.panelRight,
          ),
          child: isWide
              ? Row(
                  crossAxisAlignment: .start,
                  spacing: measures.betweenPanels,
                  children: [for (final it in panels) Expanded(child: it)],
                )
              : Column(
                  crossAxisAlignment: .stretch,
                  spacing: measures.betweenPanels,
                  children: panels,
                ),
        ),
        DuplicatePairButtons(state, commands, pair: pair, measures: measures),
      ],
    );
  }

  /// The bit depth and the size of the file of [own], each only when it is
  /// known, and marked only when that of [other] is known and reads otherwise.
  static List<DuplicateFact> _fileFacts(TrackUI? own, TrackUI? other) {
    DuplicateFact fact(String label, String value, String? otherValue) =>
        DuplicateFact(
          label: label,
          value: value,
          isDifferent: otherValue != null && otherValue != value,
        );
    String? bits(TrackUI? track) => switch (track?.bitDepth) {
      null => null,
      final bits => '$bits bit',
    };
    String? size(TrackUI? track) => switch (track?.masterSizeBytes) {
      null => null,
      final bytes => formatBytesBriefly(bytes),
    };
    return [
      if (bits(own) case final value?) fact('Bit depth', value, bits(other)),
      if (size(own) case final value?) fact('Size', value, size(other)),
    ];
  }
}
