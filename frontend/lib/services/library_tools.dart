import 'package:frontend/models/app/library_tool.dart';
import 'package:riverpod/riverpod.dart';

/// The tools offered now, in the order of [LibraryTool]. One the server does
/// not advertise is absent.
final libraryToolsProvider = Provider<List<LibraryTool>>(
  (ref) => throw UnimplementedError(),
);

/// Home's shortcuts, in their order. One whose tool is not offered or whose
/// count is 0 is absent.
final homeShortcutsProvider = Provider<List<HomeShortcut>>(
  (ref) => throw UnimplementedError(),
);
