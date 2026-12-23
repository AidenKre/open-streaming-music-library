import 'package:flutter/widgets.dart';

import 'osml_theme.dart';
import 'page_head_line.dart';
import 'page_spec.dart';
import 'refresh_button.dart';
import 'rule.dart';
import 'select_button.dart';
import 'spaced_capitals.dart';
import 'tokens.dart';

/// Draws a [PageSlimHead], with a rule along its lower edge.
class PageSlimHeadBar extends StatelessWidget {
  const PageSlimHeadBar(
    this.slimHead, {
    super.key,
    required this.exit,
    required this.onExit,
    required this.refresh,
    required this.select,
  });

  final PageSlimHead slimHead;
  final PageExit? exit;
  final VoidCallback onExit;

  /// Stands left of [select].
  final RefreshButton? refresh;
  final SelectButton? select;

  List<Widget> get _listButtons => [?refresh, ?select];

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: .stretch,
    children: [
      Padding(
        padding: EdgeInsets.fromLTRB(exit == null ? 18 : 10, 2, 16, 4),
        child: Row(
          spacing: 8,
          children: [
            if (exit case final exit?) PageExitButton(exit, onTap: onExit),
            Expanded(child: _titleAndCover),
            for (final button in slimHead.buttons) InHeadLine(child: button),
          ],
        ),
      ),
      if (slimHead.listLine != null || _listButtons.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(left: 18, right: 16, bottom: 4),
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
        padding: EdgeInsets.symmetric(horizontal: 16),
        child: Rule(color: .borderStrong, seed: 10),
      ),
    ],
  );

  /// The title right after the exit button or, with a cover, against that.
  Widget get _titleAndCover {
    final cover = slimHead.cover;
    return Row(
      spacing: 14,
      children: [
        Expanded(
          child: Padding(
            padding: EdgeInsets.only(
              left: exit != null && cover == null ? 28 : 0,
              top: 3,
            ),
            child: Column(
              crossAxisAlignment: cover == null ? .start : .end,
              children: [
                if (slimHead.title case final title?)
                  _CutLine(
                    title,
                    step: .body,
                    color: .text,
                    weight: const FontWeight(650),
                  ),
                if (slimHead.secondLine case final line?)
                  _CutLine(line, step: .detail, color: .textMuted),
              ],
            ),
          ),
        ),
        if (cover != null) SizedBox.square(dimension: 40, child: cover),
      ],
    );
  }
}

/// One line of text, cut where it is too long.
class _CutLine extends StatelessWidget {
  const _CutLine(
    this.line, {
    required this.step,
    required this.color,
    this.weight = FontWeight.w400,
  });

  final String line;
  final OsmlType step;
  final OsmlColor color;
  final FontWeight weight;

  @override
  Widget build(BuildContext context) => Text(
    line,
    maxLines: 1,
    overflow: TextOverflow.ellipsis,
    style: context.osml
        .type(step)
        .copyWith(color: context.osml.color(color), fontWeight: weight),
  );
}
