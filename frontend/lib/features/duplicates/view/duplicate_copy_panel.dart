import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/features/duplicates/duplicates_viewmodel.dart';
import 'package:frontend/features/duplicates/view/duplicates_measures.dart';
import 'package:frontend/models/audio_preview.dart';
import 'package:frontend/models/byte_text.dart';
import 'package:frontend/models/duration_text.dart';
import 'package:frontend/models/facts_text.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/ui/common/cover.dart';
import 'package:frontend/ui/common/item_cover.dart';
import 'package:frontend/ui/common/preview_line.dart';
import 'package:frontend/ui/common/row_words.dart';
import 'package:frontend/ui/common/value_line.dart';
import 'package:frontend/ui/design/box.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/spaced_capitals.dart';
import 'package:frontend/ui/design/tokens.dart';

/// Which of the two copies of a pair a panel or a button is of.
enum CopyLetter {
  a('A', OsmlColor.firstInk),
  b('B', OsmlColor.secondInk);

  const CopyLetter(this.letter, this.ink);

  final String letter;
  final OsmlColor ink;

  /// [copy] as a screen reader tells it from the other one, which often has
  /// the same title and format.
  String spoken(DuplicateCopy copy) =>
      'copy $letter, ${copy.title}, ${copy.format}';
}

/// One copy of the pair: its player, what it is compared by and Edit tags.
class DuplicateCopyPanel extends ConsumerWidget {
  const DuplicateCopyPanel(
    this.copy, {
    super.key,
    required this.letter,
    required this.track,
    required this.showsName,
    required this.measures,
  });

  final DuplicateCopy copy;
  final CopyLetter letter;

  /// The copy in the library on this device; null while it is not there.
  final TrackUI? track;

  /// Whether the panel names the track, which wide always does.
  final bool showsName;

  final DuplicatesMeasures measures;

  static const _captionTop = 12.0;
  static const _captionSide = 16.0;
  static const _wideHeadInset = 22.0;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isPreviewed = ref.watch(
      copyActionsStateProvider.select((state) {
        final status = state.copies[copy.id]?.preview.status;
        return status != null && previewIsActive(status);
      }),
    );
    return Box(
      filled: true,
      marks: isPreviewed ? .closed : .brokenLightly,
      color: isPreviewed ? .firstInk : .borderStrong,
      seed: letter.index + 40,
      child: Column(
        crossAxisAlignment: .stretch,
        children: [
          measures == .wide ? _wideName(context) : _compactName(context),
          SizedBox(height: measures.playerTop),
          Padding(
            padding: EdgeInsets.only(
              left: measures.playerLeft,
              right: measures.playerRight,
            ),
            child: _CopyPreview(copy, letter: letter, track: track),
          ),
          SizedBox(height: measures.aboveFacts),
          _facts(),
          if (copy.fileProblem case final problem?) _problem(context, problem),
          SizedBox(height: measures.aboveButtons),
          _foot(context, ref),
          SizedBox(height: measures.belowButtons),
        ],
      ),
    );
  }

  /// The letter, and the bitrate where the format line gives the bit depth in
  /// its place.
  Widget _caption() => SpacedCapitals(
    joinKnownFacts([
      'Copy ${letter.letter}',
      if (copy.bitrateKbps case final kbps? when track?.bitDepth != null)
        formatBitrate(kbps),
    ])!,
    ink: letter.ink,
  );

  /// The caption, and the track where the two copies differ in name.
  Widget _compactName(BuildContext context) {
    final osml = context.osml;
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        _captionSide,
        _captionTop,
        _captionSide,
        0,
      ),
      child: Column(
        crossAxisAlignment: .start,
        children: [
          _caption(),
          if (showsName)
            Text(
              [copy.title, copy.artist].join(RowWords.betweenFacts),
              style: osml.type(.detail).copyWith(color: osml.color(.textMuted)),
            ),
        ],
      ),
    );
  }

  Widget _wideName(BuildContext context) {
    final osml = context.osml;
    final album = [
      copy.artist,
      ?track?.album,
      ?track?.year?.toString(),
    ].join(RowWords.betweenFacts);
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        _wideHeadInset,
        _wideHeadInset,
        _wideHeadInset,
        0,
      ),
      child: Row(
        crossAxisAlignment: .start,
        spacing: osml.space(.lg),
        children: [
          SizedBox.square(
            dimension: DuplicatesMeasures.panelCover,
            child: ItemCover(child: Cover(track?.coverArtId)),
          ),
          Expanded(
            child: Padding(
              padding: EdgeInsets.only(top: osml.space(.xxs)),
              child: Column(
                crossAxisAlignment: .start,
                spacing: osml.space(.xs),
                children: [
                  Text(
                    copy.title,
                    style: osml
                        .type(.title)
                        .copyWith(
                          fontSize: osml.typeSize(.copyTitle),
                          fontWeight: OsmlWeight.strong,
                        ),
                  ),
                  Text(
                    album,
                    style: osml
                        .type(.detail)
                        .copyWith(color: osml.color(.textMuted)),
                  ),
                  Padding(
                    padding: EdgeInsets.only(top: osml.space(.xs)),
                    child: _caption(),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _facts() {
    final format = audioFormatText(
      copy.format,
      bitDepth: track?.bitDepth,
      bitrateKbps: copy.bitrateKbps,
      sampleRateHz: copy.sampleRateHz,
    )!;
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: measures.factsSide),
      child: Column(
        crossAxisAlignment: .stretch,
        spacing: measures.betweenFacts,
        children: [
          ValueLine(label: 'Format', value: format),
          if (track?.masterSizeBytes case final bytes?)
            ValueLine(label: 'Size', value: formatBytesBriefly(bytes)),
          for (final fact in copy.differences)
            ValueLine(label: fact.label, value: fact.value),
          if (measures == .wide) ValueLine(label: 'Added', value: copy.added),
        ],
      ),
    );
  }

  Widget _problem(BuildContext context, String problem) {
    final osml = context.osml;
    return Padding(
      padding: EdgeInsets.fromLTRB(
        measures.factsSide,
        osml.space(.sm),
        measures.factsSide,
        osml.space(.xs),
      ),
      child: Text(
        problem,
        style: osml.type(.detail).copyWith(color: osml.color(.warning)),
      ),
    );
  }

  /// Edit tags, on compact with the day the copy was added before it.
  Widget _foot(BuildContext context, WidgetRef ref) {
    final osml = context.osml;
    final edit = track == null
        ? null
        : ConstrainedBox(
            constraints: BoxConstraints(minWidth: measures.editWidth),
            child: Button(
              label: 'Edit tags',
              spokenLabel: 'Edit tags, ${letter.spoken(copy)}',
              onTap: () =>
                  ref.read(copyActionsCommandsProvider).pressEditTags(copy.id),
            ),
          );
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: measures.buttonsSide),
      child: measures == .wide
          ? Align(alignment: .centerRight, child: edit)
          // They go on in a second line where one has no room for both.
          : SizedBox(
              width: double.infinity,
              child: Wrap(
                alignment: .spaceBetween,
                crossAxisAlignment: .center,
                children: [
                  Padding(
                    padding: EdgeInsets.symmetric(
                      horizontal: measures.factsSide - measures.buttonsSide,
                    ),
                    child: Text(
                      'Added ${copy.added}',
                      style: osml
                          .type(.detail)
                          .copyWith(color: osml.color(.textMuted)),
                    ),
                  ),
                  ?edit,
                ],
              ),
            ),
    );
  }
}

/// The player line of one copy. It alone changes while its preview goes on.
class _CopyPreview extends ConsumerWidget {
  const _CopyPreview(this.copy, {required this.letter, required this.track});

  final DuplicateCopy copy;
  final CopyLetter letter;
  final TrackUI? track;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final (preview, canPreview) = ref.watch(
      copyActionsStateProvider.select((state) {
        final actions = state.copies[copy.id];
        return (
          actions?.preview ?? const PreviewState(),
          actions?.canPreview ?? false,
        );
      }),
    );
    final commands = ref.read(copyActionsCommandsProvider);
    return PreviewLine(
      name: letter.spoken(copy),
      preview: preview,
      length: durationOfSeconds(track?.duration),
      canPlay: canPreview,
      onPress: () => commands.pressPreview(copy.id),
      onSeek: (position) => commands.seekPreview(copy.id, position),
    );
  }
}
