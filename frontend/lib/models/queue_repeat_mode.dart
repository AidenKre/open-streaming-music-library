enum QueueRepeatMode {
  off,
  all,
  one;

  /// Whether the first entry of a queue follows its last one.
  bool get wrapsAround => switch (this) {
    all => true,
    off || one => false,
  };

  /// The mode stored under its [name]; [off] for any other text.
  static QueueRepeatMode stored(String name) => values.asNameMap()[name] ?? off;
}
