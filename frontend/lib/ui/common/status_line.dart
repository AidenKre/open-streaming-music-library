import 'package:flutter/widgets.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/dotted_line.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/sign.dart';
import 'package:frontend/ui/design/text_scale_cap.dart';

/// One thing that goes on or has failed beside a list, in a line as wide as its
/// room and at least 44 pixels high. A long message goes on in more lines.
class StatusLine extends StatelessWidget {
  /// Something that goes on, in muted letters.
  const StatusLine.running(this.message, {super.key})
    : action = null,
      _isFailure = false;

  /// Something that has failed: with an x before it, the [action] at the right
  /// end and dots in the error colour below.
  const StatusLine.failed(this.message, {super.key, this.action})
    : _isFailure = true;

  final String message;

  /// Null where there is nothing to do about it.
  final ({String label, VoidCallback onTap})? action;

  final bool _isFailure;

  /// Where the words of a failure begin, after its x.
  static const _indent = 22.0;

  @override
  Widget build(BuildContext context) => OsmlTextScaleCap(
    child: Stack(
      children: [
        if (_isFailure)
          Positioned(
            left: _indent,
            right: 0,
            bottom: -3,
            child: DottedLine(
              ink: context.osml.color(.error).withValues(alpha: 0.55),
            ),
          ),
        Row(
          spacing: context.osml.space(.md),
          children: [
            Expanded(child: _words(context)),
            if (action case (:final label, :final onTap))
              Button(label: label, kind: .textOnly, onTap: onTap),
          ],
        ),
      ],
    ),
  );

  Widget _words(BuildContext context) {
    final osml = context.osml;
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 44),
      child: Padding(
        // The label of the button stands as far above the middle.
        padding: const EdgeInsets.only(top: 9, bottom: 13),
        child: Align(
          alignment: .centerLeft,
          heightFactor: 1,
          child: Row(
            crossAxisAlignment: .start,
            children: [
              if (_isFailure)
                ExcludeSemantics(
                  child: SizedBox(
                    width: _indent,
                    child: Align(
                      alignment: const Alignment(-0.8, 0),
                      heightFactor: 1,
                      child: Sign(.close, label: message, ink: .error),
                    ),
                  ),
                ),
              Expanded(
                child: Text(
                  message,
                  style: osml
                      .type(.body)
                      .copyWith(
                        color: osml.color(_isFailure ? .text : .textMuted),
                      ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
