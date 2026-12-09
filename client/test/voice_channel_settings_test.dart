import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yappa/data/video_preferences.dart';
import 'package:yappa/data/voice_transport_service.dart';
import 'package:yappa/features/channels/voice_channel_settings_editor.dart';
import 'package:yappa/models/channel_model.dart';
import 'package:yappa/models/voice_channel_settings.dart';

void main() {
  group('VoiceChannelSettings', () {
    test('defaults favour quality without adding delay', () {
      const settings = VoiceChannelSettings.defaults;
      expect(settings.audioBitrateKbps, 96);
      expect(settings.audioDtx, isFalse);
      expect(settings.cameraQuality, VoiceCameraQuality.p720);
      expect(
        settings.screenShareMaxQuality,
        YappaScreenShareQuality.high1440p60,
      );
      expect(settings.userLimit, 0);
    });

    test('round-trips through server JSON', () {
      const settings = VoiceChannelSettings(
        audioBitrateKbps: 64,
        audioDtx: true,
        cameraQuality: VoiceCameraQuality.p1080,
        screenShareMaxQuality: YappaScreenShareQuality.balanced1080p30,
        userLimit: 5,
      );
      expect(VoiceChannelSettings.fromJson(settings.toJson()), settings);
      expect(settings.toJson()['cameraQuality'], '1080p');
      expect(settings.toJson()['screenShareMaxQuality'], 'balanced1080p30');
    });

    test('missing or invalid values fall back to defaults', () {
      expect(
        VoiceChannelSettings.fromJson(null),
        VoiceChannelSettings.defaults,
      );
      expect(
        VoiceChannelSettings.fromJson('nope'),
        VoiceChannelSettings.defaults,
      );
      expect(
        VoiceChannelSettings.fromJson({
          'audioBitrateKbps': 9000,
          'audioDtx': 'yes',
          'cameraQuality': '8k',
          'screenShareMaxQuality': 'ultra',
          'userLimit': -3,
        }),
        VoiceChannelSettings.defaults,
      );
      expect(VoiceChannelSettings.fromJson({'userLimit': 4}).userLimit, 4);
    });

    test('a deck ceiling lowers but never raises a screen share choice', () {
      const capped = VoiceChannelSettings(
        screenShareMaxQuality: YappaScreenShareQuality.balanced1080p30,
      );
      expect(
        capped.effectiveScreenShareQuality(YappaScreenShareQuality.high1440p60),
        YappaScreenShareQuality.balanced1080p30,
      );
      expect(
        capped.effectiveScreenShareQuality(
          YappaScreenShareQuality.efficient720p30,
        ),
        YappaScreenShareQuality.efficient720p30,
      );
    });

    test('channels read settings, and older servers get the defaults', () {
      final base = {
        'id': '7',
        'serverId': 's',
        'name': 'Deck',
        'type': 'voice',
      };
      expect(
        ChatChannel.fromJson(base).voiceSettings,
        VoiceChannelSettings.defaults,
      );
      final channel = ChatChannel.fromJson({
        ...base,
        'voiceSettings': {'audioBitrateKbps': 128, 'userLimit': 2},
      });
      expect(channel.voiceSettings.audioBitrateKbps, 128);
      expect(channel.voiceSettings.userLimit, 2);
      // Kept through the local cache and a sidebar move.
      expect(
        ChatChannel.fromJson(channel.toJson()).voiceSettings,
        channel.voiceSettings,
      );
      expect(
        channel.withPlacement(position: 3).voiceSettings,
        channel.voiceSettings,
      );
    });
  });

  group('publish options', () {
    test('microphone uses the deck bitrate and silence setting', () {
      final options = audioPublishOptionsFor(
        const VoiceChannelSettings(audioBitrateKbps: 128, audioDtx: true),
      );
      expect(options.encoding?.maxBitrate, 128000);
      expect(options.dtx, isTrue);
      final defaults = audioPublishOptionsFor(VoiceChannelSettings.defaults);
      expect(defaults.encoding?.maxBitrate, 96000);
      expect(defaults.dtx, isFalse);
    });

    test('camera uses the deck resolution and frame rate', () {
      final options = cameraCaptureOptionsFor(
        const VoiceChannelSettings(cameraQuality: VoiceCameraQuality.p1080),
      );
      expect(options.params.dimensions.width, 1920);
      expect(options.params.dimensions.height, 1080);
      expect(options.params.encoding?.maxFramerate, 30);
      expect(options.params.encoding?.maxBitrate, 3000000);
    });
  });

  testWidgets('editor changes each setting and resets', (tester) async {
    var value = VoiceChannelSettings.defaults;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: StatefulBuilder(
              builder: (context, setState) => VoiceChannelSettingsEditor(
                value: value,
                onChanged: (next) => setState(() => value = next),
              ),
            ),
          ),
        ),
      ),
    );

    Future<void> tap(String key) async {
      final finder = find.byKey(ValueKey(key));
      await tester.ensureVisible(finder);
      await tester.tap(finder);
      await tester.pump();
    }

    await tap('voice-bitrate-192');
    expect(value.audioBitrateKbps, 192);
    await tap('voice-dtx');
    expect(value.audioDtx, isTrue);
    await tap('voice-camera-1080p');
    expect(value.cameraQuality, VoiceCameraQuality.p1080);
    await tap('voice-screen-balanced1080p30');
    expect(
      value.screenShareMaxQuality,
      YappaScreenShareQuality.balanced1080p30,
    );
    expect(find.text('No limit'), findsOneWidget);
    await tap('voice-limit-more');
    await tap('voice-limit-more');
    expect(value.userLimit, 2);
    expect(find.text('2 people'), findsOneWidget);
    await tap('voice-limit-less');
    expect(find.text('1 person'), findsOneWidget);

    await tap('voice-settings-reset');
    expect(value, VoiceChannelSettings.defaults);
  });
}
