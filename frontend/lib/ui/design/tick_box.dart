import 'sign.dart';
import 'tokens.dart';

/// How a tick box looks, and what a screen reader says of it.
enum TickBoxLook {
  ticked(
    OsmlSign.ticked,
    weight: SignWeight.heavy,
    ink: OsmlColor.firstInk,
    isTicked: true,
    canBePicked: true,
  ),
  empty(
    OsmlSign.unticked,
    weight: SignWeight.regular,
    ink: OsmlColor.textMuted,
    isTicked: false,
    canBePicked: true,
  ),

  /// For what cannot be picked. It is not faded itself: the row or cover it
  /// stands on fades as a whole.
  unpickable(
    OsmlSign.unpickable,
    weight: SignWeight.regular,
    ink: OsmlColor.textMuted,
    isTicked: false,
    canBePicked: false,
  );

  const TickBoxLook(
    this.sign, {
    required this.weight,
    required this.ink,
    required this.isTicked,
    required this.canBePicked,
  });

  final OsmlSign sign;
  final SignWeight weight;
  final OsmlColor ink;

  /// Whether a screen reader says that it is ticked.
  final bool isTicked;

  /// Whether a press on the row or the card that has it picks that.
  final bool canBePicked;
}
