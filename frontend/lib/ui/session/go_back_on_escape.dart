import 'package:flutter/widgets.dart';

/// Answers a key event of a [Focus] around pages: a press of Escape calls
/// [goBack], unless something nearer to the keyboard focus takes it.
///
/// - What can dismiss itself, such as an open menu, a dialog or an open list of
///   suggestions, is left to do so: the event is ignored here.
/// - A text field on a page loses the focus, and nothing else happens. The next
///   press goes back.
KeyEventResult goBackOnEscape(KeyEvent event, {required VoidCallback goBack}) =>
    throw UnimplementedError();
