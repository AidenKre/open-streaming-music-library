import 'package:flutter/widgets.dart';

import 'layout.dart';
import 'osml_theme.dart';
import 'page_head_line.dart';
import 'page_spec.dart';
import 'refresh_button.dart';
import 'rule.dart';
import 'select_button.dart';
import 'small_title.dart';
import 'spaced_capitals.dart';

// The measures here are from the approved drawing: see tokens.dart.

/// Draws a [PageSlimHead], with a rule along its lower edge.
class PageSlimHeadBar extends StatelessWidget {
  const PageSlimHeadBar(
    this.slimHead, {
    super.key,
    required this.exit,
    required this.onExit,
    this.isTitleInMiddle = false,
    required this.refresh,
    required this.select,
  });

  final PageSlimHead slimHead;
  final PageExit? exit;
  final VoidCallback onExit;

  /// Whether the title stands in the middle of its room, and not right after
  /// the exit button.
  final bool isTitleInMiddle;

  /// Stands left of [select].
  final RefreshButton? refresh;
  final SelectButton? select;

  List<Widget> get _listButtons => [?refresh, ?select];

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: .stretch,
    children: [
      Padding(
        padding: switch (exit) {
          _ when isTitleInMiddle => PageMargins.compactBetweenButtons,
          null => PageMargins.compact,
          _ => PageMargins.compactAtExit,
        }.copyWith(top: 2, bottom: 4),
        child: Row(
          spacing: 8,
          children: [
            if (exit case final exit?) PageExitButton(exit, onTap: onExit),
            Expanded(child: _titleAndCover(context)),
            for (final button in slimHead.buttons) InHeadLine(child: button),
          ],
        ),
      ),
      if (slimHead.listLine != null || _listButtons.isNotEmpty)
        Padding(
          padding: PageMargins.compact.copyWith(bottom: 4),
          child: Row(
            spacing: 8,
            children: [
              Expanded(
                child: switch (slimHead.listLine) {
                  null => const SizedBox.shrink(),
                  final line => SpacedCapitals(line, ink: .firstInk),
                },
              ),
              for (final button in _listButtons) InHeadLine(child: button),
            ],
          ),
        ),
      const Padding(
        padding: PageMargins.compactFrames,
        child: Rule(color: .borderStrong, seed: 10),
      ),
    ],
  );

  /// The title right after the exit button, with a cover against that, or in
  /// the middle.
  Widget _titleAndCover(BuildContext context) {
    final cover = slimHead.cover;
    return Row(
      spacing: 14,
      children: [
        Expanded(
          child: Padding(
            padding: EdgeInsets.only(
              left: exit != null && cover == null && !isTitleInMiddle
                  ? exitToTitle.left
                  : 0,
              top: isTitleInMiddle ? 0 : 3,
            ),
            child: Column(
              crossAxisAlignment: switch (cover) {
                _ when isTitleInMiddle => .center,
                null => .start,
                _ => .end,
              },
              children: [
                if (slimHead.title case final title?)
                  SmallTitle(title, maxLines: 1),
                if (slimHead.secondLine case final line?)
                  Text(
                    line,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: context.osml
                        .type(.detail)
                        .copyWith(color: context.osml.color(.textMuted)),
                  ),
              ],
            ),
          ),
        ),
        if (cover != null) SizedBox.square(dimension: 40, child: cover),
      ],
    );
  }
}
