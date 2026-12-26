import 'package:flutter/widgets.dart';
import 'package:frontend/features/manage_library/manage_library_viewmodel.dart';
import 'package:frontend/features/manage_library/view/manage_library_margins.dart';
import 'package:frontend/ui/common/list_search.dart';
import 'package:frontend/ui/common/order_button.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/text_scale_cap.dart';

/// What stands between the title of the Manage library page and its rows.
///
/// On a wide layout that is what the server allows, the [search], the order and
/// 'Deletion history', on one line where they fit. On any other layout the page
/// has them in its header, and only Check again stands here.
class ManageLibraryHead extends StatelessWidget {
  const ManageLibraryHead(
    this.state,
    this.commands, {
    super.key,
    required this.isWide,
  });

  final ManageLibraryState state;
  final ManageLibraryCommands commands;
  final bool isWide;

  /// The least room on a wide page for all of it on one line.
  static const _leastForOneLine = 1060.0;

  /// The least room for the [search] beside the buttons.
  static const _leastForTwoLines = 700.0;

  /// The room for the order and 'Deletion history' beside each other on a
  /// phone: the least where the order is short, and that for the widest of
  /// each.
  static const _leastForBoth = 344.0;
  static const _mostForBoth = 375.0;

  /// Whether the label of the order needs the whole width of its button to
  /// stay on one line.
  bool get _isLongOrder => switch (state.sort) {
    .dateAdded || .recentlyPlayed || .bestMatch => true,
    .title || .artist || .year || .album => false,
  };

  Widget get search => ListSearch(
    hint: 'Search tracks',
    searchText: state.searchText,
    isWide: isWide,
    onChanged: commands.changeSearchText,
    onSubmit: commands.submitSearchText,
    onClear: commands.clearSearchText,
  );

  /// The order and 'Deletion history' beside each other, or below each other on
  /// a phone that is too narrow for both.
  Widget get orderAndHistory => OsmlTextScaleCap(
    child: isWide
        ? Row(
            mainAxisSize: .min,
            spacing: 12,
            children: [_sizedOrder, _history],
          )
        : LayoutBuilder(builder: _onPhone),
  );

  Widget _onPhone(BuildContext context, BoxConstraints room) {
    final scale = textScaleOf(context);
    final least = _isLongOrder ? _mostForBoth : _leastForBoth;
    if (room.maxWidth < least * scale) {
      return Column(
        mainAxisSize: .min,
        crossAxisAlignment: .start,
        spacing: 4,
        children: [_order, _history],
      );
    }
    return ConstrainedBox(
      constraints: BoxConstraints(maxWidth: _mostForBoth * scale),
      child: Row(
        spacing: 8,
        children: [
          Expanded(child: _order),
          _history,
        ],
      ),
    );
  }

  Widget get _sizedOrder => Builder(
    builder: (context) => SizedBox(
      width: (_isLongOrder ? 168 : 147) * textScaleOf(context),
      child: _order,
    ),
  );

  /// Its sign stays on the line of its label.
  Widget get _history => Builder(
    builder: (context) => SizedBox(
      width: (isWide ? 232 : 199) * textScaleOf(context),
      child: Button(
        label: 'Deletion history',
        sign: .forward,
        onTap: commands.pressDeletions,
      ),
    ),
  );

  Widget get _order => OrderButton(
    sorts: state.sorts,
    chosen: state.sort,
    isWide: isWide,
    saysSort: true,
    onChosen: commands.chooseSort,
  );

  Widget get _checkAgain => Button(
    label: 'Check again',
    kind: .textOnly,
    onTap: commands.pressCheckAgain,
  );

  @override
  Widget build(BuildContext context) {
    if (isWide) {
      return Padding(
        padding: EdgeInsets.only(
          left: ManageLibraryMargins.left,
          right: ManageLibraryMargins.right,
          bottom: context.osml.space(.md),
        ),
        child: OsmlTextScaleCap(child: LayoutBuilder(builder: _wideLines)),
      );
    }
    if (!state.canCheckAgain) return const SizedBox.shrink();
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: context.osml.space(.lg)),
      child: Align(alignment: .centerLeft, child: _checkAgain),
    );
  }

  Widget _wideLines(BuildContext context, BoxConstraints room) {
    final allowed = _allowed(context);
    final width = room.maxWidth / textScaleOf(context);
    if (width >= _leastForOneLine) {
      return Row(
        spacing: 12,
        children: [
          Expanded(flex: 4, child: allowed),
          Expanded(flex: 3, child: search),
          orderAndHistory,
        ],
      );
    }
    return Column(
      crossAxisAlignment: .stretch,
      spacing: 4,
      children: [
        allowed,
        if (width >= _leastForTwoLines)
          Row(
            spacing: 12,
            children: [
              Expanded(child: search),
              orderAndHistory,
            ],
          )
        else ...[
          search,
          orderAndHistory,
        ],
      ],
    );
  }

  Widget _allowed(BuildContext context) => ConstrainedBox(
    constraints: const BoxConstraints(minHeight: 44),
    child: Row(
      spacing: context.osml.space(.md),
      children: [
        Flexible(
          child: Text(
            state.deletionText,
            style: context.osml
                .type(.body)
                .copyWith(color: context.osml.color(.textMuted)),
          ),
        ),
        if (state.canCheckAgain) _checkAgain,
      ],
    ),
  );
}
