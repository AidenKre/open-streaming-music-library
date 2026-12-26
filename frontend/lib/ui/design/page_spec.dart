import 'package:flutter/widgets.dart';

import 'refresh_button.dart';
import 'select_button.dart';
import 'sign.dart';
import 'tokens.dart';
import 'toner_patch.dart';

/// What a page gives its `PageTemplate` to draw. Everything but the [body] is
/// optional, and what is not given takes no room.
@immutable
class PageSpec {
  const PageSpec({
    this.title,
    this.leading,
    this.tonerPatch,
    this.exit,
    this.onBack,
    this.headerButtons = const [],
    this.showsBell = true,
    this.refresh,
    this.refreshPlace = RefreshPlace.afterTitle,
    this.actions = const [],
    this.tools,
    this.select,
    this.headerEnd,
    this.headerEndIsBesideExit = false,
    this.bottomSlot,
    this.slimHead,
    this.start,
    this.listValue,
    this.returnsToPlace = false,
    this.awaitsList = false,
    required this.body,
  }) : assert(
         leading == null || (title == null && exit == null),
         'What leads the first line stands where the title or Back would.',
       ),
       assert(
         refresh == null ||
             refreshPlace != RefreshPlace.afterTitle ||
             title != null,
         'Without a title the refresh button needs another place.',
       ),
       assert(
         refresh == null ||
             refreshPlace != RefreshPlace.besideSelect ||
             select != null ||
             slimHead != null,
         'There is no Select for the refresh button to stand beside.',
       );

  final PageTitle? title;

  /// Stands at the left of the first line on compact, such as the app's mark. A
  /// wide layout does not show it.
  final Widget? leading;

  /// Stands beside the title, or without one on the first line, in the room
  /// that is left before the next button. Where none is left it is not drawn.
  final TonerPatch? tonerPatch;

  /// The button that leaves the page, at the left of the first line.
  final PageExit? exit;

  /// The next step of the page's own way back, such as from a full list to the
  /// overview; null while there is none, for the page cannot be left by the
  /// swipe from the left edge on iOS as long as this is given. It does the step
  /// and answers true, or answers false when there was nothing to do.
  ///
  /// It is asked first by the [exit] button and by all that asks the page's
  /// route to pop, as the system's back and Escape do; the page is left only
  /// when it answers false or is null, and no [PopScope] in the page refuses.
  /// The first page of a navigator is never left.
  final bool Function()? onBack;

  /// Stand at the right end of the first line, before the bell.
  final List<Widget> headerButtons;

  /// Whether the frame's bell stands at the far right of the first line, where
  /// the frame gives one.
  final bool showsBell;

  /// Stands at [refreshPlace]. No other part has another place because of it,
  /// but that a title too long for both wraps. A page that has it in another
  /// row puts it among its [actions], or in its [body], instead.
  final RefreshButton? refresh;
  final RefreshPlace refreshPlace;

  /// The buttons of the page, in a row below the title; those that do not fit
  /// go on in the next row.
  final List<Widget> actions;

  final PageTools? tools;

  /// Stands at the right end of the last line of the header, and of the slim
  /// head.
  final SelectButton? select;

  /// The end of the header, below its lines and as wide as the page, for a page
  /// that draws that itself: the cover of an album, its title and buttons, and
  /// the line of its list with Select.
  ///
  /// With it the [slimHead] is shown as soon as the lower edge of this has come
  /// up to that of the slim head, so that the line of the list stays where it
  /// is. The list also stays where it is when this gets another height while
  /// the slim head is shown.
  final Widget? headerEnd;

  /// Whether [headerEnd] begins at the top of the page on a wide layout, with
  /// [exit] over its upper left corner.
  final bool headerEndIsBesideExit;

  /// Takes the place of the mini player, such as the bar of the select mode.
  final Widget? bottomSlot;

  final PageSlimHead? slimHead;

  /// Where the page opens, in place of the offset the frame has kept. It is
  /// read once, when the page opens.
  final PageStart? start;

  /// What the list shows: its filter, order, search text and section together,
  /// as one value with an `==`. When it changes the page goes to its top, also
  /// when it has changed since the frame kept the offset of the page. When
  /// it is changed by [onBack], by the frame after that, the page goes to the
  /// offset at which it last had the new value.
  final Object? listValue;

  /// Whether the page goes to the offset at which it last had this [listValue]
  /// however that is changed: for the whole list, which a search or a filter
  /// leaves for a while.
  final bool returnsToPlace;

  /// Whether the [body] only stands in for a list that is still to come: while
  /// that loads, and while it could not be loaded.
  ///
  /// The page then stands at its top, and goes to the place it is to have, such
  /// as [start] or where it was with the list before, in the first frame with
  /// the list. It gives that place up when it is scrolled before.
  final bool awaitsList;

  /// The slivers below the header, as wide as the page: their margins are their
  /// own.
  final List<Widget> body;
}

/// The title of a page, with the lines that belong to it.
@immutable
class PageTitle {
  const PageTitle(
    this.text, {
    this.kind = PageTitleKind.page,
    this.isBesideExit = false,
    this.lineAbove,
    this.lineBelow,
  });

  final String text;
  final PageTitleKind kind;

  /// Whether a title that needs no line of its own stands on the first line on
  /// compact too, right of [PageSpec.exit], and not on one below that. Where
  /// its longest word does not fit there, it has a line of its own all the
  /// same.
  final bool isBesideExit;

  /// A small line in spaced capitals: 'Library · Album'.
  final String? lineAbove;

  /// '23 albums · newest first'. On a page with [PageTools] and without
  /// [PageSpec.exit] it stands below the tabs on a wide layout, and on compact
  /// on the last line of the header, left of [PageSpec.select].
  final String? lineBelow;
}

enum PageTitleKind {
  /// The name of a page: [OsmlType.displayCompact], on a wide layout
  /// [OsmlType.display], there right of [PageSpec.exit].
  page(hasOwnLine: false),

  /// The name of what the page is about, such as an album:
  /// [OsmlType.displaySmall], on a wide layout [OsmlType.displayLarge].
  item(hasOwnLine: true),

  /// The name of what the page is about in the small letters of a slim head,
  /// where that has it, so that nothing changes when the slim head comes.
  small(hasOwnLine: false);

  const PageTitleKind({required this.hasOwnLine});

  /// Whether it always stands on a line of its own, with its line below right
  /// under it.
  final bool hasOwnLine;
}

/// The button that leaves a page.
enum PageExit {
  back('Back', OsmlSign.back),

  /// For a page that lies over the one before, as the full player does.
  close('Close', OsmlSign.closeDown);

  const PageExit(this.label, this.sign);

  final String label;
  final OsmlSign sign;
}

/// Where the template puts [PageSpec.refresh].
enum RefreshPlace {
  /// On the title's line, right after the title and before the toner patch.
  afterTitle,

  /// Left of [PageSpec.select], and in the slim head left of the Select there.
  besideSelect,
}

/// What a page has for finding something in its list.
///
/// On compact each part has a line of its own, in this order, below
/// [PageSpec.actions]. On a wide layout [sort] stands on the line of the
/// actions, and on a page without [PageSpec.exit] the [tabs] stand right of the
/// title and [search] at the right end of its line. Where the three do not fit
/// on one line, the [tabs] stand below the title.
@immutable
class PageTools {
  const PageTools({
    this.tabs,
    this.search,
    this.sort,
    this.sortReachesEdges = false,
    this.stays = false,
  });

  final Widget? tabs;
  final Widget? search;

  /// The order of the list, and its filter.
  final Widget? sort;

  /// Whether [sort] is as wide as a compact page, with margins of its own.
  final bool sortReachesEdges;

  /// Whether the lines with these parts stay at the top when the page scrolls,
  /// below the slim head where that is shown.
  final bool stays;
}

/// What stays at the top of a compact page once its whole header has scrolled
/// away, or as [PageSpec.headerEnd] says: [PageSpec.exit], the [title] and the
/// [buttons] on one line, and below it the [listLine] with Select at its right
/// end. It has no bell, and a wide layout does not show it.
@immutable
class PageSlimHead {
  const PageSlimHead({
    this.title,
    this.secondLine,
    this.cover,
    this.buttons = const [],
    this.listLine,
    this.select,
  }) : assert(
         secondLine == null || title != null,
         'A second line stands below a title.',
       );

  /// Cut where it is too long. It stands right after [PageSpec.exit], and with
  /// a [cover] at the right, against that.
  final String? title;

  /// Below the [title]: the artist of an album.
  final String? secondLine;

  /// Drawn 40 pixels square, right of the [title].
  final Widget? cover;

  /// Stand at the right end.
  final List<Widget> buttons;

  /// What the list holds, in spaced capitals: 'Tracks · 11'.
  final String? listLine;

  /// Takes the place of [PageSpec.select] here, for a page that has none of
  /// that because its Select is in [PageSpec.headerEnd].
  final SelectButton? select;
}

/// Where a page opens. A place past the end of the page is its end.
@immutable
sealed class PageStart {
  const PageStart();
}

/// Where a sliver of the body moves the page to in the first layout, by a
/// scroll offset correction.
final class StartByBody extends PageStart {
  const StartByBody();
}

/// At a scroll [offset], counted from the top of the page.
final class StartAtOffset extends PageStart {
  const StartAtOffset(this.offset);

  final double offset;
}

/// With the row [row] of the body, the first being 0, at the top of what is
/// seen: right below what stays there.
final class StartAtRow extends PageStart {
  const StartAtRow(this.row, {required this.rowHeight, this.before = 0});

  final int row;

  /// The height of every row before [row].
  final double rowHeight;

  /// The height of all else in the body before [row], such as headings.
  final double before;
}
