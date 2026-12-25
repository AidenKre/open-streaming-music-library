import 'package:flutter/widgets.dart';
import 'package:frontend/features/album/album_viewmodel.dart';
import 'package:frontend/features/album/view/album_facts.dart';
import 'package:frontend/features/album/view/pulled_up.dart';
import 'package:frontend/ui/common/cover.dart';
import 'package:frontend/ui/common/item_cover.dart';
import 'package:frontend/ui/common/play_shuffle_row.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/button_lines.dart';
import 'package:frontend/ui/design/display.dart';
import 'package:frontend/ui/design/dotted_line.dart';
import 'package:frontend/ui/design/menu.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/refresh_button.dart';
import 'package:frontend/ui/design/rule.dart';
import 'package:frontend/ui/design/select_button.dart';
import 'package:frontend/ui/design/text_scale_cap.dart';
import 'package:frontend/ui/design/tokens.dart';

/// The height of a button in the header, whose touch target would be higher and
/// move what stands below.
const albumButtonHeight = 44.0;

/// The large cover, as wide as its room.
class AlbumCover extends StatelessWidget {
  const AlbumCover(this.coverArtId, {super.key});

  final int? coverArtId;

  /// Turns the cover and its tape as on the approved pages.
  static const _seed = 11;

  @override
  Widget build(BuildContext context) => AspectRatio(
    aspectRatio: 1,
    child: ItemCover(
      tapeInk: .secondInk,
      seed: _seed,
      child: Cover(coverArtId),
    ),
  );
}

/// The dots below the facts of an album. They take [height] of room.
class AlbumFactsEnd extends StatelessWidget {
  const AlbumFactsEnd({super.key, required this.height});

  final double height;

  @override
  Widget build(BuildContext context) => SizedBox(
    height: height,
    child: DottedLine(ink: context.osml.color(.border)),
  );
}

/// The title of an album in the letters of [step], and close below it the
/// artist where it is known.
class AlbumNames extends StatelessWidget {
  const AlbumNames(
    this.header, {
    super.key,
    required this.step,
    required this.artistStep,
    required this.overlap,
  });

  final AlbumHeader header;
  final OsmlType step;
  final OsmlType artistStep;

  /// How far the line of the artist reaches into the room that the letters of
  /// the title leave below them, at the plain text size.
  final double overlap;

  @override
  Widget build(BuildContext context) {
    final osml = context.osml;
    return Column(
      crossAxisAlignment: .start,
      children: [
        Display(header.title, step: step),
        if (header.artist case final artist?)
          PulledUp(
            by: overlap * textScaleOf(context),
            child: Padding(
              padding: EdgeInsets.only(left: osml.space(.xxs)),
              child: Text(
                artist,
                style: osml
                    .type(artistStep)
                    .copyWith(
                      color: osml.color(.text),
                      fontWeight: const FontWeight(520),
                    ),
              ),
            ),
          ),
      ],
    );
  }
}

/// Play and Shuffle for the whole album, [beforeMore], and '...' at the end.
class AlbumPlayRow extends StatelessWidget {
  const AlbumPlayRow(
    this.state,
    this.commands, {
    super.key,
    this.beforeMore = const [],
  });

  final AlbumState state;
  final AlbumCommands commands;
  final List<FurtherButton> beforeMore;

  @override
  Widget build(BuildContext context) => PlayShuffleRow(
    playLabel: 'Play album',
    shuffleLabel: 'Shuffle album',
    enabled: state.canPlay,
    disabledBecause: state.playOffReason,
    isBusy: state.isBusy,
    onPlay: commands.pressPlay,
    onShuffle: commands.pressShuffle,
    further: [
      ...beforeMore,
      (
        width: _MoreButton.width,
        button: _MoreButton(onTap: commands.pressMore),
      ),
    ],
  );
}

/// '...', which opens the menu of the album.
class _MoreButton extends StatelessWidget {
  const _MoreButton({required this.onTap});

  static const width = 50.0;

  /// Is given where the button stands on the screen.
  final ValueChanged<Rect> onTap;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: width,
    child: Builder(
      builder: (context) => Button.signOnly(
        sign: .more,
        label: 'More actions',
        onTap: () => onTap(menuAnchorOf(context)),
      ),
    ),
  );
}

/// The buttons for the downloads of the album that [state] offers, and after
/// them how much of it is on this device. Below both buttons that has a line of
/// its own where the page is not [isWide].
class AlbumDownloadLine extends StatelessWidget {
  const AlbumDownloadLine(
    this.state,
    this.header,
    this.commands, {
    super.key,
    required this.isWide,
  });

  final AlbumState state;
  final AlbumHeader header;
  final AlbumCommands commands;
  final bool isWide;

  static const _besideText = 14.0;

  @override
  Widget build(BuildContext context) {
    final osml = context.osml;
    final onDevice = Text(
      header.onDeviceText,
      style: osml.type(.detail).copyWith(color: osml.color(.textMuted)),
    );
    return Container(
      constraints: const BoxConstraints(minHeight: albumButtonHeight),
      alignment: .centerLeft,
      child: state.offersDeleteDownloads
          ? _withDelete(onDevice)
          : Row(
              spacing: _besideText,
              children: [
                if (state.offersDownload) _download,
                Expanded(child: onDevice),
              ],
            ),
    );
  }

  /// [onDevice] goes on below the buttons where it has no room beside them.
  Widget _withDelete(Widget onDevice) => Wrap(
    spacing: _besideText,
    runSpacing: 8,
    crossAxisAlignment: .center,
    children: [
      if (state.offersDownload)
        ButtonLines.fromLeft(
          widths: isWide ? const [210, 163.4] : const [188, 156],
          spacing: 12,
          children: [_deleteDownloads, _download],
        )
      else
        _deleteDownloads,
      if (state.offersDownload && !isWide)
        SizedBox(width: double.infinity, child: onDevice)
      else
        onDevice,
    ],
  );

  Widget get _deleteDownloads => SizedBox(
    height: albumButtonHeight,
    child: Button(
      label: 'Delete downloads',
      kind: .destructive,
      sign: .close,
      isBusy: state.isBusy,
      onTap: commands.pressDeleteDownloads,
    ),
  );

  Widget get _download => SizedBox(
    height: albumButtonHeight,
    child: Button(
      label: 'Download album',
      size: .small,
      sign: .download,
      isBusy: state.isBusy,
      onTap: commands.pressDownload,
    ),
  );
}

/// The buttons for the list of an album. The header and the slim head have the
/// same ones.
extension AlbumListButtons on AlbumState {
  RefreshButton refreshButton(AlbumCommands commands) => RefreshButton(
    enabled: canRefresh,
    onRefresh: () async => commands.pressRefresh(),
  );

  SelectButton selectButton(AlbumCommands commands) =>
      SelectButton(isSelecting: isSelecting, onTap: commands.pressSelect);
}

/// [child], the end of a header, with the rule above the tracks on its lower
/// edge, [room] pixels below.
class AboveAlbumRule extends StatelessWidget {
  const AboveAlbumRule({super.key, required this.room, required this.child});

  final double room;
  final Widget child;

  @override
  Widget build(BuildContext context) => Stack(
    clipBehavior: Clip.none,
    children: [
      Padding(
        padding: EdgeInsets.only(bottom: room),
        child: child,
      ),
      const Positioned(
        left: 0,
        right: 0,
        bottom: -3,
        child: Rule(color: .borderStrong, seed: 10),
      ),
    ],
  );
}
