import 'dart:math';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/effects_queue.dart';
import 'package:frontend/models/app/navigation.dart';
import 'package:frontend/ui/design/app_mark.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/pressable.dart';
import 'package:frontend/ui/design/pressed_ground.dart';
import 'package:frontend/ui/design/rule.dart';
import 'package:frontend/ui/design/slab.dart';
import 'package:frontend/ui/shell/frame_bar_line.dart';

/// Where the frame has a top bar.
enum FrameTopBar {
  /// At every width, over a page without a first line of its own.
  always,

  /// From the wide class on. Below it the page has a first line of its own.
  wideOnly,

  /// Nowhere: the page has a bar of its own at every width.
  never;

  bool isShown({required bool isWide}) => switch (this) {
    .always => true,
    .wideOnly => isWide,
    .never => false,
  };

  /// How high the bar is below the safe area.
  static double heightOf({required bool isWide}) =>
      isWide ? WideTopBar.height : CompactTopBar.height;
}

/// The top bar of a frame below the wide class: the [actions] and, at its right
/// end, the [bell].
class CompactTopBar extends StatelessWidget {
  const CompactTopBar({super.key, required this.actions, required this.bell});

  static const height = 56.0;

  final List<Widget> actions;
  final Widget? bell;

  @override
  Widget build(BuildContext context) => SizedBox(
    height: height,
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.end,
        spacing: context.osml.space(.sm),
        children: [...actions, ?bell],
      ),
    ),
  );
}

/// The top bar of a wide frame: the mark, the links, the [actions], the [bell],
/// the [shuffleButton] and the [connection] in one line, over a rule.
///
/// The link of [tab] is marked, or that of Settings while its page is open on
/// that tab.
class WideTopBar extends ConsumerWidget {
  const WideTopBar({
    super.key,
    required this.tab,
    required this.onPressTab,
    required this.markLettering,
    required this.markLabel,
    required this.actions,
    required this.bell,
    required this.shuffleButton,
    required this.connection,
  });

  static const height = 64.0;

  static const _settings = OpenSettings();

  final ShellTab tab;
  final ValueChanged<ShellTab> onPressTab;
  final String markLettering;
  final String markLabel;
  final List<Widget> actions;
  final Widget? bell;
  final Widget? shuffleButton;
  final Widget? connection;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isInSettings = ref.watch(
      navigationProvider.select((now) => now.stackOf(tab).contains(_settings)),
    );
    return SizedBox(
      height: height,
      child: Stack(
        children: [
          Positioned(
            left: 40,
            right: 40,
            top: 8,
            height: 44,
            child: FrameBarLine(
              start: [
                BarLinePart(
                  AppMark(lettering: markLettering, label: markLabel),
                ),
                ..._links(ref, isInSettings: isInSettings),
              ],
              end: [
                for (final action in actions) BarLinePart(action, gap: 8),
                if (bell case final bell?) BarLinePart(bell, gap: 8),
              ],
              extras: [
                if (shuffleButton case final button?)
                  BarLinePart(button, gap: 12, leastGap: 8),
                if (connection case final connection?)
                  BarLinePart(connection, gap: 20, leastGap: 8),
              ],
            ),
          ),
          const Positioned(
            left: 40,
            right: 40,
            bottom: 0,
            child: Rule(color: .borderStrong, seed: 2),
          ),
        ],
      ),
    );
  }

  List<BarLinePart> _links(WidgetRef ref, {required bool isInSettings}) {
    final links = [
      for (final linked in ShellTab.values)
        if (linked != .queue)
          _Link(
            name: linked.label,
            isMarked: linked == tab && !isInSettings,
            onPress: () => onPressTab(linked),
          ),
      _Link(
        name: 'Settings',
        isMarked: isInSettings,
        onPress: () => _openSettings(ref),
      ),
    ];
    return [
      for (final (index, link) in links.indexed)
        index == 0
            ? BarLinePart(link, gap: 19.6, leastGap: 10)
            : BarLinePart(link, gap: 16, leastGap: 4),
    ];
  }

  void _openSettings(WidgetRef ref) {
    final pages = ref.read(navigationProvider).stackOf(tab);
    if (pages.lastOrNull == _settings) return;
    ref.read(effectsCommandsProvider).open(_settings);
  }
}

/// The name of a page. The marked one stands on a slab, and is turned a little
/// with it.
class _Link extends StatelessWidget {
  const _Link({
    required this.name,
    required this.isMarked,
    required this.onPress,
  });

  final String name;
  final bool isMarked;
  final VoidCallback onPress;

  @override
  Widget build(BuildContext context) {
    final scale = MediaQuery.textScalerOf(context).scale(1);
    return Pressable(
      onTap: onPress,
      builder: (context, states) => Semantics(
        button: true,
        selected: isMarked,
        label: name,
        excludeSemantics: true,
        child: SizedBox(
          height: 44,
          child: Center(
            widthFactor: 1,
            // The word is in the middle, and the slab reaches further down.
            child: Padding(
              padding: EdgeInsets.only(top: 5 * scale),
              child: _onSlab(
                PressedGround(
                  isPressed: states.contains(WidgetState.pressed),
                  child: Container(
                    height: 27 * scale,
                    padding: const EdgeInsets.fromLTRB(9, 2, 9, 0) * scale,
                    child: _word(context),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _onSlab(Widget word) => !isMarked
      ? word
      : Transform.rotate(
          angle: -1.5 * pi / 180,
          child: Slab(
            ink: .second,
            nearSecondPrint: true,
            seed: 9,
            child: word,
          ),
        );

  Widget _word(BuildContext context) {
    final osml = context.osml;
    final style = osml.type(.title).copyWith(fontSize: 15.03);
    return isMarked
        ? SlabLabel(name, style: style)
        : Text(
            name,
            style: style.copyWith(
              fontWeight: const FontWeight(320),
              color: osml.color(.textMuted),
            ),
          );
  }
}
