import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/notifications/notifications_viewmodel.dart';
import 'package:frontend/models/activity/activity_item.dart';
import 'package:frontend/models/app/confirm_prompt.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/destination_payloads.dart';
import 'package:frontend/models/app/effects_queue.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/services/activity/activity_registration.dart';
import 'package:frontend/services/app_settings.dart';
import 'package:frontend/ui/design/dialog.dart';
import 'package:frontend/ui/design/page_frame_scope.dart';
import 'package:frontend/ui/design/panel_area.dart';
import 'package:frontend/ui/design/panel_route.dart';
import 'package:frontend/ui/design/toast.dart';
import 'package:frontend/ui/shell/app_root.dart';

import '../../helpers/activity_fakes.dart' show testValue;
import '../../helpers/osml_app.dart';
import '../../helpers/pressables.dart';
import '../../helpers/test_container.dart';
import '../design/panel_stage.dart';
import 'app_frame_stage.dart' show setWindow;

const externalLink = OpenExternalLink(LastfmCreditLink());

Destination albumNo(int id) => OpenAlbum(AlbumScope(artistId: 1, albumId: id));

/// An [AppRoot] in the root navigator of an app. Below it is a navigator of the
/// session, and in that a frame while [frame] names one: with a page that has
/// a [BellReader], and a bar of 112 pixels with the pressables 'pause' and
/// 'skip'.
/// The activity feed has one source, which reports nothing at first.
class RootStage {
  RootStage(this._tester, {List<Override> overrides = const []})
    : _overrides = overrides {
    addTearDown(_frame.dispose);
    addTearDown(_bottomHeight.dispose);
  }

  final WidgetTester _tester;
  final List<Override> _overrides;
  final _parts = Pressables();
  final _session = GlobalKey<NavigatorState>();
  final _frame = ValueNotifier<String?>(null);
  final _bottomHeight = ValueNotifier<double>(0);
  final _reports = testValue(const <ActivityItem>[]);

  late final container = testContainer(
    settings: const AppSettings(),
    overrides: [
      effectsQueueProvider.overrideWith(() => _HeardQueue(this)),
      activitySourcesProvider.overrideWithValue([
        Provider((ref) => ref.watch(_reports)),
      ]),
      ..._overrides,
    ],
  );

  /// What was pressed, opened, answered and acknowledged, in order:
  /// 'pause: tap', 'north opens album 1', 'confirmed Delete?', 'done: album 1'.
  List<String> get heard => _parts.reports;

  /// What was opened, with the name of the frame that opened it, in order.
  final opened = <({String frame, Destination destination})>[];

  /// The ids that were acknowledged, in order.
  final acknowledged = <int>[];

  /// Runs while a destination is being opened.
  void Function(Destination destination)? whileOpening;

  /// Makes [items] what the source of the activity feed reports now.
  void report(List<ActivityItem> items) =>
      container.read(_reports.notifier).set(items);

  /// What the frame says that it takes of the bottom of the window.
  set bottomHeight(double height) => _bottomHeight.value = height;

  /// Another name is another frame, which takes the place of the one before.
  set frame(String? name) => _frame.value = name;

  /// The panel area of the frame.
  PanelArea get area =>
      _tester.state<PanelFrameState>(find.byType(PanelFrame)).area;

  Future<void> show() async {
    setWindow(_tester, compactWindow);
    await _tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: osmlApp(
          .dark,
          AppRoot(
            child: Navigator(
              key: _session,
              onGenerateRoute: (settings) => PageRouteBuilder<void>(
                settings: settings,
                pageBuilder: (_, _, _) => ValueListenableBuilder(
                  valueListenable: _frame,
                  builder: (_, name, _) =>
                      name == null ? const SizedBox.expand() : _frameOf(name),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await settle();
  }

  Widget _frameOf(String name) => PanelFrame(
    key: ValueKey(name),
    heights: compactBar,
    page: BellReader(child: _parts('page', hasMenu: false)),
    bar: ValueListenableBuilder(
      valueListenable: _bottomHeight,
      builder: (context, height, bar) => FrameRegistration(
        opener: _Opener(this, name),
        area: PageFrameScope.panelAreaOf(context),
        bottomHeight: height,
        child: bar!,
      ),
      child: Row(
        children: [
          for (final button in ['pause', 'skip'])
            _parts(button, hasMenu: false, drawing: const Size.square(48)),
        ],
      ),
    ),
  );

  /// Draws until nothing changes any more.
  Future<void> settle() => _tester.pumpAndSettle();

  EffectsCommands get effects => container.read(effectsCommandsProvider);

  /// What is still in the effects queue, oldest first.
  List<String> get waiting => [
    for (final queued in container.read(effectsQueueProvider))
      _nameOf(queued.effect),
  ];

  /// The first line of the toast on screen, null when there is none.
  String? get toast =>
      _tester.widgetList<Toast>(find.byType(Toast)).singleOrNull?.title;

  PromptCommands get prompts => container.read(promptCommandsProvider);

  ConfirmPrompt? get activePrompt => container.read(activePromptProvider);

  /// A prompt that is called [title] and notes its answer.
  ConfirmPrompt prompt(String title, {VoidCallback? whenConfirmed}) =>
      ConfirmPrompt(
        title: title,
        body: 'It is gone for good.',
        confirmLabel: 'Go on',
        onConfirm: () {
          heard.add('confirmed $title');
          whenConfirmed?.call();
        },
        onCancel: () => heard.add('cancelled $title'),
      );

  /// The title of the question on screen, null when there is none.
  String? get question =>
      find.byType(Dialog).evaluate().isEmpty ? null : spokenOnOpening();

  /// Opens a panel from the page, which it covers.
  Future<void> openPanel() {
    unawaited(
      showPanel<void>(
        _tester.element(named('page')),
        place: .centred,
        builder: (_) =>
            _parts('panel', hasMenu: false, drawing: const Size.square(200)),
      ),
    );
    return settle();
  }

  /// Opens a page on the navigator of the session, in the place of the frame.
  Future<void> openSessionPage() {
    unawaited(
      _session.currentState!.push(
        PageRouteBuilder<void>(
          pageBuilder: (_, _, _) => _parts('session page', hasMenu: false),
        ),
      ),
    );
    return settle();
  }

  /// Opens a sheet on the navigator of the session, over the whole frame. It
  /// has the pressable 'sheet' in its middle.
  Future<void> openSessionSheet() {
    unawaited(
      _session.currentState!.push(
        PanelRoute<void>(
          area: PanelArea(),
          builder: (_) =>
              _parts('sheet', hasMenu: false, drawing: const Size.square(200)),
        ),
      ),
    );
    return settle();
  }

  /// Whether a press on the middle of [name] would reach it.
  bool canPress(String name) => named(name).hitTestable().evaluate().isNotEmpty;

  Future<void> press(String name) async {
    await _tester.tap(named(name));
    await settle();
  }
}

/// Shows [child], and listens to the notifications as a bell there would.
class BellReader extends ConsumerWidget {
  const BellReader({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(notificationsStateProvider);
    return child;
  }
}

String _nameOf(Effect effect) => switch (effect) {
  ToastEffect(:final toast) => 'toast ${toast.message}',
  DestinationEffect(:final destination) => _nameOfPlace(destination),
};

String _nameOfPlace(Destination destination) => switch (destination) {
  OpenAlbum(:final album) => 'album ${album.albumId}',
  OpenExternalLink() => 'link',
  _ => throw ArgumentError.value(destination),
};

/// Notes what it opens. Only an external link leaves the screen as it is.
class _Opener implements DestinationOpener {
  _Opener(this._stage, this._frame);

  final RootStage _stage;
  final String _frame;

  @override
  bool takesPlaceOfScreen(Destination destination) =>
      destination is! OpenExternalLink;

  @override
  void open(Destination destination) {
    _stage.opened.add((frame: _frame, destination: destination));
    _stage.heard.add('$_frame opens ${_nameOfPlace(destination)}');
    _stage.whileOpening?.call(destination);
  }
}

/// The queue of the app, which also notes each acknowledgement.
class _HeardQueue extends EffectsQueue {
  _HeardQueue(this._stage);

  final RootStage _stage;

  @override
  bool acknowledge(int id) {
    final effect = state.where((queued) => queued.id == id).firstOrNull?.effect;
    _stage.acknowledged.add(id);
    _stage.heard.add('done: ${effect == null ? 'nothing' : _nameOf(effect)}');
    return super.acknowledge(id);
  }
}
