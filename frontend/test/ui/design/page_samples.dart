import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:frontend/ui/design/app_mark.dart';
import 'package:frontend/ui/design/box.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/chip.dart';
import 'package:frontend/ui/design/display.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/page_frame_scope.dart';
import 'package:frontend/ui/design/page_spec.dart';
import 'package:frontend/ui/design/page_template.dart';
import 'package:frontend/ui/design/pressable.dart';
import 'package:frontend/ui/design/refresh_button.dart';
import 'package:frontend/ui/design/rule.dart';
import 'package:frontend/ui/design/select_button.dart';
import 'package:frontend/ui/design/sign.dart';
import 'package:frontend/ui/design/slab.dart';
import 'package:frontend/ui/design/spaced_capitals.dart';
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

const _albumTitle = 'Salt and Signal';
const _albumArtist = 'Mira Velde';
const _trackCount = 'Tracks · 11';

void _ignore() {}

const _select = SelectButton(isSelecting: false, onTap: _ignore);
final _refresh = RefreshButton(onRefresh: () async {});

/// The pages of the renders, with the words of the approved ones.
class SamplePages {
  const SamplePages(this.cover, {required this.isWide});

  final ui.Image cover;

  /// Whether the frame has a bar at its top, with what a compact page has on
  /// its first line.
  final bool isWide;

  /// The Albums tab of the library, with [listHead] above its albums where that
  /// is given. [isSelecting] is its select mode, with a bar. No music matches
  /// [searchWithoutMatch], which stands in its search field, and the counts are
  /// those of the matches.
  PageSpec library({
    bool isSelecting = false,
    String? searchWithoutMatch,
    Widget? listHead,
  }) => PageSpec(
    title: PageTitle(
      'Library',
      lineBelow: _libraryCounts(hasMatch: searchWithoutMatch == null),
    ),
    headerButtons: isWide ? const [] : const [_Shuffle(), _SettingsSign()],
    tools: _libraryTools(searchText: searchWithoutMatch ?? ''),
    select: SelectButton(isSelecting: isSelecting, onTap: _ignore),
    bottomSlot: isSelecting ? const _SelectBar() : null,
    body: [
      if (listHead != null)
        SliverPadding(
          padding: EdgeInsets.fromLTRB(
            isWide ? 40 : 18,
            8,
            isWide ? 40 : 16,
            8,
          ),
          sliver: SliverToBoxAdapter(child: listHead),
        ),
      if (searchWithoutMatch case final text?)
        _noResultsFor(text)
      else
        ..._albumTiles,
    ],
  );

  String _libraryCounts({required bool hasMatch}) =>
      switch ((isWide, hasMatch)) {
        (true, true) => '6 artists  ·  23 albums  ·  7 singles  ·  219 tracks',
        (true, false) => '0 artists  ·  0 albums  ·  0 singles  ·  0 tracks',
        (false, true) => '23 albums',
        (false, false) => '0 albums',
      };

  Widget _noResultsFor(String text) => SliverPadding(
    padding: EdgeInsets.symmetric(horizontal: isWide ? 40 : 18, vertical: 8),
    sliver: SliverToBoxAdapter(child: _Words('No results for “$text”.')),
  );

  PageTools _libraryTools({String searchText = '', bool stays = false}) =>
      PageTools(
        tabs: const _Tabs(),
        search: _Search(searchText),
        sort: const _SortAndFilter(),
        stays: stays,
      );

  /// The compact album, which draws its cover, its title and the line of its
  /// tracks itself.
  PageSpec album({PageStart? start}) => PageSpec(
    exit: .back,
    tonerPatch: const TonerPatch(),
    refresh: _refresh,
    refreshPlace: .besideSelect,
    headerEnd: _AlbumHead(cover),
    slimHead: _slimHeadWith(select: _select),
    start: start,
    body: _albumTracks,
  );

  PageSlimHead _slimHeadWith({SelectButton? select}) => PageSlimHead(
    title: _albumTitle,
    secondLine: _albumArtist,
    cover: RawImage(image: cover, fit: BoxFit.fill),
    listLine: _trackCount,
    select: select,
  );

  PageSpec get home => PageSpec(
    leading: const AppMark(lettering: 'aiden music', label: 'Aiden Music'),
    headerButtons: const [_SettingsSign()],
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
      _albumTitle,
      kind: .item,
      lineAbove: 'Library · Album',
      lineBelow: _albumArtist,
    ),
    tonerPatch: const TonerPatch(),
    exit: .back,
    refresh: onRefresh == null ? null : RefreshButton(onRefresh: onRefresh),
    body: _albumTracks,
  );

  /// Every part a page can have.
  PageSpec get everyPart => PageSpec(
    title: const PageTitle(
      _albumTitle,
      kind: .item,
      lineAbove: 'Library · Album',
      lineBelow: _albumArtist,
    ),
    tonerPatch: const TonerPatch(),
    exit: .back,
    headerButtons: const [_SettingsSign()],
    refresh: _refresh,
    actions: const [
      Button(label: 'Play', kind: .primary, sign: .play, onTap: _ignore),
      Button(label: 'Shuffle', sign: .shuffle, onTap: _ignore),
      Button(label: 'Play next', onTap: _ignore),
    ],
    tools: _libraryTools(stays: true),
    select: const SelectButton(isSelecting: true, onTap: _ignore),
    bottomSlot: const _SelectBar(),
    slimHead: _slimHeadWith(),
    body: _albumTracks,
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
      padding: EdgeInsets.symmetric(horizontal: isWide ? 40 : 18, vertical: 8),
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

/// What a compact album draws of its header: the cover, its title, its buttons
/// and the line of its tracks, which is that of its slim head.
class _AlbumHead extends StatelessWidget {
  const _AlbumHead(this.cover);

  final ui.Image cover;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(18, 4, 16, 0),
    child: Column(
      crossAxisAlignment: .start,
      children: [
        SizedBox.square(
          dimension: 354,
          child: RawImage(image: cover, fit: BoxFit.fill),
        ),
        const SizedBox(height: 26),
        const Display(_albumTitle, step: .displaySmall),
        const _Words(_albumArtist),
        const SizedBox(height: 6),
        const Row(
          spacing: 12,
          children: [
            Button(label: 'Play', kind: .primary, sign: .play, onTap: _ignore),
            Button(label: 'Shuffle', sign: .shuffle, onTap: _ignore),
          ],
        ),
        const SizedBox(height: 54),
        Row(
          spacing: 8,
          children: [
            const Expanded(child: SpacedCapitals(_trackCount, ink: .firstInk)),
            _refresh,
            _select,
          ],
        ),
        const SizedBox(height: 4),
        const Padding(
          padding: EdgeInsets.only(right: 2),
          child: Rule(color: .borderStrong, seed: 10),
        ),
      ],
    ),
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

/// A button that is narrower than it would be by itself: [width] pixels, and
/// more where the text is large.
class _AtMost extends StatelessWidget {
  const _AtMost(this.width, {required this.child});

  final double width;
  final Widget child;

  @override
  Widget build(BuildContext context) => ConstrainedBox(
    constraints: BoxConstraints(
      maxWidth: MediaQuery.textScalerOf(context).scale(width),
    ),
    child: child,
  );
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
  Widget build(BuildContext context) => Pressable(
    onTap: _ignore,
    builder: (context, _) => Semantics(
      button: true,
      child: SizedBox(
        width: MediaQuery.textScalerOf(context).scale(1) > 1 ? 44 : 52,
        height: 44,
        child: const Box(
          color: OsmlColor.border,
          child: Center(
            child: Sign(.settings, label: 'Settings', ink: OsmlColor.textMuted),
          ),
        ),
      ),
    ),
  );
}

class _Search extends StatelessWidget {
  const _Search(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => OsmlLayoutBuilder(
    builder: (_, layout) => SizedBox(
      width: layout.atLeast(.wide) ? 228 : double.infinity,
      child: TextField(
        hint: 'Search albums',
        text: text,
        hasClearButton: true,
        size: layout.atLeast(.wide) ? .low : .regular,
        sign: .search,
        onChanged: (_) {},
      ),
    ),
  );
}

/// The order of the library and its filter. A wide page names both, and its
/// parts are wider.
class _SortAndFilter extends StatelessWidget {
  const _SortAndFilter();

  @override
  Widget build(BuildContext context) => OsmlLayoutBuilder(
    builder: (_, layout) {
      final isWide = layout.atLeast(.wide);
      final order = ConstrainedBox(
        constraints: BoxConstraints(minWidth: isWide ? 196 : 168),
        child: const Button(
          label: 'Recently added',
          opensMenu: true,
          onTap: _ignore,
        ),
      );
      final filter = ConstrainedBox(
        constraints: BoxConstraints(minWidth: isWide ? 160 : 178),
        child: const Chip(label: 'Downloaded', isChosen: false, onTap: _ignore),
      );
      if (!isWide) return Wrap(spacing: 12, children: [order, filter]);
      return Wrap(
        spacing: 28,
        children: [
          _named('Sort', order, gap: 12),
          _named('Filter', filter, gap: 5),
        ],
      );
    },
  );

  static Widget _named(String name, Widget part, {required double gap}) =>
      Padding(
        padding: const EdgeInsets.only(left: 2),
        child: Row(
          mainAxisSize: .min,
          spacing: gap,
          children: [
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: SpacedCapitals(name, ink: .textMuted),
            ),
            part,
          ],
        ),
      );
}

/// The tabs of the library, with Albums chosen.
class _Tabs extends StatelessWidget {
  const _Tabs();

  @override
  Widget build(BuildContext context) => OsmlLayoutBuilder(
    builder: (context, layout) {
      final isLarge = MediaQuery.textScalerOf(context).scale(1) > 1;
      final side = layout.atLeast(.wide)
          ? 13.0
          // All four have to fit a compact page where the text is large.
          : isLarge
          ? 5.0
          : 11.0;
      return Row(
        mainAxisSize: .min,
        children: [
          for (final name in const ['Artists', 'Albums', 'Singles', 'Tracks'])
            Pressable(
              onTap: _ignore,
              builder: (context, _) => SizedBox(
                height: 44,
                child: Padding(
                  padding: EdgeInsets.symmetric(horizontal: side),
                  child: Center(child: _TabName(name, side: side)),
                ),
              ),
            ),
        ],
      );
    },
  );
}

/// The name of a tab with [side] pixels beside it, which the slab of the chosen
/// one reaches into.
class _TabName extends StatelessWidget {
  const _TabName(this.name, {required this.side});

  final String name;
  final double side;

  @override
  Widget build(BuildContext context) {
    final style = context.osml.type(.body).copyWith(fontSize: 15.03);
    if (name != 'Albums') {
      return Text(
        name,
        style: style.copyWith(color: context.osml.color(.textMuted)),
      );
    }
    return Stack(
      clipBehavior: Clip.none,
      children: [
        Positioned.fill(
          left: -math.min(8.0, side),
          top: -3,
          right: -math.min(8.0, side),
          bottom: -3,
          child: const Slab(nearSecondPrint: true, seed: 13, child: SizedBox()),
        ),
        Text(
          name,
          style: style.copyWith(
            color: context.osml.color(.textInverse),
            fontWeight: FontWeight.w700,
          ),
        ),
      ],
    );
  }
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
    final count? => _AtMost(
      64,
      child: Button(
        label: '$count',
        kind: .primary,
        sign: .notifications,
        onTap: _ignore,
      ),
    ),
    null => const SizedBox(
      width: 44,
      height: 44,
      child: Center(child: Sign(.notifications, label: 'Notifications')),
    ),
  };
}

/// Takes the room of the queue beside a page.
class _DockedQueue extends StatelessWidget {
  const _DockedQueue({required this.width});

  final double width;

  @override
  Widget build(BuildContext context) => ColoredBox(
    color: context.osml.color(.panel),
    child: SizedBox(
      width: width,
      child: const Padding(
        padding: EdgeInsets.symmetric(horizontal: 34, vertical: 30),
        child: _Words('Queue', step: .title),
      ),
    ),
  );
}

/// The app round a page: the tabs and the player, and on a wide window the bar
/// at the top. The bottom slot of the page takes the place of the player.
class SampleApp extends StatefulWidget {
  const SampleApp({
    super.key,
    required this.spec,
    required this.cover,
    this.bell,
    this.queueWidth,
  });

  final PageSpec spec;
  final ui.Image cover;

  /// How wide the queue is that is docked at the right of the page, null
  /// without one.
  final double? queueWidth;

  /// Shown on compact; a wide window has it in its top bar.
  final Widget? bell;

  @override
  State<SampleApp> createState() => _SampleAppState();
}

class _SampleAppState extends State<SampleApp> {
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
            child: Row(
              crossAxisAlignment: .stretch,
              children: [
                Expanded(
                  child: PageFrameScope(
                    place: _place,
                    bell: isWide ? null : widget.bell,
                    child: PageTemplate(widget.spec),
                  ),
                ),
                if (widget.queueWidth case final width?)
                  _DockedQueue(width: width),
              ],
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
