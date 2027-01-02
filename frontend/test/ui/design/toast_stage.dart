import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/toast.dart';

import '../../helpers/pressables.dart';

/// How wide the toasts are, as on a phone.
const _width = 370.0;

/// Shows one toast at a time, as an app does, and takes it away when it says
/// that it has ended.
class ToastStage {
  ToastStage(this._tester);

  final WidgetTester _tester;

  /// What the toasts reported, in order: 'first ended', 'first pressed'.
  final reports = <String>[];

  /// Runs in the callback of a button, after its report.
  VoidCallback? whenPressed;

  /// How often the page behind the toast was pressed.
  int pressesBehind = 0;

  final _shown = ValueNotifier<Widget?>(null);

  /// Puts a toast called [name] in the place of the one shown. One with the
  /// same name is the same toast, built again.
  void put(
    String name, {
    String title = 'Queue cleared.',
    String? detail,
    bool hasButton = false,
  }) => _shown.value = Toast(
    key: ValueKey(name),
    title: title,
    detail: detail,
    action: hasButton
        ? (
            label: 'Undo',
            sign: .undo,
            onTap: () {
              reports.add('$name pressed');
              whenPressed?.call();
            },
          )
        : null,
    onEnd: () {
      reports.add('$name ended');
      _shown.value = null;
    },
  );

  /// Lays the stage out with what was [put] on it.
  Future<void> open() => showPressables(_tester, [
    SizedBox(
      width: _width,
      child: Stack(
        alignment: Alignment.center,
        children: [
          Positioned.fill(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              excludeFromSemantics: true,
              onTap: () => pressesBehind++,
            ),
          ),
          ValueListenableBuilder(
            valueListenable: _shown,
            builder: (_, toast, _) =>
                SizedBox(width: _width, child: toast ?? const SizedBox()),
          ),
        ],
      ),
    ),
  ]);

  bool get isShowing => _toast.evaluate().isNotEmpty;

  Rect get place => _tester.getRect(_toast);
}

final _toast = find.byType(Toast);

/// Lets [milliseconds] pass, and draws what has changed by then.
Future<void> letPass(WidgetTester tester, int milliseconds) async {
  await tester.pump(Duration(milliseconds: milliseconds));
  await tester.pump();
}
