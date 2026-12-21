import 'dart:math';

/// One WebRTC stats entry, as `(id, type, values)`.
typedef CallStatsEntry = ({
  String id,
  String type,
  Map<dynamic, dynamic> values,
});

/// How this device reaches the media server.
enum CallRoute {
  /// Straight to the server over UDP: the fast, normal route.
  directUdp,

  /// Straight to the server over TCP. Works through strict networks, but one
  /// lost packet holds up everything behind it, which sounds choppy.
  directTcp,

  /// Through the server's relay (TURN). Adds a hop.
  relay,
  unknown,
}

String callRouteLabel(CallRoute route) => switch (route) {
  CallRoute.directUdp => 'Direct (UDP)',
  CallRoute.directTcp => 'TCP fallback',
  CallRoute.relay => 'Relay (TURN)',
  CallRoute.unknown => 'Unknown',
};

double? _number(Object? value) {
  if (value is num) return value.toDouble();
  if (value is String) return double.tryParse(value);
  return null;
}

bool _truthy(Object? value) => value == true || value == 'true';

/// Running totals read from one getStats call on a sender or receiver.
/// Rates come from comparing two of these with [CallAudioRates.between].
class CallAudioSample {
  /// Milliseconds since some fixed point (the stats timestamp).
  final double atMs;
  final CallRoute route;
  final double? roundTripMs;

  /// Receive side (`inbound-rtp` audio).
  final double? packetsReceived;
  final double? packetsLost;
  final double? jitterSeconds;
  final double? concealedSamples;
  final double? totalSamplesReceived;
  final double? bytesReceived;
  final double? jitterBufferDelaySeconds;
  final double? jitterBufferEmittedCount;

  /// Send side (`outbound-rtp` audio, and what the server reported back in
  /// `remote-inbound-rtp`).
  final double? packetsSent;
  final double? bytesSent;
  final double? targetBitrate;
  final double? remotePacketsLost;
  final double? remoteFractionLost;

  /// Running totals of the sound itself (`totalAudioEnergy` and
  /// `totalSamplesDuration`): on the receive side what was decoded for
  /// playback, on the send side the microphone after all processing (noise
  /// suppression, gate) as it went to the encoder. Their ratio over an
  /// interval is the average loudness, which tells "nothing is arriving" from
  /// "silence is arriving".
  final double? audioEnergy;
  final double? audioSeconds;

  const CallAudioSample({
    required this.atMs,
    this.route = CallRoute.unknown,
    this.roundTripMs,
    this.packetsReceived,
    this.packetsLost,
    this.jitterSeconds,
    this.concealedSamples,
    this.totalSamplesReceived,
    this.bytesReceived,
    this.jitterBufferDelaySeconds,
    this.jitterBufferEmittedCount,
    this.packetsSent,
    this.bytesSent,
    this.targetBitrate,
    this.remotePacketsLost,
    this.remoteFractionLost,
    this.audioEnergy,
    this.audioSeconds,
  });

  factory CallAudioSample.fromEntries(
    Iterable<CallStatsEntry> entries, {
    required double fallbackNowMs,
  }) {
    final byId = <String, CallStatsEntry>{};
    for (final entry in entries) {
      byId[entry.id] = entry;
    }

    // The pair in use: the transport names it; otherwise the nominated or
    // selected one.
    CallStatsEntry? pair;
    for (final entry in byId.values) {
      if (entry.type != 'transport') continue;
      final id = entry.values['selectedCandidatePairId'];
      if (id is String && byId[id] != null) pair = byId[id];
    }
    pair ??= byId.values
        .where(
          (entry) =>
              entry.type == 'candidate-pair' &&
              (_truthy(entry.values['selected']) ||
                  (_truthy(entry.values['nominated']) &&
                      entry.values['state'] == 'succeeded')),
        )
        .firstOrNull;

    var route = CallRoute.unknown;
    double? rtt;
    if (pair != null) {
      rtt = _number(pair.values['currentRoundTripTime']);
      final local = byId[pair.values['localCandidateId']];
      if (local != null) {
        final type = local.values['candidateType'];
        final protocol = '${local.values['protocol'] ?? ''}'.toLowerCase();
        if (type == 'relay' || type == 'relayed') {
          route = CallRoute.relay;
        } else if (protocol == 'tcp') {
          route = CallRoute.directTcp;
        } else if (protocol == 'udp') {
          route = CallRoute.directUdp;
        }
      }
    }

    double? at;
    double? packetsReceived;
    double? packetsLost;
    double? jitter;
    double? concealed;
    double? totalSamples;
    double? bytesReceived;
    double? bufferDelay;
    double? bufferEmitted;
    double? packetsSent;
    double? bytesSent;
    double? targetBitrate;
    double? remoteLost;
    double? remoteFraction;
    double? inboundEnergy;
    double? inboundSeconds;
    double? sourceEnergy;
    double? sourceSeconds;
    for (final entry in byId.values) {
      final values = entry.values;
      final kind = values['kind'] ?? values['mediaType'];
      if (kind != null && kind != 'audio') continue;
      switch (entry.type) {
        case 'inbound-rtp':
          at ??= _number(values['timestamp']);
          packetsReceived = _number(values['packetsReceived']);
          packetsLost = _number(values['packetsLost']);
          jitter = _number(values['jitter']);
          concealed = _number(values['concealedSamples']);
          totalSamples = _number(values['totalSamplesReceived']);
          bytesReceived = _number(values['bytesReceived']);
          bufferDelay = _number(values['jitterBufferDelay']);
          bufferEmitted = _number(values['jitterBufferEmittedCount']);
          inboundEnergy = _number(values['totalAudioEnergy']);
          inboundSeconds = _number(values['totalSamplesDuration']);
        case 'media-source':
          sourceEnergy = _number(values['totalAudioEnergy']);
          sourceSeconds = _number(values['totalSamplesDuration']);
        case 'outbound-rtp':
          at ??= _number(values['timestamp']);
          packetsSent = _number(values['packetsSent']);
          bytesSent = _number(values['bytesSent']);
          targetBitrate = _number(values['targetBitrate']);
        case 'remote-inbound-rtp':
          remoteLost = _number(values['packetsLost']);
          remoteFraction = _number(values['fractionLost']);
          rtt ??= _number(values['roundTripTime']);
      }
    }

    return CallAudioSample(
      atMs: fallbackNowMs,
      route: route,
      roundTripMs: rtt == null || rtt <= 0 ? null : rtt * 1000,
      packetsReceived: packetsReceived,
      packetsLost: packetsLost,
      jitterSeconds: jitter,
      concealedSamples: concealed,
      totalSamplesReceived: totalSamples,
      bytesReceived: bytesReceived,
      jitterBufferDelaySeconds: bufferDelay,
      jitterBufferEmittedCount: bufferEmitted,
      packetsSent: packetsSent,
      bytesSent: bytesSent,
      targetBitrate: targetBitrate,
      remotePacketsLost: remoteLost,
      remoteFractionLost: remoteFraction,
      audioEnergy: inboundEnergy ?? sourceEnergy,
      audioSeconds: inboundEnergy != null ? inboundSeconds : sourceSeconds,
    );
  }
}

/// What happened between two samples of the same sender or receiver.
class CallAudioRates {
  final CallRoute route;
  final double? roundTripMs;

  /// Percent of packets lost on the way in (receive) or, for this device's
  /// microphone, lost between it and the server (from the running loss
  /// total the server reports back).
  final double? lossPercent;

  /// Send only: the loss the server tells this device's encoder about, in
  /// percent. LiveKit reports the larger of the loss on the way up and the
  /// worst loss among the people listening (`medialossproxy.go`), so a high
  /// value next to a low [lossPercent] means a listener is losing packets,
  /// and Opus drops to a narrower, sturdier mode for everyone.
  final double? listenerLossPercent;

  /// Receive only: how much of the played audio was made up to hide gaps.
  final double? concealedPercent;
  final double? jitterMs;
  final double? jitterBufferMs;

  /// Audio bitrate in kbit/s, in or out.
  final double? kbps;

  /// Send only: the bitrate the encoder was asked for, in kbit/s.
  final double? targetKbps;

  /// Average loudness over the interval in dBFS (0 is full scale), received
  /// and decoded or, for this device's microphone, sent to the encoder.
  /// Around -90 or lower is digital silence.
  final double? levelDb;

  const CallAudioRates({
    this.route = CallRoute.unknown,
    this.roundTripMs,
    this.lossPercent,
    this.listenerLossPercent,
    this.concealedPercent,
    this.jitterMs,
    this.jitterBufferMs,
    this.kbps,
    this.targetKbps,
    this.levelDb,
  });

  static double? _delta(double? now, double? before) =>
      now == null || before == null || now < before ? null : now - before;

  factory CallAudioRates.between(CallAudioSample before, CallAudioSample now) {
    final seconds = (now.atMs - before.atMs) / 1000;

    double? kbps;
    final received = _delta(now.bytesReceived, before.bytesReceived);
    final sent = _delta(now.bytesSent, before.bytesSent);
    final bytes = received ?? sent;
    if (bytes != null && seconds > 0) kbps = bytes * 8 / 1000 / seconds;

    double? loss;
    final got = _delta(now.packetsReceived, before.packetsReceived);
    final lost = now.packetsLost == null || before.packetsLost == null
        ? null
        : max(0.0, now.packetsLost! - before.packetsLost!);
    if (got != null && lost != null && got + lost > 0) {
      loss = lost / (got + lost) * 100;
    } else {
      final sentPackets = _delta(now.packetsSent, before.packetsSent);
      final remoteLost =
          now.remotePacketsLost == null || before.remotePacketsLost == null
          ? null
          : max(0.0, now.remotePacketsLost! - before.remotePacketsLost!);
      if (sentPackets != null && remoteLost != null && sentPackets > 0) {
        loss = min(100.0, remoteLost / sentPackets * 100);
      }
    }

    double? concealed;
    final concealedNow = _delta(now.concealedSamples, before.concealedSamples);
    final total = _delta(now.totalSamplesReceived, before.totalSamplesReceived);
    if (concealedNow != null && total != null && total > 0) {
      concealed = min(100.0, concealedNow / total * 100);
    }

    double? buffer;
    final delay = _delta(
      now.jitterBufferDelaySeconds,
      before.jitterBufferDelaySeconds,
    );
    final emitted = _delta(
      now.jitterBufferEmittedCount,
      before.jitterBufferEmittedCount,
    );
    if (delay != null && emitted != null && emitted > 0) {
      buffer = delay / emitted * 1000;
    }

    double? level;
    final energy = _delta(now.audioEnergy, before.audioEnergy);
    final duration = _delta(now.audioSeconds, before.audioSeconds);
    if (energy != null && duration != null && duration > 0) {
      final power = energy / duration;
      level = power <= 0 ? -100.0 : max(-100.0, 10 * log(power) / ln10);
    }

    return CallAudioRates(
      levelDb: level,
      route: now.route,
      roundTripMs: now.roundTripMs,
      lossPercent: loss,
      listenerLossPercent: now.remoteFractionLost == null
          ? null
          : min(100.0, now.remoteFractionLost! * 100),
      concealedPercent: concealed,
      jitterMs: now.jitterSeconds == null ? null : now.jitterSeconds! * 1000,
      jitterBufferMs: buffer,
      kbps: kbps,
      targetKbps: now.targetBitrate == null ? null : now.targetBitrate! / 1000,
    );
  }

  /// A plain verdict for the person: is this connection likely to sound
  /// choppy?
  bool get looksChoppy =>
      (lossPercent ?? 0) >= 2 ||
      (listenerLossPercent ?? 0) >= 2 ||
      (concealedPercent ?? 0) >= 3 ||
      route == CallRoute.directTcp;
}

/// One line of the connection readout: this device's microphone going up, or
/// one person's voice coming down.
class CallConnectionLine {
  /// Null for this device's own microphone.
  final String? peerId;
  final CallAudioRates rates;

  const CallConnectionLine({required this.peerId, required this.rates});
}

String _fmt(double? value, String unit, {int digits = 0}) =>
    value == null ? '–' : '${value.toStringAsFixed(digits)}$unit';

String _level(double? db) => db == null
    ? '–'
    : db <= -90
    ? 'silent'
    : '${db.toStringAsFixed(0)} dB';

/// Text for the readout's Copy button, so it can be pasted into a chat.
String describeCallConnection(
  List<CallConnectionLine> lines,
  String Function(String peerId) nameFor,
) {
  final out = StringBuffer();
  for (final line in lines) {
    final r = line.rates;
    if (line.peerId == null) {
      out.writeln(
        'My microphone -> server: ${callRouteLabel(r.route)}, '
        'ping ${_fmt(r.roundTripMs, ' ms')}, '
        'lost ${_fmt(r.lossPercent, '%', digits: 1)}, '
        'listeners lost ${_fmt(r.listenerLossPercent, '%', digits: 1)}, '
        'sending ${_fmt(r.kbps, ' kbit/s')} '
        '(asked ${_fmt(r.targetKbps, ' kbit/s')}), '
        'level ${_level(r.levelDb)}',
      );
    } else {
      out.writeln(
        '${nameFor(line.peerId!)} -> me: ${callRouteLabel(r.route)}, '
        'ping ${_fmt(r.roundTripMs, ' ms')}, '
        'lost ${_fmt(r.lossPercent, '%', digits: 1)}, '
        'patched ${_fmt(r.concealedPercent, '%', digits: 1)}, '
        'jitter ${_fmt(r.jitterMs, ' ms')}, '
        'buffer ${_fmt(r.jitterBufferMs, ' ms')}, '
        'receiving ${_fmt(r.kbps, ' kbit/s')}, '
        'level ${_level(r.levelDb)}',
      );
    }
  }
  return out.toString().trimRight();
}
