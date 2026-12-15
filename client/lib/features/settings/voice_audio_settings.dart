import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

import '../../app/app_state.dart';
import '../../app/theme.dart';
import '../../data/audio_preferences.dart';
import '../../data/noise_suppression_controller.dart';
import 'settings_shell.dart';

/// The line under the noise suppression choice in voice settings.
String noiseSuppressionModeDescription(
  YappaNoiseSuppressionMode mode, {
  required bool highAvailable,
  required bool checked,
}) {
  switch (mode) {
    case YappaNoiseSuppressionMode.off:
      return 'Your microphone is sent as it is.';
    case YappaNoiseSuppressionMode.standard:
      return 'Softens steady noise such as fans. Adds no delay, and is the '
          'best choice for singing or instruments.';
    case YappaNoiseSuppressionMode.high:
      if (checked && !highAvailable) {
        return 'High is not available on this device, so Standard is used '
            'instead.';
      }
      return 'Removes keyboards, fans, traffic, and other background noise '
          'so only your voice gets through. Adds 80 ms of delay. Steps '
          'down to Standard by itself while you sing along with the DJ.';
  }
}

/// App Settings > Voice & audio.
class VoiceAudioSettingsPage extends StatefulWidget {
  final AppState appState;
  final VoidCallback onChanged;

  /// Lists the audio devices. Tests replace it; the app asks WebRTC.
  final Future<List<MediaDeviceInfo>> Function()? loadDevices;

  const VoiceAudioSettingsPage({
    super.key,
    required this.appState,
    required this.onChanged,
    this.loadDevices,
  });

  @override
  State<VoiceAudioSettingsPage> createState() => _VoiceAudioSettingsPageState();
}

class _VoiceAudioSettingsPageState extends State<VoiceAudioSettingsPage> {
  bool _loadingDevices = true;
  List<MediaDeviceInfo> _inputDevices = const [];
  List<MediaDeviceInfo> _outputDevices = const [];
  bool _capturingBinding = false;
  bool _noiseSuppressionChecked = false;

  @override
  void initState() {
    super.initState();
    widget.appState.addListener(_onAppState);
    // The level meter on this page is the one place that follows every
    // microphone reading.
    widget.appState.micInputMeter.addListener(_onAppState);
    _initAudioTab();
    _checkNoiseSuppression();
  }

  void _onAppState() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    widget.appState.removeListener(_onAppState);
    widget.appState.micInputMeter.removeListener(_onAppState);
    super.dispose();
  }

  /// Loads the ML suppressor if the saved mode wants it, so the description
  /// can say whether High really is available on this device.
  Future<void> _checkNoiseSuppression() async {
    try {
      await YappaNoiseSuppressionController.apply();
    } catch (_) {}
    if (!mounted) return;
    setState(() => _noiseSuppressionChecked = true);
  }

  Future<void> _initAudioTab() async {
    await _loadDevices();

    try {
      await widget.appState.ensureMicInputPermission();
      await widget.appState.startMicInputCapture();
    } catch (_) {}
  }

  Future<void> _loadDevices() async {
    if (!mounted) return;
    setState(() {
      _loadingDevices = true;
    });

    try {
      await YappaAudioPreferences.load();
      final devices =
          await (widget.loadDevices ??
              navigator.mediaDevices.enumerateDevices)();
      final inputs = _uniqueDevices(
        devices.where((device) => device.kind == 'audioinput'),
      );
      final outputs = _uniqueDevices(
        devices.where((device) => device.kind == 'audiooutput'),
      );

      if (!mounted) return;
      setState(() {
        _inputDevices = inputs;
        _outputDevices = outputs;
        _loadingDevices = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _inputDevices = const [];
        _outputDevices = const [];
        _loadingDevices = false;
      });
    }
  }

  List<MediaDeviceInfo> _uniqueDevices(Iterable<MediaDeviceInfo> devices) {
    final seenIds = <String>{};
    return devices.where((device) {
      final id = device.deviceId.trim();
      return id.isNotEmpty && seenIds.add(id);
    }).toList();
  }

  String? _availableDeviceId(
    String? preferredId,
    List<MediaDeviceInfo> devices,
  ) {
    if (preferredId == null) {
      return null;
    }
    return devices.any((device) => device.deviceId == preferredId)
        ? preferredId
        : null;
  }

  /// For a control that is being dragged: save without redrawing the rest
  /// of the app on every step. [_dragEnded] does that once at the end.
  void _live(Future<void> Function() action) {
    action().then((_) {
      if (mounted) setState(() {});
    });
  }

  void _dragEnded() {
    if (!mounted) return;
    setState(() {});
    widget.onChanged();
  }

  Future<void> _run(Future<void> Function() action) async {
    await action();
    if (!mounted) return;
    setState(() {});
    widget.onChanged();
  }

  Future<void> _restartMicMonitor() async {
    try {
      await widget.appState.stopMicInputCapture();
    } catch (_) {}
    try {
      await widget.appState.startMicInputCapture();
    } catch (_) {}
  }

  String _deviceLabel(MediaDeviceInfo device, int index, String fallback) {
    final label = device.label.trim();
    if (label.isNotEmpty) return label;
    return '$fallback ${index + 1}';
  }

  String? _labelForPointerButtons(int buttons) {
    if ((buttons & kPrimaryMouseButton) != 0) {
      return 'Mouse 1';
    }
    if ((buttons & kSecondaryMouseButton) != 0) {
      return 'Mouse 2';
    }
    if ((buttons & kMiddleMouseButton) != 0) {
      return 'Mouse 3';
    }
    if ((buttons & kBackMouseButton) != 0) {
      return 'Mouse 4';
    }
    if ((buttons & kForwardMouseButton) != 0) {
      return 'Mouse 5';
    }
    return null;
  }

  String _labelForLogicalKey(LogicalKeyboardKey key) {
    final label = key.keyLabel.trim();
    if (label.isNotEmpty) return label;

    if (key == LogicalKeyboardKey.space) return 'Space';
    if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter) {
      return 'Enter';
    }
    if (key == LogicalKeyboardKey.escape) return 'Escape';
    if (key == LogicalKeyboardKey.tab) return 'Tab';
    if (key == LogicalKeyboardKey.backspace) return 'Backspace';
    if (key == LogicalKeyboardKey.shiftLeft) return 'Left Shift';
    if (key == LogicalKeyboardKey.shiftRight) return 'Right Shift';
    if (key == LogicalKeyboardKey.controlLeft) return 'Left Ctrl';
    if (key == LogicalKeyboardKey.controlRight) return 'Right Ctrl';
    if (key == LogicalKeyboardKey.altLeft) return 'Left Alt';
    if (key == LogicalKeyboardKey.altRight) return 'Right Alt';

    final debugName = key.debugName?.trim();
    if (debugName != null && debugName.isNotEmpty) {
      return debugName;
    }

    return 'Unknown Key';
  }

  Future<void> _capturePushToTalkKey() async {
    if (!mounted) return;

    setState(() {
      _capturingBinding = true;
    });

    final result = await showDialog<String>(
      context: context,
      barrierDismissible: true,
      useRootNavigator: false,
      builder: (keybindDialogContext) {
        final focusNode = FocusNode();

        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (focusNode.canRequestFocus) {
            focusNode.requestFocus();
          }
        });

        return Listener(
          behavior: HitTestBehavior.opaque,
          onPointerDown: (event) {
            final mouseLabel = _labelForPointerButtons(event.buttons);
            if (mouseLabel == null) return;
            Navigator.of(keybindDialogContext).pop(mouseLabel);
          },
          child: KeyboardListener(
            autofocus: true,
            focusNode: focusNode,
            onKeyEvent: (event) {
              if (event is! KeyDownEvent) return;
              final label = _labelForLogicalKey(event.logicalKey);
              Navigator.of(keybindDialogContext).pop(label);
            },
            child: AlertDialog(
              backgroundColor: NewChatColors.panel,
              title: const Text('Set Push to Talk Key'),
              content: const Text(
                'Press a keyboard key or mouse button to use for push to talk.',
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.of(keybindDialogContext).pop(),
                  child: const Text('Cancel'),
                ),
              ],
            ),
          ),
        );
      },
    );

    if (!mounted) return;

    setState(() {
      _capturingBinding = false;
    });

    if (result == null || result.trim().isEmpty) return;

    await _run(() async {
      await YappaAudioPreferences.setPushToTalkKeyLabel(result);
    });
  }

  Widget _deviceDropdown({
    required Key key,
    required String label,
    required IconData icon,
    required String defaultLabel,
    required String fallbackName,
    required String? preferredId,
    required List<MediaDeviceInfo> devices,
    required ValueChanged<String?> onChanged,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SettingsFieldLabel(label.toUpperCase()),
        const SizedBox(height: 8),
        DropdownButtonFormField<String?>(
          key: key,
          isExpanded: true,
          initialValue: _availableDeviceId(preferredId, devices),
          items: [
            DropdownMenuItem<String?>(value: null, child: Text(defaultLabel)),
            for (var index = 0; index < devices.length; index++)
              DropdownMenuItem<String?>(
                value: devices[index].deviceId,
                child: Text(
                  _deviceLabel(devices[index], index, fallbackName),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
          ],
          onChanged: _loadingDevices ? null : onChanged,
          decoration: InputDecoration(
            prefixIcon: Icon(icon, size: 20),
            isDense: true,
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final appState = widget.appState;
    final level = appState.micInputLevel.clamp(0.0, 1.0).toDouble();
    final peak = appState.micInputPeak.clamp(0.0, 1.0).toDouble();
    final threshold = appState.micInputThreshold.clamp(0.0, 0.95).toDouble();
    final automatic = YappaAudioPreferences.automaticSensitivity;
    final micOn = appState.micCaptureActive;
    final talking = micOn && appState.micVoiceDetected;
    final mode = YappaAudioPreferences.voiceInputMode;
    final ducking =
        YappaAudioPreferences.duckForVoice ||
        YappaAudioPreferences.duckForOwnVoice ||
        YappaAudioPreferences.duckForSpeech;
    final micError = appState.micInputError?.trim() ?? '';

    return ListView(
      children: [
        // -- Devices -------------------------------------------------------
        SettingsCard(
          title: 'Devices',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: _deviceDropdown(
                      key: const ValueKey('audio-input-device'),
                      label: 'Microphone',
                      icon: Icons.mic_rounded,
                      defaultLabel: 'System default microphone',
                      fallbackName: 'Microphone',
                      preferredId: YappaAudioPreferences.preferredInputDeviceId,
                      devices: _inputDevices,
                      onChanged: (value) => _run(() async {
                        await YappaAudioPreferences.setPreferredInputDeviceId(
                          value,
                        );
                        await _restartMicMonitor();
                      }),
                    ),
                  ),
                  const SizedBox(width: 18),
                  Expanded(
                    child: _deviceDropdown(
                      key: const ValueKey('audio-output-device'),
                      label: 'Speakers or headphones',
                      icon: Icons.headphones_rounded,
                      defaultLabel: 'System default output',
                      fallbackName: 'Output',
                      preferredId:
                          YappaAudioPreferences.preferredOutputDeviceId,
                      devices: _outputDevices,
                      onChanged: (value) => _run(() async {
                        await YappaAudioPreferences.setPreferredOutputDeviceId(
                          value,
                        );
                      }),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 18),
              _SliderSetting(
                sliderKey: const ValueKey('mic-volume'),
                label: 'Microphone volume',
                valueText: (value) => '${(value * 100).round()}%',
                value: YappaAudioPreferences.inputGain,
                min: YappaAudioPreferences.inputGainMin,
                max: YappaAudioPreferences.inputGainMax,
                onChanged: (value) => _live(() async {
                  await YappaAudioPreferences.setInputGain(value);
                  await YappaNoiseSuppressionController.applyInputGain();
                }),
                onChangeEnd: _dragEnded,
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),

        // -- Input mode ----------------------------------------------------
        SettingsCard(
          title: 'When your mic is on',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              IntrinsicHeight(
                key: const ValueKey('voice-input-mode'),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (final option in _inputModeOptions) ...[
                      if (option != _inputModeOptions.first)
                        const SizedBox(width: 10),
                      Expanded(
                        child: SettingsOptionTile(
                          key: ValueKey('voice-input-mode-${option.mode.name}'),
                          icon: option.icon,
                          title: option.title,
                          detail: option.detail,
                          selected: mode == option.mode,
                          onTap: () => _run(() async {
                            await YappaAudioPreferences.setVoiceInputMode(
                              option.mode,
                            );
                          }),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              if (mode == YappaVoiceInputMode.pushToTalk) ...[
                const SizedBox(height: 14),
                _SettingRow(
                  title: 'Push to talk key',
                  detail:
                      'Hold this key or mouse button while Yappa is focused.',
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        key: const ValueKey('push-to-talk-key'),
                        constraints: const BoxConstraints(minWidth: 84),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 9,
                        ),
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: NewChatColors.panelAlt,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: NewChatColors.outline),
                        ),
                        child: Text(
                          YappaAudioPreferences.pushToTalkKeyLabel,
                          style: const TextStyle(fontWeight: FontWeight.w800),
                        ),
                      ),
                      const SizedBox(width: 10),
                      OutlinedButton(
                        onPressed: _capturingBinding
                            ? null
                            : _capturePushToTalkKey,
                        child: Text(_capturingBinding ? 'Waiting…' : 'Change'),
                      ),
                    ],
                  ),
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 16),

        // -- Mic test and sensitivity -------------------------------------
        SettingsCard(
          title: 'Mic test',
          subtitle: !micOn
              ? 'Yappa can\'t hear your microphone right now.'
              : automatic
              ? 'Say something. The bar turns green when you are loud enough '
                    'to be heard.'
              : 'Say something, then drag the handle to just above your '
                    'background noise. Anything quieter is not sent.',
          headerTrailing: _MicStatusChip(micOn: micOn, talking: talking),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              MicLevelMeter(
                key: const ValueKey('mic-level-meter'),
                level: level,
                peak: peak,
                threshold: automatic
                    ? threshold
                    : YappaAudioPreferences.manualSensitivity,
                onThresholdChanged: automatic
                    ? null
                    : (value) => _live(
                        () => YappaAudioPreferences.setManualSensitivity(value),
                      ),
                onThresholdChangeEnd: _dragEnded,
              ),
              const SizedBox(height: 4),
              _MicScaleLabels(
                sensitivity: automatic
                    ? threshold
                    : YappaAudioPreferences.manualSensitivity,
                automatic: automatic,
              ),
              if (micError.isNotEmpty) ...[
                const SizedBox(height: 10),
                Text(
                  micError,
                  style: const TextStyle(color: Color(0xFFFFB4BF)),
                ),
              ],
              const SizedBox(height: 10),
              _SettingRow(
                title: 'Set sensitivity automatically',
                detail: automatic
                    ? 'Yappa works out how loud your room is and adjusts by '
                          'itself.'
                    : 'Off. You set it with the handle above '
                          '(${YappaAudioPreferences.describeSensitivity(YappaAudioPreferences.manualSensitivity)}).',
                trailing: Switch(
                  key: const ValueKey('mic-sensitivity-auto'),
                  value: automatic,
                  onChanged: (value) => _run(() async {
                    await YappaAudioPreferences.setAutomaticSensitivity(value);
                  }),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),

        // -- Voice processing ---------------------------------------------
        SettingsCard(
          title: 'Voice processing',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _SettingRow(
                title: 'Noise suppression',
                detailWidget: ValueListenableBuilder(
                  valueListenable: YappaNoiseSuppressionController.status,
                  builder: (context, status, _) => Text(
                    noiseSuppressionModeDescription(
                      YappaAudioPreferences.noiseSuppressionMode,
                      highAvailable: status.available,
                      checked: _noiseSuppressionChecked,
                    ),
                    key: const ValueKey('noise-suppression-description'),
                    style: _detailStyle,
                  ),
                ),
                trailing: SegmentedButton<YappaNoiseSuppressionMode>(
                  key: const ValueKey('noise-suppression-mode'),
                  showSelectedIcon: false,
                  style: const ButtonStyle(
                    visualDensity: VisualDensity.compact,
                  ),
                  segments: const [
                    ButtonSegment(
                      value: YappaNoiseSuppressionMode.off,
                      label: Text('Off'),
                    ),
                    ButtonSegment(
                      value: YappaNoiseSuppressionMode.standard,
                      label: Text('Standard'),
                    ),
                    ButtonSegment(
                      value: YappaNoiseSuppressionMode.high,
                      label: Text('High'),
                    ),
                  ],
                  selected: {YappaAudioPreferences.noiseSuppressionMode},
                  onSelectionChanged: (selection) => _run(() async {
                    await YappaAudioPreferences.setNoiseSuppressionMode(
                      selection.first,
                    );
                    await YappaNoiseSuppressionController.apply();
                    await _restartMicMonitor();
                  }),
                ),
              ),
              const _RowDivider(),
              _SettingRow(
                title: 'Echo cancellation',
                detail:
                    'Stops other people hearing themselves through your '
                    'speakers.',
                trailing: Switch(
                  key: const ValueKey('echo-cancellation'),
                  value: YappaAudioPreferences.echoCancellation,
                  onChanged: (value) => _run(() async {
                    await YappaAudioPreferences.setEchoCancellation(value);
                    await _restartMicMonitor();
                  }),
                ),
              ),
              const _RowDivider(),
              _SettingRow(
                title: 'Automatic gain control',
                detail:
                    'Keeps your voice at an even volume when you move or '
                    'get louder.',
                trailing: Switch(
                  key: const ValueKey('auto-gain-control'),
                  value: YappaAudioPreferences.autoGainControl,
                  onChanged: (value) => _run(() async {
                    await YappaAudioPreferences.setAutoGainControl(value);
                    await _restartMicMonitor();
                  }),
                ),
              ),
              const SizedBox(height: 10),
              Text(
                'Switching between Standard and High works during a call. '
                'Other changes here apply the next time you join.',
                style: TextStyle(color: NewChatColors.textMuted, fontSize: 12),
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),

        // -- Music ---------------------------------------------------------
        SettingsCard(
          title: 'Music in voice',
          subtitle: 'How DJ music behaves on this device. Only you hear it.',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _SettingRow(
                title: 'Turn music down when someone talks',
                detail: 'Brings it back when they stop.',
                trailing: Switch(
                  key: const ValueKey('duck-for-voice'),
                  value: YappaAudioPreferences.duckForVoice,
                  onChanged: (value) => _run(() async {
                    await YappaAudioPreferences.setDuckForVoice(value);
                  }),
                ),
              ),
              const _RowDivider(),
              _SettingRow(
                title: 'Turn music down when I talk',
                detail: 'For when you can\'t talk and listen at once.',
                trailing: Switch(
                  key: const ValueKey('duck-for-own-voice'),
                  value: YappaAudioPreferences.duckForOwnVoice,
                  onChanged: (value) => _run(() async {
                    await YappaAudioPreferences.setDuckForOwnVoice(value);
                  }),
                ),
              ),
              const _RowDivider(),
              _SettingRow(
                title: 'Turn music down for text to speech',
                detail: 'So typed messages read aloud are easy to hear.',
                trailing: Switch(
                  key: const ValueKey('duck-for-speech'),
                  value: YappaAudioPreferences.duckForSpeech,
                  onChanged: (value) => _run(() async {
                    await YappaAudioPreferences.setDuckForSpeech(value);
                  }),
                ),
              ),
              if (ducking) ...[
                const SizedBox(height: 8),
                _SliderSetting(
                  sliderKey: const ValueKey('duck-level'),
                  label: 'Music volume while turned down',
                  hint: 'Used for voices and for text to speech.',
                  valueText: (value) => '${(value * 100).round()}%',
                  value: YappaAudioPreferences.duckLevel,
                  min: YappaAudioPreferences.duckLevelMin,
                  max: YappaAudioPreferences.duckLevelMax,
                  onChanged: (value) => _live(
                    () => YappaAudioPreferences.setDuckLevel(
                      (value * 100).round() / 100,
                    ),
                  ),
                  onChangeEnd: _dragEnded,
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 16),

        // -- Troubleshooting ----------------------------------------------
        Material(
          color: NewChatColors.surface,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20),
            side: BorderSide(color: NewChatColors.outline),
          ),
          clipBehavior: Clip.antiAlias,
          child: ExpansionTile(
            key: const ValueKey('call-connection'),
            shape: const Border(),
            collapsedShape: const Border(),
            tilePadding: const EdgeInsets.symmetric(horizontal: 18),
            childrenPadding: const EdgeInsets.fromLTRB(18, 0, 18, 16),
            expandedAlignment: Alignment.centerLeft,
            title: const Text(
              'Call connection',
              style: TextStyle(fontWeight: FontWeight.w800, fontSize: 15),
            ),
            subtitle: Text(
              'Helpful when something sounds wrong during a call.',
              style: TextStyle(color: NewChatColors.textMuted, fontSize: 12),
            ),
            children: [
              Wrap(
                spacing: 10,
                runSpacing: 10,
                children: [
                  SettingsStatusPill(
                    label: appState.voiceTransportInitialized
                        ? 'Transport ready'
                        : 'Not initialized',
                    active: appState.voiceTransportInitialized,
                  ),
                  SettingsStatusPill(
                    label: appState.voiceTransportJoined
                        ? 'Joined voice'
                        : 'Not in voice',
                    active: appState.voiceTransportJoined,
                  ),
                  SettingsStatusPill(
                    label: appState.voiceTransportMicrophoneReady
                        ? 'Mic ready'
                        : 'Mic not ready',
                    active: appState.voiceTransportMicrophoneReady,
                  ),
                  SettingsStatusPill(
                    label: appState.voiceTransportRemoteAudioAttached
                        ? 'Remote audio attached'
                        : 'No remote audio',
                    active: appState.voiceTransportRemoteAudioAttached,
                  ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }
}

TextStyle get _detailStyle =>
    TextStyle(color: NewChatColors.textMuted, fontSize: 12.5, height: 1.35);

class _InputModeOption {
  final YappaVoiceInputMode mode;
  final IconData icon;
  final String title;
  final String detail;

  const _InputModeOption(this.mode, this.icon, this.title, this.detail);
}

const _inputModeOptions = [
  _InputModeOption(
    YappaVoiceInputMode.voiceActivityDetection,
    Icons.graphic_eq_rounded,
    'When I talk',
    'Opens by itself when you speak.',
  ),
  _InputModeOption(
    YappaVoiceInputMode.pushToTalk,
    Icons.keyboard_rounded,
    'Push to talk',
    'Only while you hold a key.',
  ),
  _InputModeOption(
    YappaVoiceInputMode.alwaysOn,
    Icons.mic_rounded,
    'Always on',
    'Sends everything, all the time.',
  ),
];

/// A selectable tile for a small set of choices: icon, title and one line.
class SettingsOptionTile extends StatelessWidget {
  final IconData? icon;
  final String title;
  final String detail;
  final bool selected;
  final VoidCallback? onTap;

  /// Shown instead of the radio mark, such as a lock on an unavailable tile.
  final IconData? disabledIcon;

  const SettingsOptionTile({
    super.key,
    this.icon,
    required this.title,
    required this.detail,
    required this.selected,
    required this.onTap,
    this.disabledIcon,
  });

  @override
  Widget build(BuildContext context) {
    final enabled = onTap != null;
    final foreground = !enabled
        ? NewChatColors.textMuted.withValues(alpha: 0.55)
        : selected
        ? NewChatColors.foreground
        : NewChatColors.textMuted;
    return Semantics(
      button: true,
      selected: selected,
      enabled: enabled,
      child: Material(
        color: selected
            ? NewChatColors.accent.withValues(alpha: 0.28)
            : NewChatColors.panelAlt,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(
            color: selected ? NewChatColors.accentGlow : NewChatColors.outline,
            width: selected ? 1.5 : 1,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          mouseCursor: enabled
              ? SystemMouseCursors.click
              : SystemMouseCursors.basic,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 11, 12, 11),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (icon != null) ...[
                  Icon(icon, size: 20, color: foreground),
                  const SizedBox(width: 10),
                ],
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontWeight: FontWeight.w800,
                          fontSize: 14,
                          color: enabled
                              ? NewChatColors.foreground
                              : foreground,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        detail,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: foreground,
                          fontSize: 12,
                          height: 1.3,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Icon(
                  !enabled && disabledIcon != null
                      ? disabledIcon
                      : selected
                      ? Icons.radio_button_checked_rounded
                      : Icons.radio_button_off_rounded,
                  size: 18,
                  color: selected ? NewChatColors.accentGlow : foreground,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// One setting: a name and a line about it on the left, its control on the
/// right.
class _SettingRow extends StatelessWidget {
  final String title;
  final String? detail;
  final Widget? detailWidget;
  final Widget trailing;

  const _SettingRow({
    required this.title,
    this.detail,
    this.detailWidget,
    required this.trailing,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: const TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 14,
                  ),
                ),
                if (detailWidget != null || detail != null) ...[
                  const SizedBox(height: 3),
                  detailWidget ?? Text(detail!, style: _detailStyle),
                ],
              ],
            ),
          ),
          const SizedBox(width: 18),
          trailing,
        ],
      ),
    );
  }
}

class _RowDivider extends StatelessWidget {
  const _RowDivider();

  @override
  Widget build(BuildContext context) => Divider(
    height: 13,
    thickness: 1,
    color: NewChatColors.outline.withValues(alpha: 0.6),
  );
}

/// A slider with its name and current value on the line above it. While
/// it is dragged it shows the dragged value at once, without waiting for
/// the setting to be saved.
class _SliderSetting extends StatefulWidget {
  final Key sliderKey;
  final String label;
  final String? hint;
  final String Function(double value) valueText;
  final double value;
  final double min;
  final double max;
  final ValueChanged<double> onChanged;
  final VoidCallback onChangeEnd;

  const _SliderSetting({
    required this.sliderKey,
    required this.label,
    this.hint,
    required this.valueText,
    required this.value,
    required this.min,
    required this.max,
    required this.onChanged,
    required this.onChangeEnd,
  });

  @override
  State<_SliderSetting> createState() => _SliderSettingState();
}

class _SliderSettingState extends State<_SliderSetting> {
  double? _dragValue;

  @override
  Widget build(BuildContext context) {
    final value = (_dragValue ?? widget.value)
        .clamp(widget.min, widget.max)
        .toDouble();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                widget.label,
                style: const TextStyle(
                  fontWeight: FontWeight.w700,
                  fontSize: 14,
                ),
              ),
            ),
            Text(
              widget.valueText(value),
              style: TextStyle(
                color: NewChatColors.textMuted,
                fontWeight: FontWeight.w700,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ],
        ),
        if (widget.hint != null) ...[
          const SizedBox(height: 3),
          Text(widget.hint!, style: _detailStyle),
        ],
        RepaintBoundary(
          child: SliderTheme(
            data: SliderTheme.of(context).copyWith(
              trackHeight: 6,
              overlayShape: const RoundSliderOverlayShape(overlayRadius: 16),
              thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 8),
              activeTrackColor: NewChatColors.accentGlow,
              inactiveTrackColor: NewChatColors.panelAlt,
              thumbColor: Colors.white,
              // Line the track up with the text above it.
              padding: const EdgeInsets.symmetric(vertical: 8),
            ),
            child: Slider(
              key: widget.sliderKey,
              value: value,
              min: widget.min,
              max: widget.max,
              onChanged: (next) {
                setState(() => _dragValue = next);
                widget.onChanged(next);
              },
              onChangeEnd: (_) {
                setState(() => _dragValue = null);
                widget.onChangeEnd();
              },
            ),
          ),
        ),
      ],
    );
  }
}

class _MicStatusChip extends StatelessWidget {
  final bool micOn;
  final bool talking;

  const _MicStatusChip({required this.micOn, required this.talking});

  @override
  Widget build(BuildContext context) {
    final color = talking ? NewChatColors.success : NewChatColors.textMuted;
    return AnimatedContainer(
      duration: const Duration(milliseconds: 120),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: talking
            ? NewChatColors.success.withValues(alpha: 0.15)
            : NewChatColors.panelAlt,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(
          color: talking ? NewChatColors.success : NewChatColors.outline,
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 7,
            height: 7,
            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
          ),
          const SizedBox(width: 7),
          Text(
            !micOn
                ? 'Mic off'
                : talking
                ? 'Sending your voice'
                : 'Quiet',
            style: TextStyle(
              fontWeight: FontWeight.w800,
              fontSize: 12,
              color: talking
                  ? NewChatColors.foreground
                  : NewChatColors.textMuted,
            ),
          ),
        ],
      ),
    );
  }
}

/// A small rounded status label, green-tinted when [active].
class SettingsStatusPill extends StatelessWidget {
  final String label;
  final bool active;

  const SettingsStatusPill({
    super.key,
    required this.label,
    required this.active,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
      decoration: BoxDecoration(
        color: active
            ? NewChatColors.success.withValues(alpha: 0.12)
            : NewChatColors.panelAlt,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(
          color: active
              ? NewChatColors.success.withValues(alpha: 0.7)
              : NewChatColors.outline,
        ),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontWeight: FontWeight.w700,
          fontSize: 12,
          color: active ? NewChatColors.foreground : NewChatColors.textMuted,
        ),
      ),
    );
  }
}

/// The dB scale under the level meter: its ends, and where the
/// sensitivity sits, like Discord's input sensitivity slider.
class _MicScaleLabels extends StatelessWidget {
  final double sensitivity;
  final bool automatic;

  const _MicScaleLabels({required this.sensitivity, required this.automatic});

  @override
  Widget build(BuildContext context) {
    final muted = TextStyle(color: NewChatColors.textMuted, fontSize: 12);
    final value = YappaAudioPreferences.describeSensitivity(sensitivity);
    return Row(
      children: [
        Text(YappaAudioPreferences.describeSensitivity(0), style: muted),
        Expanded(
          child: Text(
            automatic
                ? 'Sensitivity: $value (automatic)'
                : 'Sensitivity: $value',
            key: const ValueKey('mic-sensitivity-db'),
            textAlign: TextAlign.center,
            style: TextStyle(
              color: NewChatColors.foreground,
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
        Text(YappaAudioPreferences.describeSensitivity(1), style: muted),
      ],
    );
  }
}

/// The live microphone level. Quiet sound below the [threshold] is drawn
/// dim because it is not sent; sound above it is green. With
/// [onThresholdChanged] the threshold is a handle that can be dragged.
///
/// The microphone reports its level only about 25 times a second, so the
/// bar glides between reports on every frame instead of jumping, and the
/// handle follows the pointer at once.
class MicLevelMeter extends StatefulWidget {
  static const double maxThreshold = 0.95;
  static const double _handle = 20;

  final double level;

  /// Kept for callers; the meter holds and releases its own peak mark so
  /// that it falls smoothly.
  final double peak;
  final double threshold;
  final ValueChanged<double>? onThresholdChanged;
  final VoidCallback? onThresholdChangeEnd;

  const MicLevelMeter({
    super.key,
    required this.level,
    required this.peak,
    required this.threshold,
    this.onThresholdChanged,
    this.onThresholdChangeEnd,
  });

  @override
  State<MicLevelMeter> createState() => _MicLevelMeterState();
}

class _MicLevelMeterState extends State<MicLevelMeter>
    with SingleTickerProviderStateMixin {
  late final Ticker _ticker = createTicker(_tick);
  final ValueNotifier<int> _repaint = ValueNotifier<int>(0);
  Duration _lastTick = Duration.zero;
  double _level = 0;
  double _peak = 0;
  double? _dragThreshold;
  bool _dragDone = false;

  double get _target => widget.level.clamp(0.0, 1.0).toDouble();

  @override
  void initState() {
    super.initState();
    _level = _target;
    _peak = _level;
  }

  @override
  void didUpdateWidget(MicLevelMeter oldWidget) {
    super.didUpdateWidget(oldWidget);
    final dragged = _dragThreshold;
    if (dragged != null &&
        (widget.onThresholdChanged == null ||
            (_dragDone && (widget.threshold - dragged).abs() < 0.005))) {
      _dragThreshold = null;
      _dragDone = false;
      _repaint.value++;
    }
    if (!_ticker.isActive && !_settled) {
      _lastTick = Duration.zero;
      _ticker.start();
    }
    if (oldWidget.threshold != widget.threshold ||
        (oldWidget.onThresholdChanged == null) !=
            (widget.onThresholdChanged == null)) {
      _repaint.value++;
    }
  }

  bool get _settled =>
      (_level - _target).abs() < 0.002 && _peak - _level < 0.002;

  void _tick(Duration elapsed) {
    final dt = _lastTick == Duration.zero
        ? 1 / 60
        : ((elapsed - _lastTick).inMicroseconds / 1e6).clamp(0.0, 0.1);
    _lastTick = elapsed;
    final target = _target;
    // Quick to rise, a little slower to fall, like a real level meter.
    final tau = target > _level ? 0.035 : 0.11;
    _level += (target - _level) * (1 - math.exp(-dt / tau));
    _peak = math.max(_level, _peak - 0.45 * dt);
    if (_settled) {
      _level = target;
      _peak = math.max(_peak, _level);
      _ticker.stop();
    }
    _repaint.value++;
  }

  @override
  void dispose() {
    _ticker.dispose();
    _repaint.dispose();
    super.dispose();
  }

  void _setFrom(Offset local, double usable) {
    final next = ((local.dx - MicLevelMeter._handle / 2) / usable)
        .clamp(0.0, MicLevelMeter.maxThreshold)
        .toDouble();
    _dragThreshold = next;
    _dragDone = false;
    _repaint.value++;
    widget.onThresholdChanged?.call(next);
  }

  void _endDrag() {
    // The dragged value stays on show until the saved one catches up
    // (see didUpdateWidget), so the handle never jumps back.
    _dragDone = true;
    widget.onThresholdChangeEnd?.call();
  }

  @override
  Widget build(BuildContext context) {
    final adjustable = widget.onThresholdChanged != null;
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final usable = width - MicLevelMeter._handle;

        final meter = RepaintBoundary(
          child: SizedBox(
            height: 30,
            width: width,
            child: CustomPaint(
              painter: _MicLevelPainter(
                repaint: _repaint,
                level: () => _level,
                peak: () => _peak,
                threshold: () =>
                    ((adjustable ? _dragThreshold : null) ?? widget.threshold)
                        .clamp(0.0, MicLevelMeter.maxThreshold)
                        .toDouble(),
                adjustable: adjustable,
                track: NewChatColors.panelAlt,
                outline: NewChatColors.outline,
                quiet: NewChatColors.warning,
                loud: NewChatColors.success,
                inset: MicLevelMeter._handle / 2,
              ),
            ),
          ),
        );
        if (!adjustable) return meter;
        return Semantics(
          slider: true,
          label: 'Microphone sensitivity',
          value: YappaAudioPreferences.describeSensitivity(widget.threshold),
          child: MouseRegion(
            cursor: SystemMouseCursors.resizeLeftRight,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              dragStartBehavior: DragStartBehavior.down,
              onTapDown: (details) => _setFrom(details.localPosition, usable),
              onTapUp: (_) => _endDrag(),
              onHorizontalDragStart: (details) =>
                  _setFrom(details.localPosition, usable),
              onHorizontalDragUpdate: (details) =>
                  _setFrom(details.localPosition, usable),
              onHorizontalDragEnd: (_) => _endDrag(),
              onHorizontalDragCancel: _endDrag,
              child: meter,
            ),
          ),
        );
      },
    );
  }
}

class _MicLevelPainter extends CustomPainter {
  final double Function() level;
  final double Function() peak;
  final double Function() threshold;
  final bool adjustable;
  final Color track;
  final Color outline;
  final Color quiet;
  final Color loud;
  final double inset;

  _MicLevelPainter({
    required Listenable repaint,
    required this.level,
    required this.peak,
    required this.threshold,
    required this.adjustable,
    required this.track,
    required this.outline,
    required this.quiet,
    required this.loud,
    required this.inset,
  }) : super(repaint: repaint);

  @override
  void paint(Canvas canvas, Size size) {
    final level = this.level();
    final peak = this.peak();
    final threshold = this.threshold();
    const barHeight = 12.0;
    final left = inset;
    final usable = size.width - inset * 2;
    final top = (size.height - barHeight) / 2;
    final bar = RRect.fromRectAndRadius(
      Rect.fromLTWH(left, top, usable, barHeight),
      const Radius.circular(barHeight / 2),
    );
    final thresholdX = left + usable * threshold;
    final levelX = left + usable * level;

    canvas.save();
    canvas.clipRRect(bar);
    canvas.drawRect(bar.outerRect, Paint()..color = track);
    // The part of the scale that is too quiet to be sent.
    canvas.drawRect(
      Rect.fromLTRB(left, top, thresholdX, top + barHeight),
      Paint()..color = quiet.withValues(alpha: 0.16),
    );
    if (level > 0) {
      final heard = level >= threshold;
      canvas.drawRect(
        Rect.fromLTRB(left, top, levelX, top + barHeight),
        Paint()..color = heard ? loud : quiet.withValues(alpha: 0.75),
      );
    }
    canvas.restore();
    canvas.drawRRect(
      bar,
      Paint()
        ..style = PaintingStyle.stroke
        ..color = outline,
    );

    if (peak > 0.01) {
      final peakX = left + usable * peak;
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(peakX - 1, top - 2, 2, barHeight + 4),
          const Radius.circular(1),
        ),
        Paint()..color = NewChatColors.veil(0.7),
      );
    }

    if (adjustable) {
      final center = Offset(thresholdX, size.height / 2);
      canvas.drawCircle(
        center.translate(0, 1),
        inset,
        Paint()
          ..color = const Color(0x66000000)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 3),
      );
      canvas.drawCircle(center, inset, Paint()..color = Colors.white);
      canvas.drawCircle(center, inset - 6, Paint()..color = quiet);
    } else {
      // Where the automatic setting currently sits.
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(thresholdX - 1.5, top - 4, 3, barHeight + 8),
          const Radius.circular(1.5),
        ),
        Paint()..color = quiet,
      );
    }
  }

  @override
  bool shouldRepaint(_MicLevelPainter old) =>
      old.adjustable != adjustable ||
      old.track != track ||
      old.loud != loud ||
      old.quiet != quiet;
}
