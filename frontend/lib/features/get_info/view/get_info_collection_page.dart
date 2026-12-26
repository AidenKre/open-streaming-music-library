import 'package:flutter/widgets.dart';
import 'package:frontend/models/library_scope.dart';

/// What is known of an album or an artist: the tags that all of its tracks can
/// be given, and the facts of them.
///
/// The page is view-only until Edit is pressed. It must be in a tab: a yes to
/// 'Discard your changes?' closes it there.
class GetInfoCollectionPage extends StatelessWidget {
  const GetInfoCollectionPage({super.key, required this.collection});

  final CollectionScope collection;

  @override
  Widget build(BuildContext context) => throw UnimplementedError();
}
