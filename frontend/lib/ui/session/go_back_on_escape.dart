import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// Answers a key event of a [Focus] around pages: a press of Escape calls
/// [goBack], unless something nearer to the keyboard focus takes it.
///
/// - What can dismiss itself, such as an open menu, a dialog or an open list of
///   suggestions, is left to do so: the event is ignored here.
/// - A text field on a page loses the focus, and nothing else happens. The next
///   press goes back.
KeyEventResult goBackOnEscape(KeyEvent event, {required VoidCallback goBack}) {
  if (event is! KeyDownEvent || event.logicalKey != LogicalKeyboardKey.escape) {
    return KeyEventResult.ignored;
  }
  final focused = FocusManager.instance.primaryFocus?.context;
  final field = focused?.findAncestorStateOfType<EditableTextState>();
  if (field != null) {
    // The field's own chain (its toolbar, Autocomplete options, a dialog
    // or sheet around it) goes first: the app's shortcuts deliver it.
    final route = ModalRoute.of(field.context);
    if (_autocompleteOptionsOpen(field.context) ||
        (route != null && route is! PageRoute)) {
      return KeyEventResult.ignored;
    }
    // A field on a page: Escape leaves the field (the field's own chain
    // stops at the page route's disabled dismiss); the next one is back.
    FocusManager.instance.primaryFocus?.unfocus();
    return KeyEventResult.handled;
  }
  if (focused != null) {
    // What can dismiss itself gets the key through the app's shortcuts.
    final dismiss = Actions.maybeFind<DismissIntent>(focused);
    if (dismiss != null && dismiss.isEnabled(const DismissIntent())) {
      return KeyEventResult.ignored;
    }
  }
  goBack();
  return KeyEventResult.handled;
}

bool _autocompleteOptionsOpen(BuildContext context) {
  OverlayPortal? optionsPortal;
  var showing = false;
  context.visitAncestorElements((e) {
    // RawAutocomplete owns the portal immediately around its field.
    // Its DismissIntent stays enabled even after the options close, so
    // that action's enablement alone cannot tell us whether it can dismiss.
    final widget = e.widget;
    if (widget is OverlayPortal) optionsPortal = widget;
    if (widget is RawAutocomplete) {
      showing = optionsPortal?.controller.isShowing ?? false;
      return false;
    }
    return true;
  });
  return showing;
}
