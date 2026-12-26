import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/features/downloads/downloads.dart';
import 'package:frontend/features/downloads/downloads_viewmodel.dart';
import 'package:frontend/models/app/confirm_prompt.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/effects_queue.dart';
import 'package:frontend/models/app/toast_message.dart';
import 'package:frontend/services/activity/activity_feed.dart';
import 'package:frontend/services/activity/playback_problem_toasts.dart';
import 'package:frontend/services/allowed_motion.dart';
import 'package:frontend/services/settings_service.dart';
import 'package:frontend/ui/common/confirm_prompt.dart';
import 'package:frontend/ui/design/motion.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/panel_area.dart';
import 'package:frontend/ui/design/panel_route.dart';
import 'package:frontend/ui/design/tokens.dart';
import 'package:frontend/ui/shell/shown_toast.dart';

/// Shows [child] and, over it, what a view model asks for from anywhere: it
/// opens the destinations and shows the toasts of the effects queue, and asks
/// the active prompt and for the quality of downloads. It belongs inside the
/// root navigator, around all that is the app.
///
/// All of these are in the [OsmlTheme] of the theme that is set, and so is what
/// they put on the root navigator. Another choice in the settings changes the
/// tokens in place: nothing below is built anew or loses its state. The icons
/// of the phone's status bar are light in the dark theme and dark in the light
/// one, except over a part that sets its own, as an old `AppBar` does.
///
/// An [OsmlMotion] says to [child] and to the toasts whether things may move,
/// as [allowedMotionProvider] does, and what they put on the root navigator has
/// it too. It changes in place as well.
///
/// While a [FrameRegistration] is below this, problems of the playback are told
/// in toasts, as [playbackProblemToastsProvider] does while it is watched, and
/// the activity feed hears of all that begins and ends, also what does so while
/// something covers the frame. The feed begins anew with the next frame.
///
/// The effects are taken in order, also those that came before this was in the
/// tree. Each is acknowledged once, when it is done, and only then is the next
/// one taken. A destination waits in the queue while no [FrameRegistration] is
/// below this; the toasts behind it are shown all the same.
///
/// Before a destination that takes the place of the screen all panels of the
/// frame are cancelled, and an open question is answered before the destination
/// opens. When a panel stays, the destination is acknowledged and not opened.
///
/// One toast is shown at a time: a new one takes the place of the one before,
/// also when both say the same. Its lower edge is 26 pixels above the
/// [FrameRegistration.bottomHeight], or above the safe area or the on-screen
/// keyboard where that is higher. It leaves 10 pixels between each side and the
/// safe area there, and is at most 754 pixels wide. On a wide layout it stands
/// 30 pixels above and 58 from the right side, over the list of a page with two
/// columns. It lies above all that is on the root navigator, also above a
/// question or a sheet that opens after it, but never over a menu, as
/// [ShownToast] has it. The Tab key reaches its button as if it were a part of
/// [child].
///
/// The active prompt is a route of the root navigator, in the
/// [FrameRegistration.area]. It closes when the prompt is no longer the active
/// one, whoever answered it. So is the question for a quality; one that takes
/// the place of another is drawn in the same panel.
class AppRoot extends ConsumerStatefulWidget {
  const AppRoot({super.key, required this.child});

  final Widget child;

  @override
  ConsumerState<AppRoot> createState() => _AppRootState();
}

/// A prompt that was put on the navigator, with its route.
typedef _Question = ({ConfirmPrompt prompt, ConfirmPromptRoute route});

class _AppRootState extends ConsumerState<AppRoot> {
  /// The frames below this, the one that came last at the end.
  final _frames = <_FrameRegistrationState>[];

  /// The toast on screen, in the overlay of the root navigator, which keeps
  /// what is not of a route on top of all routes.
  OverlayEntry? _toast;

  /// Around [AppRoot.child], and the parent of the toast's own focus.
  final _focus = FocusNode(
    debugLabel: 'app root',
    canRequestFocus: false,
    skipTraversal: true,
  );

  /// The last question that was put on the navigator.
  _Question? _question;

  /// The panel that asks for a quality, null once the question is answered.
  PanelRoute<void>? _qualityPanel;

  /// Open while there is a frame, so nobody hears of a problem after signing
  /// out.
  final _heldForFrame = <ProviderSubscription<void>>[];

  /// Below the [OsmlTheme], for what goes on the root navigator.
  final _themedKey = GlobalKey();

  FrameRegistration? get _frame => _frames.lastOrNull?.widget;

  /// For the panels that open while there is no frame.
  final _areaWithoutFrame = PanelArea();

  PanelArea get _area => _frame?.area ?? _areaWithoutFrame;

  /// Work on the navigator waits for a microtask, which never runs in the
  /// middle of a build. The effects and the questions have one each, so that
  /// what is asked for first is done first.
  @override
  void initState() {
    super.initState();
    ref
      ..listenManual(
        effectsQueueProvider,
        (_, _) => scheduleMicrotask(_takeEffect),
        fireImmediately: true,
      )
      ..listenManual(
        activePromptProvider,
        (_, _) => scheduleMicrotask(_updateQuestion),
        fireImmediately: true,
      )
      ..listenManual(
        downloadQualityPromptProvider,
        (_, _) => scheduleMicrotask(_updateQualityPanel),
        fireImmediately: true,
      );
  }

  void _addFrame(_FrameRegistrationState frame) {
    _frames.add(frame);
    _followFrames();
  }

  void _removeFrame(_FrameRegistrationState frame) {
    _frames.remove(frame);
    _followFrames();
  }

  /// The frames change while the tree is built, when this may not be marked.
  void _followFrames() => scheduleMicrotask(() {
    if (!mounted) return;
    _toast?.markNeedsBuild();
    if (_frame == null) {
      _letGo();
    } else if (_heldForFrame.isEmpty) {
      _heldForFrame
        ..add(ref.listenManual(playbackProblemToastsProvider, (_, _) {}))
        ..add(ref.listenManual(activityFeedProvider, (_, _) {}));
    }
    _takeEffect();
  });

  void _letGo() {
    if (_heldForFrame.isEmpty) return;
    for (final held in _heldForFrame) {
      held.close();
    }
    _heldForFrame.clear();
    // Else the next one who signs in reads what ended before.
    ref.invalidate(activityFeedProvider);
  }

  /// Takes one effect. Its acknowledgement changes the queue, which brings the
  /// next one in a microtask of its own.
  void _takeEffect() {
    if (!mounted) return;
    final next = _nextEffect();
    if (next == null) return;
    final QueuedEffect(:id, :effect) = next;
    // One that fails is not tried again and does not hold up the others.
    try {
      switch (effect) {
        case ToastEffect(:final toast):
          _showToast(id, toast);
        case DestinationEffect(:final destination):
          _open(destination, _frame!);
      }
    } finally {
      ref.read(effectsCommandsProvider).acknowledge(id);
    }
  }

  QueuedEffect? _nextEffect() => ref
      .read(effectsQueueProvider)
      .where((queued) => _frame != null || !_needsFrame(queued.effect))
      .firstOrNull;

  bool _needsFrame(Effect effect) => switch (effect) {
    ToastEffect() => false,
    DestinationEffect() => true,
  };

  void _open(Destination destination, FrameRegistration frame) {
    final opener = frame.opener;
    if (opener.takesPlaceOfScreen(destination) && !_closePanels(frame.area)) {
      return;
    }
    opener.open(destination);
  }

  /// Answers whether no panel has stayed. The route of a question gives its
  /// answer only after this, so it is given here.
  bool _closePanels(PanelArea area) {
    final asked = _openQuestion?.prompt;
    final areClosed = area.close();
    if (asked != null) ref.read(promptCommandsProvider).cancel(asked);
    ref.read(downloadQualityCommandsProvider).cancelQuality();
    return areClosed;
  }

  /// The question on screen, null also while it is closing.
  _Question? get _openQuestion =>
      _question?.route.isActive ?? false ? _question : null;

  /// Puts the active prompt on screen, in the place of the one before.
  void _updateQuestion() {
    if (!mounted) return;
    final prompt = ref.read(activePromptProvider);
    final open = _openQuestion;
    if (identical(prompt, open?.prompt)) return;
    open?.route.cancelNow();
    _question = null;
    if (prompt == null) return;

    final commands = ref.read(promptCommandsProvider);
    final route = ConfirmPromptRoute(
      area: _area,
      prompt: prompt,
      onConfirm: () => commands.confirm(prompt),
      onCancel: () => commands.cancel(prompt),
    )..takeThemesFrom(_themedKey.currentContext!);
    _question = (prompt: prompt, route: route);
    unawaited(Navigator.of(context, rootNavigator: true).push(route));
  }

  /// Has the panel on screen for as long as a quality is asked for.
  void _updateQualityPanel() {
    if (!mounted) return;
    final isAsked = ref.read(downloadQualityPromptProvider) != null;
    final open = _qualityPanel;
    if (isAsked == (open != null)) return;
    if (open != null) {
      _qualityPanel = null;
      if (open.isActive) open.cancelNow();
      return;
    }

    final commands = ref.read(downloadQualityCommandsProvider);
    final panel = _qualityPanel = PanelRoute<void>(
      area: _area,
      builder: (_) => const DownloadQualityDialog(),
    )..takeThemesFrom(_themedKey.currentContext!);
    unawaited(
      Navigator.of(context, rootNavigator: true).push(panel).then((_) {
        // Else the question was answered first, and another may be open.
        if (!identical(panel, _qualityPanel)) return;
        _qualityPanel = null;
        commands.cancelQuality();
      }),
    );
  }

  void _showToast(int id, ToastMessage message) {
    _removeToast();
    late final OverlayEntry toast;
    toast = OverlayEntry(
      builder: (_) => _Look(
        child: Focus(
          parentNode: _focus,
          canRequestFocus: false,
          skipTraversal: true,
          includeSemantics: false,
          child: ShownToast(
            id: id,
            message: message,
            area: _area,
            frameHeight: _frame?.bottomHeight ?? 0,
            // Its time runs until the next frame, also when another toast has
            // taken its place by then.
            onEnd: () {
              if (identical(_toast, toast)) _removeToast();
            },
          ),
        ),
      ),
    );
    _toast = toast;
    Navigator.of(context, rootNavigator: true).overlay!.insert(toast);
  }

  void _removeToast() {
    _toast
      ?..remove()
      ..dispose();
    _toast = null;
  }

  @override
  void dispose() {
    _removeToast();
    _focus.dispose();
    _areaWithoutFrame.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnnotatedRegion<SystemUiOverlayStyle>(
    // The name of each style is the colour of its icons.
    value: switch (_themeOf(ref)) {
      .dark => SystemUiOverlayStyle.light,
      .light => SystemUiOverlayStyle.dark,
    },
    child: _Look(
      child: Focus(
        key: _themedKey,
        focusNode: _focus,
        includeSemantics: false,
        child: widget.child,
      ),
    ),
  );
}

AppThemeChoice _themeOf(WidgetRef ref) => ref.watch(
  settingsProvider.select((settings) => settings.get(Setting.theme)),
);

/// The [OsmlTheme] and the [OsmlMotion] that the settings ask for, around
/// [child].
class _Look extends ConsumerWidget {
  const _Look({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) => OsmlTheme(
    tokens: switch (_themeOf(ref)) {
      .dark => OsmlTokens.dark,
      .light => OsmlTokens.light,
    },
    child: OsmlMotion(
      allowed: ref.watch(
        allowedMotionProvider.select((allowed) => allowed.animations),
      ),
      child: child,
    ),
  );
}

/// What opens the destinations for an [AppRoot].
abstract interface class DestinationOpener {
  /// Whether [destination] takes the place of what is on screen, as a page, a
  /// tab and the full player do. A sheet, a menu and an external link do not.
  bool takesPlaceOfScreen(Destination destination);

  void open(Destination destination);
}

/// Tells the [AppRoot] above it of the frame, for as long as this is in the
/// tree. When one frame takes the place of another, that of the new one counts.
class FrameRegistration extends StatefulWidget {
  const FrameRegistration({
    super.key,
    required this.opener,
    required this.area,
    this.bottomHeight = 0,
    required this.child,
  });

  final DestinationOpener opener;

  /// Where the panels of the frame are open.
  final PanelArea area;

  /// How much of the bottom of the window the frame takes, with the safe area.
  final double bottomHeight;

  final Widget child;

  @override
  State<FrameRegistration> createState() => _FrameRegistrationState();
}

class _FrameRegistrationState extends State<FrameRegistration> {
  late _AppRootState _root;

  @override
  void initState() {
    super.initState();
    _register();
  }

  @override
  void activate() {
    super.activate();
    _register();
  }

  void _register() =>
      _root = context.findAncestorStateOfType<_AppRootState>()!
        .._addFrame(this);

  @override
  void didUpdateWidget(FrameRegistration oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.bottomHeight != oldWidget.bottomHeight) _root._followFrames();
  }

  @override
  void deactivate() {
    _root._removeFrame(this);
    super.deactivate();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
