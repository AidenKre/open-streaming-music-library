import 'package:riverpod/riverpod.dart';

/// The base of every view model: it holds one immutable state [S] for a
/// screen, takes the user's input, and acts on the model or on that state. It
/// uses no widgets; views draw the state and decide nothing.
///
/// A class in `features/` that holds state extends this, never [Notifier] or
/// another state holder. Only the files of a view model may reach the model:
/// the layering test finds them by this class.
abstract class ViewModel<S> extends Notifier<S> {}
