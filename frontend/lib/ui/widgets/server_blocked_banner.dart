import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/models/condition_texts.dart';
import 'package:frontend/models/server_blocked_reason.dart';
import 'package:frontend/ui/session_controller.dart';

/// The persistent blocked banner, by the session's reason. Different server:
/// Reset (keep the URL) or Disconnect, each confirmed.
/// Signed out: Log in, which logs out first and keeps the unsent
/// uploads and deletions for the same user's next login. Renders nothing
/// when the session is not blocked.
class ServerBlockedBanner extends ConsumerWidget {
  const ServerBlockedBanner({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final session = ref.watch(sessionControlsProvider);
    final reason = session.serverBlocked;
    final texts = serverBlockedTexts(reason);
    if (texts == null) return const SizedBox.shrink();
    final signedOut = reason == ServerBlockedReason.signedOut;
    final colors = Theme.of(context).colorScheme;
    final onBanner = colors.onError;
    return Material(
      color: colors.error,
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
          child: Row(
            children: [
              Icon(
                signedOut ? Icons.lock_outline : Icons.dns_outlined,
                size: 16,
                color: onBanner,
              ),
              const SizedBox(width: 8),
              // Text then buttons; the buttons wrap below the text when
              // there is no room (narrow width, large text).
              Expanded(
                child: Wrap(
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      '${texts.title}: ${texts.detail[0].toLowerCase()}'
                      '${texts.detail.substring(1)}',
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: onBanner,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    if (signedOut)
                      TextButton(
                        style: TextButton.styleFrom(foregroundColor: onBanner),
                        onPressed: () =>
                            unawaited(session.logOutKeepingUnsent()),
                        child: const Text('Log in'),
                      )
                    else ...[
                      TextButton(
                        style: TextButton.styleFrom(foregroundColor: onBanner),
                        onPressed: () =>
                            unawaited(session.resetBlockedServer()),
                        child: const Text('Reset'),
                      ),
                      TextButton(
                        style: TextButton.styleFrom(foregroundColor: onBanner),
                        onPressed: () => unawaited(session.disconnect()),
                        child: const Text('Disconnect'),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
