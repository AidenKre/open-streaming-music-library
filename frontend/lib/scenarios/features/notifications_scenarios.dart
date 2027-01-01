import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/features/notifications/notifications.dart';
import 'package:frontend/features/notifications/notifications_viewmodel.dart';
import 'package:frontend/models/activity/activity_item.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/scenarios/fakes/notifications_fakes.dart';
import 'package:frontend/scenarios/scenario.dart';
import 'package:frontend/ui/shell/app_root.dart';

/// The bell, the banners and the pop-up with their real view model over an
/// activity feed in memory.
///
/// - `notifications`: nothing, one and several notifications, a job with its
///   bar, a closed banner, the pop-up while an item ends in it, and 'Review'.
List<Scenario> notificationsScenarios() => const [
  Scenario(name: 'notifications', open: _notifications),
];

ScenarioScreen _notifications() => _Run().screen();

class _Run {
  final _reports = ScenarioReports();
  late WidgetRef _ref;

  static const _several = [scenarioOffline, scenarioConflicts, scenarioChanged];

  ScenarioScreen screen() => ScenarioScreen(
    home: const _Home(),
    overrides: [_reports.asOverride],
    opener: (_, ref) {
      _ref = ref;
      return const _Stays();
    },
    steps: [..._bannerSteps(), ..._popupSteps()],
  );

  List<ScenarioStep> _bannerSteps() => [
    const ScenarioStep(label: 'Quiet', action: 'open the app'),
    _shows('One', 'lose the server', const [scenarioOffline]),
    _shows('Several', 'get two more', _several),
    _shows('Job', 'start an upload', const [scenarioUpload]),
    _step(
      'Banner closed',
      'close the banner',
      (it) => it.dismissBanner(scenarioUpload.id),
    ),
  ];

  List<ScenarioStep> _popupSteps() => [
    ScenarioStep(
      label: 'Pop-up',
      action: 'press the bell',
      run: () async {
        _reports.put(_several);
        _commands.openPopup();
      },
    ),
    _shows('Over', 'reach the server again', [
      scenarioOffline.flagged(cleared: true, dismissedFromBanner: false),
      scenarioConflicts,
      scenarioChanged,
    ]),
    _step('Closed', 'close the pop-up', (it) => it.closePopup()),
    _step('Reopened', 'press the bell', (it) => it.openPopup()),
    _step(
      'Reviewed',
      'press Review',
      (it) => it.openItem(scenarioConflicts.id),
    ),
  ];

  NotificationsCommands get _commands =>
      _ref.read(notificationsCommandsProvider);

  ScenarioStep _shows(String label, String action, List<ActivityItem> items) =>
      ScenarioStep(
        label: label,
        action: action,
        run: () async => _reports.put(items),
      );

  ScenarioStep _step(
    String label,
    String action,
    void Function(NotificationsCommands commands) press,
  ) => ScenarioStep(
    label: label,
    action: action,
    run: () async => press(_commands),
  );
}

/// Where 'Review' leads is not part of this scenario: nothing opens.
class _Stays implements DestinationOpener {
  const _Stays();

  @override
  bool takesPlaceOfScreen(Destination destination) => false;

  @override
  void open(Destination destination) {}
}

/// The bell at the top, the banners at the bottom, and the pop-up when it is
/// asked for, as the frame of the app has them.
class _Home extends ConsumerStatefulWidget {
  const _Home();

  @override
  ConsumerState<_Home> createState() => _HomeState();
}

class _HomeState extends ConsumerState<_Home> {
  @override
  void initState() {
    super.initState();
    ref.listenManual(
      notificationsStateProvider.select((now) => now.isPopupOpen),
      (_, isOpen) {
        if (isOpen) openNotifications(context, ref);
      },
    );
  }

  @override
  Widget build(BuildContext context) => const SafeArea(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: EdgeInsets.only(right: 16),
          child: Align(alignment: Alignment.centerRight, child: BellSection()),
        ),
        Spacer(),
        BannerRegion(),
      ],
    ),
  );
}
