import 'package:flutter/widgets.dart';

import 'cover.dart' show CoverShape;

/// The cover of an album or the picture of an artist, held on the page the way
/// a row and a card show it.
///
/// It fills the box it is given. What reaches past that box takes no room and
/// no press. A screen reader skips all of it.
///
/// A [CoverShape.square] one is turned by less than two degrees and held by a
/// strip of tape. From a width of 90 pixels on it has crop marks outside its
/// corners. A [CoverShape.round] one stands upright in a ring of typed dots.
class ItemCover extends StatelessWidget {
  const ItemCover({
    super.key,
    this.shape = CoverShape.square,
    this.isPlaying = false,
    this.seed = 0,
    required this.child,
  });

  final CoverShape shape;

  /// Whether something of the item is the current track. The tape or the ring
  /// is then in the first ink.
  ///
  /// From a width of 90 pixels on, a square cover also has the label 'Playing'
  /// at its left edge, a little tilted: near the bottom, or near the top where
  /// it is less than 130 pixels wide. The label has the colours of the dark
  /// theme in every theme, as covers have.
  final bool isPlaying;

  /// Picks the turn, the place of the tape and the marks, so that neighbours
  /// are not held alike.
  final int seed;

  /// The picture itself, already cut to [shape].
  final Widget child;

  @override
  Widget build(BuildContext context) => throw UnimplementedError();
}
