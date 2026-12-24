enum QueueRepeatMode {
  off,
  all,
  one;

  /// The mode stored under its [name]; [off] for any other text.
  static QueueRepeatMode stored(String name) => values.asNameMap()[name] ?? off;
}
