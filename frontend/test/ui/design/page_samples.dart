import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:frontend/ui/design/app_mark.dart';
import 'package:frontend/ui/design/box.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/chip.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/page_frame_scope.dart';
import 'package:frontend/ui/design/page_spec.dart';
import 'package:frontend/ui/design/page_template.dart';
import 'package:frontend/ui/design/pressable.dart';
import 'package:frontend/ui/design/refresh_button.dart';
import 'package:frontend/ui/design/select_button.dart';
import 'package:frontend/ui/design/sign.dart';
import 'package:frontend/ui/design/slab.dart';
import 'package:frontend/ui/design/text_field.dart';
import 'package:frontend/ui/design/tokens.dart';
import 'package:frontend/ui/design/toner_patch.dart';

import 'covered_page_sample.dart';

const _tracks = [
  ('Salt Line', '3:21'),
  ('Night Drive', '4:12  ·  Playing'),
  ('Velvet Notes', '2:43'),
  ('Soft Moon', '3:36 · Saved'),
  ('Hollow Road', '4:29'),
  ('Second Sky', '4:51 · Saved'),
  ('Amber Garden', '3:25 · Saved'),
  ('Distant Tide', '4:18'),
  ('Iron Radio', '2:21'),
  ('Dust Static', '3:14 · Saved'),
  ('Blue Engine', '4:07'),
];
const _albums = [
  ('White Room', 'Mira Velde'),
  ('Signal Fires', 'Halcyon Pier'),
  ('Long Division', 'The Quiet Engines'),
  ('Two Lamps', 'Lantern Coast'),
  ('Weather Report', 'Tessel Grey'),
  ('Ferry Songs', 'Oda Brink'),
  ('Grey Weather', 'Tessel Grey'),
  ('Lamp Row', 'Halcyon Pier'),
];

void _ignore() {}

/// The pages of the renders, with the words of the approved ones.
class SamplePages {
  const SamplePages(this.cover, {required this.isWide});

  final ui.Image cover;

  /// Whether the frame has a bar at its top, with what a compact page has on
  /// its first line.
  final bool isWide;

  /// The Albums tab of the library. [isSelecting] is its select mode, with a
  /// bar.
  PageSpec library({bool isSelecting = false}) => PageSpec(
    title: const PageTitle('Library', lineBelow: '23 albums'),
    headerButtons: isWide ? const [] : const [_Shuffle(), _SettingsSign()],
    tools: _libraryTools,
    select: SelectButton(isSelecting: isSelecting, onTap: _ignore),
    bottomSlot: isSelecting ? const _SelectBar() : null,
    body: _albumTiles,
  );

  PageTools get _libraryTools => const PageTools(
    tabs: _Tabs(),
    search: _Search(),
    sort: Wrap(
      spacing: 12,
      children: [
        Button(label: 'Recently added', opensMenu: true, onTap: _ignore),
        Chip(label: 'Downloaded', isChosen: false, onTap: _ignore),
      ],
    ),
  );

  /// The compact album at its top, whose title is in its body.
  PageSpec get album => PageSpec(
    exit: .back,
    tonerPatch: const TonerPatch(),
    body: [_largeCover, ..._albumTracks],
  );

  /// The album at its first track.
  PageSpec get albumAtTracks => PageSpec(
    exit: .back,
    tonerPatch: const TonerPatch(),
    select: const SelectButton(isSelecting: false, onTap: _ignore),
    slimHead: _slimHead,
    start: const StartAtRow(0, rowHeight: 48, before: 390),
    body: [_largeCover, ..._albumTracks],
  );

  PageSlimHead get _slimHead => PageSlimHead(
    title: 'Salt and Signal',
    secondLine: 'Mira Velde',
    cover: RawImage(image: cover, fit: BoxFit.fill),
    listLine: 'Tracks · 11',
  );

  PageSpec get home => PageSpec(
    leading: const AppMark(lettering: 'OSML', label: 'OSML'),
    headerButtons: const [
      Button(label: 'Settings', kind: .quiet, sign: .settings, onTap: _ignore),
    ],
    body: _albumTiles,
  );

  PageSpec get settings => PageSpec(
    title: const PageTitle('Settings', isBesideExit: true),
    exit: .back,
    tonerPatch: const TonerPatch.corner(Alignment.topRight),
    body: _albumTracks,
  );

  PageSpec get titleOnly =>
      PageSpec(title: const PageTitle('Statistics'), body: _albumTracks);

  /// An album with its name in the header, before the toner patch.
  PageSpec largeTitle({Future<void> Function()? onRefresh}) => PageSpec(
    title: const PageTitle(
      'Salt and Signal',
      kind: .item,
      lineAbove: 'Library · Album',
      lineBelow: 'Mira Velde',
    ),
    tonerPatch: const TonerPatch(),
    exit: .back,
    refresh: onRefresh == null ? null : RefreshButton(onRefresh: onRefresh),
    body: _albumTracks,
  );

  /// Every part a page can have.
  PageSpec get everyPart => PageSpec(
    title: const PageTitle(
      'Salt and Signal',
      kind: .item,
      lineAbove: 'Library · Album',
      lineBelow: 'Mira Velde',
    ),
    tonerPatch: const TonerPatch(),
    exit: .back,
    headerButtons: const [_SettingsSign()],
    refresh: RefreshButton(onRefresh: () async {}),
    actions: const [
      Button(label: 'Play', kind: .primary, sign: .play, onTap: _ignore),
      Button(label: 'Shuffle', sign: .shuffle, onTap: _ignore),
      Button(label: 'Play next', onTap: _ignore),
    ],
    tools: PageTools(
      tabs: _libraryTools.tabs,
      search: _libraryTools.search,
      sort: _libraryTools.sort,
      stays: true,
    ),
    select: const SelectButton(isSelecting: true, onTap: _ignore),
    bottomSlot: const _SelectBar(),
    slimHead: _slimHead,
    body: _albumTracks,
  );

  Widget get _largeCover => SliverToBoxAdapter(
    child: SizedBox(
      height: 390,
      child: Center(
        child: SizedBox.square(
          dimension: 354,
          child: RawImage(image: cover, fit: BoxFit.fill),
        ),
      ),
    ),
  );

  List<Widget> get _albumTracks => [
    SliverPadding(
      padding: const EdgeInsets.symmetric(horizontal: 18),
      sliver: SliverFixedExtentList.builder(
        itemCount: 44,
        itemExtent: 48,
        itemBuilder: (_, index) => _TrackRow(index % _tracks.length),
      ),
    ),
  ];

  List<Widget> get _albumTiles => [
    SliverPadding(
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 8),
      sliver: SliverGrid.builder(
        itemCount: 40,
        gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
          maxCrossAxisExtent: 200,
          mainAxisExtent: 216,
          crossAxisSpacing: 10,
        ),
        itemBuilder: (_, index) => _AlbumTile(cover, index % _albums.length),
      ),
    ),
  ];
}

/// A line of text on one of the sample pages.
class _Words extends StatelessWidget {
  const _Words(this.words, {this.step = .body, this.color = .text});

  final String words;
  final OsmlType step;
  final OsmlColor color;

  @override
  Widget build(BuildContext context) => Text(
    words,
    maxLines: 1,
    overflow: TextOverflow.ellipsis,
    style: context.osml.type(step).copyWith(color: context.osml.color(color)),
  );
}

class _TrackRow extends StatelessWidget {
  const _TrackRow(this.index);

  final int index;

  @override
  Widget build(BuildContext context) {
    final (title, line) = _tracks[index];
    return Row(
      spacing: 14,
      children: [
        _Words('${index + 1}'.padLeft(2, '0'), color: .textMuted),
        Expanded(
          child: Column(
            crossAxisAlignment: .start,
            mainAxisAlignment: .center,
            children: [
              _Words(title),
              _Words(line, step: .detail, color: .textMuted),
            ],
          ),
        ),
      ],
    );
  }
}

class _AlbumTile extends StatelessWidget {
  const _AlbumTile(this.cover, this.index);

  final ui.Image cover;
  final int index;

  @override
  Widget build(BuildContext context) {
    final (title, artist) = _albums[index];
    return Column(
      crossAxisAlignment: .start,
      children: [
        Expanded(
          child: RawImage(
            image: cover,
            width: double.infinity,
            fit: BoxFit.fill,
          ),
        ),
        _Words(title),
        _Words(artist, step: .detail, color: .textMuted),
      ],
    );
  }
}

class _Shuffle extends StatelessWidget {
  const _Shuffle();

  @override
  Widget build(BuildContext context) => ConstrainedBox(
    constraints: const BoxConstraints(maxWidth: 142),
    child: const Button(label: 'Shuffle', sign: .shuffle, onTap: _ignore),
  );
}

/// The way to the settings, known by its sign. It is a little narrower where
/// the text is large.
class _SettingsSign extends StatelessWidget {
  const _SettingsSign();

  @override
  Widget build(BuildContext context) => SizedBox(
    width: MediaQuery.textScalerOf(context).scale(1) > 1 ? 44 : 52,
    height: 44,
    child: const Box(
      color: OsmlColor.border,
      child: Center(
        child: Sign(.settings, label: 'Settings', ink: OsmlColor.textMuted),
      ),
    ),
  );
}

class _Search extends StatelessWidget {
  const _Search();

  @override
  Widget build(BuildContext context) => OsmlLayoutBuilder(
    builder: (_, layout) => SizedBox(
      width: layout.atLeast(.wide) ? 228 : double.infinity,
      child: TextField(
        hint: 'Search albums',
        text: '',
        sign: .search,
        onChanged: (_) {},
      ),
    ),
  );
}

/// The tabs of the library, with Albums chosen.
class _Tabs extends StatelessWidget {
  const _Tabs();

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: .min,
    children: [
      for (final name in const ['Artists', 'Albums', 'Singles', 'Tracks'])
        Pressable(
          onTap: _ignore,
          builder: (context, _) => SizedBox(
            height: 44,
            child: Padding(
              padding: EdgeInsets.symmetric(
                // All four have to fit a compact page where the text is large.
                horizontal: MediaQuery.textScalerOf(context).scale(1) > 1
                    ? 2
                    : 8,
              ),
              child: Center(
                child: name == 'Albums'
                    ? Slab(
                        nearSecondPrint: true,
                        child: Padding(
                          padding: const EdgeInsets.all(4),
                          child: Text(name, style: context.osml.type(.body)),
                        ),
                      )
                    : Padding(
                        padding: const EdgeInsets.all(4),
                        child: _Words(name, color: .textMuted),
                      ),
              ),
            ),
          ),
        ),
    ],
  );
}

/// A bar of the select mode, for the place of the mini player.
class _SelectBar extends StatelessWidget {
  const _SelectBar();

  @override
  Widget build(BuildContext context) => ColoredBox(
    color: context.osml.color(.panel),
    child: const Padding(
      padding: EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      child: Row(
        spacing: 10,
        children: [
          Expanded(child: _Words('3 selected', step: .title)),
          Button(label: 'Play', kind: .primary, sign: .play, onTap: _ignore),
          Button(label: 'Cancel', kind: .quiet, sign: .close, onTap: _ignore),
        ],
      ),
    ),
  );
}

/// The bell of the frame, with the [count] of what is new when there is any.
class SampleBell extends StatelessWidget {
  const SampleBell({super.key, this.count});

  final int? count;

  @override
  Widget build(BuildContext context) => switch (count) {
    final count? => Button(
      label: '$count',
      kind: .primary,
      sign: .notifications,
      onTap: _ignore,
    ),
    null => const SizedBox(
      width: 44,
      height: 44,
      child: Center(child: Sign(.notifications, label: 'Notifications')),
    ),
  };
}

/// The app round a page: the tabs and the player, and on a wide window the bar
/// at the top. The bottom slot of the page takes the place of the player.
class SampleFrame extends StatefulWidget {
  const SampleFrame({
    super.key,
    required this.spec,
    required this.cover,
    this.bell,
  });

  final PageSpec spec;
  final ui.Image cover;

  /// Shown on compact; a wide window has it in its top bar.
  final Widget? bell;

  @override
  State<SampleFrame> createState() => _SampleFrameState();
}

class _SampleFrameState extends State<SampleFrame> {
  final _place = BottomSlotPlace();

  @override
  Widget build(BuildContext context) => OsmlLayoutBuilder(
    builder: (context, layout) {
      final isWide = layout.atLeast(.wide);
      Widget strip(SamplePage page, {required double top, double? height}) =>
          SizedBox(
            height: height,
            child: page.build(context.osml, widget.cover, top: top),
          );
      return Column(
        crossAxisAlignment: .stretch,
        children: [
          if (isWide) strip(albumOnWide, top: 0, height: 60),
          Expanded(
            child: PageFrameScope(
              place: _place,
              bell: isWide ? null : widget.bell,
              child: PageTemplate(widget.spec),
            ),
          ),
          BottomSlotView(
            place: _place,
            empty: isWide
                ? strip(barOnWide, top: 738, height: 62)
                : strip(barOnCompact, top: 736, height: 52),
          ),
          if (!isWide) strip(barOnCompact, top: 788, height: 56),
        ],
      );
    },
  );
}
