/// The list a pair of possible duplicates is on. The names are those of the
/// server.
enum DuplicatePairStatus {
  open('Open'),
  dismissed('Dismissed');

  const DuplicatePairStatus(this.label);

  final String label;

  DuplicatePairStatus get other => switch (this) {
    open => dismissed,
    dismissed => open,
  };
}
