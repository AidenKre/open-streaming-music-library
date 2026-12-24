import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Says in one line whether the server is reached: 'online', with the number of
/// tracks after it where that is known, '219 tracks', or 'offline'. Each has
/// its sign before it.
class ConnectionText extends ConsumerWidget {
  const ConnectionText({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) =>
      throw UnimplementedError();
}
