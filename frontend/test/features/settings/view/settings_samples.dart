import 'package:frontend/features/settings/settings_viewmodel.dart';

import 'settings_page_stage.dart';

const _on = SwitchControl(isOn: true);
const _link = LinkControl();

SettingsRowState _manage(String id) =>
    settingsRow(id, _link, title: 'Manage downloads');

/// The page of the approved pictures, whose texts are shorter on a phone. It
/// has none of the rows that are not built, and About at the end.
SettingsState approvedSettings({required bool isWide, String searched = ''}) {
  String text({required String wide, required String phone}) =>
      isWide ? wide : phone;

  final quality = settingsRow(
    'downloadQuality',
    ChoiceControl(labels: const ['Original', '192 kbps'], chosenIndex: 1),
    title: 'Download quality',
    subtitle: text(wide: 'for new downloads only', phone: 'new downloads only'),
  );
  final notify = settingsRow(
    'notify',
    _on,
    title: 'Notify about changes',
    subtitle: text(
      wide: 'A banner when a downloaded track changes',
      phone: 'When a downloaded track changes',
    ),
  );
  if (searched == 'download') {
    return settingsState({
      SettingsSection.downloads: [quality, notify],
    }, searchText: searched);
  }
  if (searched != '') return settingsState(const {}, searchText: searched);

  return settingsState({
    SettingsSection.playback: [
      settingsRow(
        'streamQuality',
        ChoiceControl(
          labels: const ['Original (FLAC)', '192 kbps'],
          chosenIndex: 0,
        ),
        title: 'Stream quality',
        subtitle: isWide ? 'this device' : null,
      ),
    ],
    SettingsSection.downloads: [
      quality,
      notify,
      settingsRow(
        'size',
        ValueControl(
          value: '352 MB of 32 GB',
          share: 0.011,
          link: _manage('manage'),
        ),
        title: 'On this device',
        subtitle: '70 tracks downloaded at 192 kbps',
      ),
    ],
    SettingsSection.home: [
      settingsRow(
        'rediscover',
        _on,
        title: text(wide: 'Show Rediscover', phone: 'Rediscover'),
        subtitle: text(
          wide: 'Albums you have not played for a while',
          phone: 'Albums not played for a while',
        ),
      ),
      settingsRow(
        'moreFromArtists',
        _on,
        title: text(
          wide: 'Show More from your artists',
          phone: 'More from your artists',
        ),
        subtitle: text(
          wide: 'More music by the artists you play most',
          phone: 'More by artists you play most',
        ),
      ),
    ],
    ..._secondColumn(text),
  });
}

Map<SettingsSection, List<SettingsRowState>> _secondColumn(
  String Function({required String wide, required String phone}) text,
) => {
  SettingsSection.appearance: [
    settingsRow(
      'coverStyle',
      ChoiceControl(
        labels: const ['Pictures', 'ASCII, own colours'],
        chosenIndex: 1,
      ),
      title: 'Cover style',
    ),
    settingsRow(
      'reduceMotion',
      const SwitchControl(isOn: false),
      title: 'Reduce motion',
      subtitle: text(
        wide: 'Stops the drift and the moving bars',
        phone: 'Stops drift and moving bars',
      ),
    ),
  ],
  SettingsSection.syncAndStorage: [
    settingsRow(
      'sync',
      const LinkControl(label: 'Details'),
      title: 'History sync',
      subtitle: 'Up to date',
    ),
    settingsRow(
      'notifications',
      _link,
      title: 'Notifications',
      subtitle: '3 need your attention',
    ),
  ],
  SettingsSection.libraryTools: [
    settingsRow(
      'conversions',
      _link,
      title: 'Conversions',
      subtitle: 'Convert tracks to another format',
    ),
    settingsRow(
      'manageLibrary',
      _link,
      title: 'Manage library',
      subtitle: text(
        wide: 'Select tracks and delete them from the server',
        phone: 'Delete tracks from the server',
      ),
    ),
    settingsRow(
      'duplicates',
      _link,
      title: 'Possible duplicates',
      subtitle: '2 pairs to review',
    ),
  ],
  SettingsSection.about: [
    settingsRow(
      'licences',
      _link,
      title: 'Licences and terms',
      subtitle: 'What this app is built on',
    ),
  ],
};

const _locked = 'The owner of the server has turned this off.';

/// One row of each kind in each of its states, a few kinds at a time.
final rowKinds = <String, Map<SettingsSection, List<SettingsRowState>>>{
  'switches': {
    SettingsSection.playback: [
      settingsRow('on', _on, title: 'Turned on'),
      settingsRow(
        'off',
        const SwitchControl(isOn: false),
        title: 'Turned off',
        subtitle: 'With what it does below',
      ),
      settingsRow(
        'unknown',
        const SwitchControl(isOn: null),
        title: 'Not read',
      ),
    ],
    SettingsSection.appearance: [
      settingsRow(
        'locked on',
        const SwitchControl(isOn: true, lockedReason: _locked),
        title: 'Locked, on',
      ),
      settingsRow(
        'locked off',
        const SwitchControl(isOn: false, lockedReason: _locked),
        title: 'Locked, off',
        subtitle: 'With what it does below',
      ),
      settingsRow(
        'locked unknown',
        const SwitchControl(isOn: null, lockedReason: _locked),
        title: 'Locked, not read',
      ),
    ],
  },
  'marked_switches': {
    SettingsSection.appearance: [
      settingsRow(
        'marked',
        const SwitchControl(isOn: true, standsOut: true),
        title: 'Marked',
        compactSubtitle: 'Short words',
        subtitle: 'Longer words for a wide page',
      ),
      settingsRow('beside marked', _on, title: 'Turned on'),
      settingsRow(
        'marked and locked',
        const SwitchControl(isOn: true, standsOut: true, lockedReason: _locked),
        title: 'Marked, locked',
        subtitle: 'With what it does below',
      ),
      settingsRow('after marked', _link, title: 'Link'),
    ],
  },
  'choices': {
    SettingsSection.playback: [
      settingsRow('chosen', _choice(1), title: 'Chosen'),
      settingsRow(
        'explained',
        _choice(0),
        title: 'Chosen',
        subtitle: 'for new downloads only',
      ),
      settingsRow('unknown', _choice(null), title: 'Not read'),
    ],
    SettingsSection.appearance: [
      settingsRow('locked', _choice(1, _locked), title: 'Locked'),
      settingsRow(
        'locked unknown',
        _choice(null, _locked),
        title: 'Locked, not read',
      ),
    ],
  },
  'links_and_actions': {
    SettingsSection.playback: [
      settingsRow('link', _link, title: 'Link'),
      settingsRow(
        'explained link',
        _link,
        title: 'Link',
        subtitle: 'To a page with more',
      ),
      settingsRow(
        'named link',
        const LinkControl(label: 'Details'),
        title: 'Link with a label',
        subtitle: 'Up to date',
      ),
    ],
    SettingsSection.appearance: [
      settingsRow(
        'value',
        const ActionControl(value: 'music.example.net'),
        title: 'Server',
      ),
      settingsRow(
        'running value',
        const ActionControl(value: 'music.example.net', isRunning: true),
        title: 'Server, running',
      ),
      settingsRow('action', const ActionControl(), title: 'Clear covers'),
      settingsRow(
        'running action',
        const ActionControl(isRunning: true),
        title: 'Clearing covers',
        subtitle: 'They are loaded again when they are shown',
      ),
    ],
  },
  'actions_with_a_label': {
    SettingsSection.playback: [
      settingsRow(
        'labelled',
        const ActionControl(label: 'Clear', value: '48 MB'),
        title: 'Cover cache',
        subtitle: 'Downloaded covers stay',
      ),
      settingsRow(
        'labelled running',
        const ActionControl(label: 'Clear', value: '48 MB', isRunning: true),
        title: 'Cover cache, running',
      ),
      settingsRow(
        'labelled failed',
        const ActionControl(
          label: 'Clear',
          value: '48 MB',
          failure: "Couldn't clear the cover cache.",
        ),
        title: 'Cover cache, failed',
      ),
    ],
    SettingsSection.appearance: [
      settingsRow(
        'labelled locked',
        const ActionControl(label: 'Sync now', lockedReason: _locked),
        title: 'Locked',
      ),
      settingsRow(
        'locked action',
        const ActionControl(lockedReason: _locked),
        title: 'Clear covers',
      ),
      settingsRow(
        'failed action',
        const ActionControl(failure: "Couldn't clear the cover cache."),
        title: 'Clear covers',
      ),
    ],
  },
  'values': {
    SettingsSection.playback: [
      settingsRow(
        'value',
        const ValueControl(value: '1.0.0'),
        title: 'Version',
      ),
      settingsRow(
        'unknown',
        const ValueControl(value: null),
        title: 'Not read',
      ),
      settingsRow(
        'unknown share',
        const ValueControl(value: '352 MB'),
        title: 'Share not read',
        subtitle: '70 tracks downloaded at 192 kbps',
      ),
    ],
    SettingsSection.appearance: [
      settingsRow(
        'none',
        const ValueControl(value: '0 MB of 32 GB', share: 0),
        title: 'Nothing used',
      ),
      settingsRow(
        'some',
        const ValueControl(value: '12 GB of 32 GB', share: 0.375),
        title: 'Partly used',
        subtitle: '4,210 tracks downloaded',
      ),
      settingsRow(
        'all',
        const ValueControl(value: '32 GB of 32 GB', share: 1),
        title: 'All used',
      ),
    ],
  },
  'values_with_a_link': {
    SettingsSection.downloads: [
      settingsRow(
        'with a total',
        ValueControl(
          value: '352 MB of 32 GB',
          share: 0.011,
          link: _manage('manage'),
        ),
        title: 'On this device',
        subtitle: '70 tracks downloaded at 192 kbps',
      ),
    ],
    SettingsSection.home: [
      settingsRow(
        'without a total',
        ValueControl(value: '352 MB', link: _manage('manage without a total')),
        title: 'On this device',
        subtitle: '70 tracks downloaded at 192 kbps',
      ),
    ],
    SettingsSection.appearance: [
      settingsRow(
        'without a size',
        ValueControl(value: null, link: _manage('manage without a size')),
        title: 'On this device',
        subtitle: '70 tracks downloaded',
      ),
    ],
    SettingsSection.syncAndStorage: [_manage('alone')],
  },
};

ChoiceControl _choice(int? index, [String? lockedReason]) => ChoiceControl(
  labels: const ['Original (FLAC)', '192 kbps'],
  chosenIndex: index,
  lockedReason: lockedReason,
);
