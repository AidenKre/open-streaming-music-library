import 'dart:async';

/// A value that tells its listeners each new one, as a watch of the database
/// does.
class WatchedValue<T> {
  WatchedValue(this._value);

  T _value;
  final _changes = StreamController<T>.broadcast();

  T get value => _value;
  set value(T value) {
    _value = value;
    _changes.add(value);
  }

  Stream<T> watch() => Stream.multi((listener) {
    listener.add(_value);
    listener.onCancel = _changes.stream.listen(listener.add).cancel;
  });
}
