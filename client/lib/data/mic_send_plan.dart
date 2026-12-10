import 'audio_preferences.dart';

/// What to do with the microphone right now: whether its track is muted and
/// whether the gate in front of the encoder is open.
///
/// Muting a track has to be signalled to the media server, which then stops
/// and restarts forwarding it. Doing that for every sentence cut off the
/// start of each one and made speech sound laggy. Where the plugin has a
/// gate, "not talking right now" (voice activity, push to talk) therefore
/// only closes the gate, which takes effect within a few milliseconds, and
/// the track is muted only when the person muted themselves or may not send
/// at all.
class MicSendPlan {
  const MicSendPlan({required this.trackMuted, required this.gateOpen});

  final bool trackMuted;
  final bool gateOpen;

  @override
  bool operator ==(Object other) =>
      other is MicSendPlan &&
      other.trackMuted == trackMuted &&
      other.gateOpen == gateOpen;

  @override
  int get hashCode => Object.hash(trackMuted, gateOpen);

  @override
  String toString() =>
      'MicSendPlan(trackMuted: $trackMuted, gateOpen: $gateOpen)';
}

/// [blocked] is true when nothing may be sent whatever the input mode: not
/// in a call, muted by the person, or held back while a call is restored.
MicSendPlan planMicSend({
  required bool blocked,
  required YappaVoiceInputMode mode,
  required bool speaking,
  required bool pushToTalkHeld,
  required bool gateSupported,
}) {
  final talking = switch (mode) {
    YappaVoiceInputMode.alwaysOn => true,
    YappaVoiceInputMode.pushToTalk => pushToTalkHeld,
    YappaVoiceInputMode.voiceActivityDetection => speaking,
  };
  if (!gateSupported) {
    return MicSendPlan(trackMuted: blocked || !talking, gateOpen: true);
  }
  return MicSendPlan(trackMuted: blocked, gateOpen: !blocked && talking);
}
