import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/models/library_scope.dart';

/// The page of [album]: its title, its artist, which is a button, and how many
/// tracks it has. While there is nothing of it to show, the page says why, with
/// a button 'Try again' where that can help.
class ExamplePage extends ConsumerWidget {
  const ExamplePage({super.key, required this.album});

  /// The key of the button 'Try again'.
  static const retryKey = ValueKey('example.retry');

  final AlbumScope album;

  @override
  Widget build(BuildContext context, WidgetRef ref) =>
      throw UnimplementedError();
}
