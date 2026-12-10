import '../../app/app_state.dart';
import '../../models/channel_layout_model.dart';
import 'server_admin_dialog.dart';

/// One app tab as the Apps page of Server Admin shows it: whether it is on,
/// and how to turn it on or off for the whole server.
///
/// Every app keeps its own on/off setting on the backend, with its own rules
/// for who may change it. This only describes that setting, so the Apps page
/// can list every app without knowing any of them.
class ServerAppSwitch {
  /// A [ServerAppIds] id. The title and icon come from it.
  final String appId;

  /// One line on what the app is for.
  final String description;

  final bool enabled;

  /// Why the tab stays hidden even though the app is on, or null. Shown in
  /// place of "On".
  final String? hiddenReason;

  /// Saves the new state on the server. Throws when the server refuses.
  final Future<void> Function(bool enabled) setEnabled;

  /// The Server Admin page with the rest of this app's settings, if any.
  final ServerAdminPage? settingsPage;

  const ServerAppSwitch({
    required this.appId,
    required this.description,
    required this.enabled,
    required this.setEnabled,
    this.hiddenReason,
    this.settingsPage,
  });
}

/// The app tabs this account may turn on or off on the selected server, in
/// the order the Apps page lists them.
///
/// To add an app tab: give it an id in [ServerAppIds] and an icon in
/// `serverAppIcon`, then add an entry here that reads and writes the app's
/// own "enabled" setting. Leave the entry out when the account may not manage
/// the app or the server is too old to have it.
List<ServerAppSwitch> serverAppSwitchesFor(AppState appState) {
  final calendar = appState.selectedServerCalendar;
  final files = appState.selectedServerFileLibrary;
  final dj = appState.dj;
  final tts = appState.tts;
  final agents = appState.agents;
<<<<<<< HEAD
  final watch = appState.watch;
=======
>>>>>>> 32b5ba0037e740b4825439ef129bcb121a23a18c
  return [
    if (calendar.canManage)
      ServerAppSwitch(
        appId: ServerAppIds.calendar,
        description: 'A shared calendar for events and plans.',
        enabled: calendar.enabled,
        setEnabled: (value) =>
            appState.updateSelectedCalendarSettings({'enabled': value}),
        settingsPage: ServerAdminPage.calendar,
      ),
    if (files.canManage)
      ServerAppSwitch(
        appId: ServerAppIds.files,
        description: 'A shared folder of files that everyone can reach.',
        enabled: files.enabled,
        setEnabled: (value) =>
            appState.updateSelectedFileLibrarySettings({'enabled': value}),
        settingsPage: ServerAdminPage.storage,
      ),
    if (dj.info.canManage)
      ServerAppSwitch(
        appId: ServerAppIds.dj,
        description: 'A listening room where everyone hears the same music.',
        enabled: dj.info.enabled,
        setEnabled: (value) => dj.updateSettings({'enabled': value}),
        settingsPage: ServerAdminPage.dj,
      ),
    if (tts.info.canManage)
      ServerAppSwitch(
        appId: ServerAppIds.voices,
        description:
            'Members make custom voices to have their messages read in.',
        enabled: tts.info.custom.enabled,
        hiddenReason: !tts.info.enabled
            ? 'On, but hidden while TTS is off'
            : !tts.info.voiceChoice
            ? 'On, but hidden while members cannot pick a voice'
            : null,
        setEnabled: (value) => tts.updateCustomSettings({'enabled': value}),
        settingsPage: ServerAdminPage.tts,
      ),
    if (agents.overview.canManage)
      ServerAppSwitch(
        appId: ServerAppIds.agents,
        description: 'Invite AI agents and talk to them in their own rooms.',
        enabled: agents.overview.enabled,
        setEnabled: (value) => agents.updateSettings(enabled: value),
      ),
<<<<<<< HEAD
    if (watch.info.canManage)
      ServerAppSwitch(
        appId: ServerAppIds.watch,
        description: 'Watch YouTube videos together, in sync.',
        enabled: watch.info.enabled,
        setEnabled: (value) => watch.updateSettings({'enabled': value}),
        settingsPage: ServerAdminPage.watch,
      ),
=======
>>>>>>> 32b5ba0037e740b4825439ef129bcb121a23a18c
  ];
}

/// Asks the server again for every app's settings, so the Apps page shows
/// what is true now and not what this client last heard.
Future<void> refreshServerAppSwitches(AppState appState) async {
  await Future.wait(
    [
      appState.refreshSelectedServerCalendar(),
      appState.refreshSelectedServerFileLibrary(),
      appState.dj.refreshInfo(),
      appState.tts.refresh(),
      appState.agents.refresh(),
<<<<<<< HEAD
      appState.watch.refreshInfo(),
=======
>>>>>>> 32b5ba0037e740b4825439ef129bcb121a23a18c
    ].map((future) => future.catchError((Object _) {})),
  );
}
