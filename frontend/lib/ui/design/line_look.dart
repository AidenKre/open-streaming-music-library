/// How the line of a progress bar or a slider is drawn.
enum LineLook {
  /// Small equals signs up to the value, close together, for a line along an
  /// edge.
  fine,

  /// Equals signs up to the value.
  thin,

  /// Larger mixed signs up to the value, printed a second time in the second
  /// ink.
  typed,
}
