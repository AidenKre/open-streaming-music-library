import '../../../app/features/example/example_viewmodel.dart';

/// Records every command the page sends, for widget tests that override
/// `exampleCommandsProvider`.
class FakeExampleCommands implements ExampleCommands {
  final calls = <String>[];

  @override
  void pressArtist() => calls.add('artist');

  @override
  void retry() => calls.add('retry');
}
