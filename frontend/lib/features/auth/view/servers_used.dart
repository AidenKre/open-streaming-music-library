import 'package:flutter/widgets.dart';
import 'package:frontend/features/auth/view/auth_head.dart';
import 'package:frontend/models/app/known_server.dart';
import 'package:frontend/models/device_time_text.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/rule.dart';
import 'package:frontend/ui/design/section.dart';
import 'package:frontend/ui/design/tokens.dart';

/// The servers signed in to before, newest first, each with a button to use it.
class ServersUsed extends StatelessWidget {
  const ServersUsed({
    super.key,
    required this.servers,
    required this.times,
    required this.isEnabled,
    required this.onUse,
  });

  final List<KnownServer> servers;
  final DeviceTimeFormatter times;
  final bool isEnabled;
  final ValueChanged<String> onUse;

  static const _narrowStart = EdgeInsets.only(top: _textDrop, left: _indent);
  static const _wideStart = EdgeInsets.only(top: _textDrop);
  static const _indent = 2.0;
  static const _textDrop = 6.0;
  static const _wideGap = EdgeInsets.only(bottom: _wideBelow);
  static const _narrowGap = EdgeInsets.only(bottom: _narrowBelow);
  static const _wideBelow = 2.0;
  static const _narrowBelow = 8.0;

  @override
  Widget build(BuildContext context) => OsmlLayoutBuilder(
    builder: (context, layout) {
      final isWide = layout.atLeast(.wide);
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Section('Servers used before'),
          SizedBox(height: isWide ? 6 : 3),
          for (final (index, server) in servers.indexed) ...[
            _row(context, server, isFirst: index == 0, isWide: isWide),
            if (isWide) const Rule(seed: 4),
          ],
        ],
      );
    },
  );

  Widget _row(
    BuildContext context,
    KnownServer server, {
    required bool isFirst,
    required bool isWide,
  }) {
    final when = isWide
        ? times.dateTime(server.signedInAtUtcMs)
        : times.dayAndMonth(server.signedInAtUtcMs);
    return Padding(
      padding: isWide ? _wideGap : _narrowGap,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: context.osml.space(.sm),
        children: [
          Expanded(
            child: Padding(
              padding: isWide ? _wideStart : _narrowStart,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: 3,
                children: [
                  Text(
                    server.address,
                    style: context.osml
                        .type(.body)
                        .copyWith(
                          color: context.osml.color(.text),
                          fontWeight: OsmlWeight.strong,
                        ),
                  ),
                  AuthText.quiet('Last signed in $when'),
                ],
              ),
            ),
          ),
          SizedBox(
            width: 64,
            child: Button(
              label: 'Use',
              spokenLabel: 'Use ${server.address}',
              kind: isFirst ? .primary : .outlined,
              enabled: isEnabled,
              onTap: () => onUse(server.address),
            ),
          ),
        ],
      ),
    );
  }
}
