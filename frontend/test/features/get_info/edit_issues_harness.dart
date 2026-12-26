import 'package:flutter_test/flutter_test.dart' show expect;
import 'package:frontend/features/get_info/get_info_viewmodel.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/edit_issue.dart';
import 'package:frontend/playback/media_token_binding.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers/edit_outbox_harness.dart';
import '../../helpers/edit_server.dart';
import '../../helpers/queued_toasts.dart';
import '../../helpers/run_async_until.dart';
import '../../helpers/test_database.dart';

/// The sheet of the edits that need the person, with the product's own edit
/// outbox and an [EditServer].
class EditIssuesHarness {
  EditIssuesHarness._(this.server, this.app);

  /// [isServerBlocked]: the app is online, but the server could not be checked.
  static Future<EditIssuesHarness> create({
    bool isServerBlocked = false,
  }) async {
    SharedPreferences.setMockInitialValues({});
    final server = EditServer();
    return EditIssuesHarness._(
      server,
      await EditOutboxHarness.onServer(
        testDatabase(),
        server,
        overrides: [
          if (isServerBlocked)
            streamsUnavailableNowProvider.overrideWithValue(true),
        ],
      ),
    );
  }

  final EditServer server;
  final EditOutboxHarness app;

  EditIssuesState get state => app.container.read(editIssuesStateProvider);

  EditIssuesCommands get commands =>
      app.container.read(editIssuesCommandsProvider);

  /// Opens the sheet once [count] edits are listed.
  Future<EditIssuesState> open({required int count}) async {
    app.container.listen(editIssuesStateProvider, (_, _) {});
    return shows((state) => state.issues.length == count, '$count edits');
  }

  /// The first state from now on that [matches].
  Future<EditIssuesState> shows(
    bool Function(EditIssuesState state) matches,
    String reason,
  ) async {
    await turnsUntil(() => matches(state), reason: reason);
    return state;
  }

  /// Waits until no edit is left, which the sheet says and stays open.
  Future<void> isDone() async {
    await shows((state) => state.status is EmptyStatus, 'nothing to review');
    expect(state.status, const EmptyStatus(message: 'Nothing to review'));
    expect(state.isOpen, true);
  }

  /// An edit of the title of 'Noon', in conflict with another genre on the
  /// server.
  Future<void> conflictOnTrack() async {
    await app.editTrack('a', {'title': 'Midday'});
    server.change('a', {'genre': 'Theirs'});
    await app.outbox.flush();
  }

  EditIssue issueNamed(String name) =>
      state.issues.singleWhere((issue) => issue.name == name);

  List<String> get messages => [
    for (final toast in queuedToasts(app.container)) toast.message,
  ];
}
