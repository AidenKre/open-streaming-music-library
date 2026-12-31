import 'package:flutter/widgets.dart';
import 'package:frontend/features/auth/view/auth_text.dart';
import 'package:frontend/models/app/server_answer.dart';
import 'package:frontend/ui/common/value_line.dart';
import 'package:frontend/ui/design/rule.dart';
import 'package:frontend/ui/design/spaced_capitals.dart';
import 'package:frontend/ui/design/spoken_heading.dart';

/// That the server answered, and what it answered about itself.
class ServerFactsBox extends StatelessWidget {
  const ServerFactsBox(
    this.facts, {
    super.key,
    required this.isWide,
    this.valuesReach = 0,
  });

  final ServerAnswered facts;

  /// Whether the box stands further apart, as on a wide layout.
  final bool isWide;

  /// How far the values reach to the right past what stands above them.
  final double valuesReach;

  static const _markInsets = EdgeInsets.only(left: _markIndent);
  static const _markIndent = 8.0;
  static const _wideInsets = EdgeInsets.symmetric(horizontal: _indent);
  static const _narrowInsets = EdgeInsets.only(left: _indent);
  static const _indent = 2.0;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      SizedBox(height: isWide ? 36 : 16),
      Padding(
        padding: _markInsets,
        child: Row(
          spacing: isWide ? 12 : 8,
          children: [
            const ExcludeSemantics(
              child: AuthText('*', step: .title, ink: .success, height: 1),
            ),
            Semantics(
              liveRegion: true,
              child: const AuthText('Reachable', step: .detail, ink: .success),
            ),
          ],
        ),
      ),
      SizedBox(height: isWide ? 25 : 14),
      Padding(
        padding: EdgeInsets.only(right: valuesReach),
        child: const Rule(seed: 9),
      ),
      const SizedBox(height: 6),
      Padding(padding: isWide ? _wideInsets : _narrowInsets, child: _values()),
    ],
  );

  Widget _values() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      const SpokenHeading(
        child: SpacedCapitals('This server', ink: .secondInk),
      ),
      const SizedBox(height: 15),
      ValueLine(
        label: 'Answered in',
        value: '${facts.answerTime.inMilliseconds} ms',
      ),
      if (facts.signupEnabled case final isOpen?) ...[
        SizedBox(height: isWide ? 25 : 17),
        ValueLine(
          label: 'New accounts',
          value: isOpen ? 'Can be created here' : 'Cannot be created here',
        ),
      ],
    ],
  );
}
