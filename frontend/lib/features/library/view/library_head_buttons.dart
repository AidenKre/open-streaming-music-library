import 'package:flutter/widgets.dart';
import 'package:frontend/models/library_shuffle.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/text_scale_cap.dart';

const _signWidth = 52.0;

/// Plays the whole library in a random order, on the first line of a compact
/// page. It reads 'Shuffle', or shows only its sign.
///
/// A screen reader hears the label of [shuffle], 'Shuffle library', and after
/// it why the button is off, where it is.
class CompactShuffleButton extends StatelessWidget {
  const CompactShuffleButton(
    this.shuffle, {
    super.key,
    required this.showsWord,
    required this.onTap,
  });

  final LibraryShuffle shuffle;

  /// Whether there is room for its word: the bell of the frame takes that on a
  /// phone.
  final bool showsWord;

  final VoidCallback onTap;

  static const _wordWidth = 132.0;

  @override
  Widget build(BuildContext context) {
    final LibraryShuffle(:spokenText, :offReason, :isBusy) = shuffle;
    final enabled = offReason == null;
    return showsWord
        ? _AtLeastWide(
            _wordWidth,
            child: Button(
              label: 'Shuffle',
              spokenLabel: spokenText,
              sign: .shuffle,
              enabled: enabled,
              isBusy: isBusy,
              onTap: onTap,
            ),
          )
        : _AtLeastWide(
            _signWidth,
            child: Button.signOnly(
              sign: .shuffle,
              label: spokenText,
              enabled: enabled,
              isBusy: isBusy,
              onTap: onTap,
            ),
          );
  }
}

/// Leads to the settings, on the first line of a compact page: a sign, spoken
/// as 'Settings'.
class SettingsSignButton extends StatelessWidget {
  const SettingsSignButton({super.key, required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => _AtLeastWide(
    _signWidth,
    child: Button.signOnly(
      sign: .settings,
      label: 'Settings',
      kind: .quiet,
      onTap: onTap,
    ),
  );
}

/// [child] at least [width] pixels wide, at the plain text size.
class _AtLeastWide extends StatelessWidget {
  const _AtLeastWide(this.width, {required this.child});

  final double width;
  final Widget child;

  @override
  Widget build(BuildContext context) => OsmlTextScaleCap(
    child: Builder(
      builder: (context) => ConstrainedBox(
        constraints: BoxConstraints(minWidth: width * textScaleOf(context)),
        child: child,
      ),
    ),
  );
}
