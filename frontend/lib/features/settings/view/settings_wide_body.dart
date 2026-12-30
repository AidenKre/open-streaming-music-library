import 'package:flutter/widgets.dart';
import 'package:frontend/features/settings/view/followed_sections.dart';
import 'package:frontend/ui/design/beside_staying_column.dart';
import 'package:frontend/ui/design/display.dart';
import 'package:frontend/ui/design/ink_marks.dart';
import 'package:frontend/ui/design/name_link.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/rule.dart';
import 'package:frontend/ui/design/toner_patch.dart';

const _left = 40.0;
const _columnWidth = 304.0;

/// The least width of a page with two columns of rows.
const _leastForTwoColumns = 1180.0;

/// The margin at the right end of a page with two columns, and with one, which
/// the docked queue may stand beside.
const _roomyRight = 40.0;
const _narrowRight = 50.0;

const _aboveRows = 6.0;

/// The Settings page on a wide layout, as one sliver: at the left a column that
/// stays, with the [search] field, the names of the sections and the rows of
/// Server & account, and beside it the rows.
class SettingsWideBody extends StatelessWidget {
  const SettingsWideBody({
    super.key,
    required this.pageWidth,
    required this.search,
    required this.places,
    required this.serverRows,
    required this.rows,
  });

  final double pageWidth;
  final Widget search;
  final SectionPlaces places;
  final Widget? serverRows;
  final Widget Function({required bool isInTwoColumns}) rows;

  @override
  Widget build(BuildContext context) {
    final isRoomy = pageWidth >= _leastForTwoColumns;
    return BesideStayingColumn(
      columnWidth: _columnWidth,
      column: _NamesColumn(
        search: search,
        places: places,
        serverRows: serverRows,
      ),
      sliver: SliverPadding(
        padding: EdgeInsets.only(
          top: _aboveRows,
          right: isRoomy ? _roomyRight : _narrowRight,
        ),
        sliver: SliverToBoxAdapter(child: rows(isInTwoColumns: isRoomy)),
      ),
    );
  }
}

class _NamesColumn extends StatelessWidget {
  const _NamesColumn({
    required this.search,
    required this.places,
    required this.serverRows,
  });

  final Widget search;
  final SectionPlaces places;
  final Widget? serverRows;

  static const _above = 10.0;

  @override
  Widget build(BuildContext context) => ConstrainedBox(
    constraints: const BoxConstraints(minHeight: 650),
    child: Stack(
      children: [
        const Positioned(
          left: 192,
          bottom: 0,
          width: 76,
          height: 84,
          child: TonerPatch(slide: Size(4, 4)),
        ),
        const Positioned(
          left: 274,
          top: 18,
          bottom: 8,
          width: 0,
          child: _SideLine(),
        ),
        Padding(
          padding: const EdgeInsets.only(left: _left, top: _above),
          child: SizedBox(width: 208, child: _content()),
        ),
      ],
    ),
  );

  Widget _content() => Column(
    crossAxisAlignment: .stretch,
    children: [
      const Display('Settings', step: .display),
      const SizedBox(height: 12.6),
      search,
      const SizedBox(height: 20),
      for (final section in places.names)
        NameLink(
          name: section.title,
          isMarked: section == places.marked,
          isQuiet: places.marked == null,
          onPress: () => places.goTo(section),
        ),
      if (serverRows case final serverRows?) ...[
        const SizedBox(height: 2),
        const Rule(seed: 6),
        const SizedBox(height: 6),
        Builder(
          builder: (context) => Padding(
            padding: EdgeInsets.only(left: context.osml.space(.sm)),
            child: serverRows,
          ),
        ),
        const SizedBox(height: 40),
      ],
    ],
  );
}

/// A faint typed line from the top to the bottom of the room it is given.
class _SideLine extends StatelessWidget {
  const _SideLine();

  @override
  Widget build(BuildContext context) =>
      CustomPaint(painter: _SideLinePainter(context.osml.color(.border)));
}

class _SideLinePainter extends CustomPainter {
  const _SideLinePainter(this.ink);

  final Color ink;

  @override
  void paint(Canvas canvas, Size size) =>
      InkMarks(canvas, weight: FontWeight.w400)
        ..strikeLine(
          const MarkLine(":.:'|:", gap: 9, size: 9.5, missing: 0.2),
          Offset.zero,
          Offset(0, size.height),
          ink: ink,
          seed: 52,
        )
        ..dispose();

  @override
  bool? hitTest(Offset position) => false;

  @override
  bool shouldRepaint(_SideLinePainter old) => ink != old.ink;
}
