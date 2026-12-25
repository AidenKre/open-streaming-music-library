import 'package:flutter/widgets.dart';

import 'osml_theme.dart';

/// Why the control above it is off: [reason], a sentence on as many lines as it
/// needs. A screen reader stops at it on its own.
class ReasonLine extends StatelessWidget {
  const ReasonLine(this.reason, {super.key});

  final String reason;

  @override
  Widget build(BuildContext context) {
    final osml = context.osml;
    return Semantics(
      container: true,
      child: Text(
        reason,
        style: osml.type(.detail).copyWith(color: osml.color(.textMuted)),
      ),
    );
  }
}
