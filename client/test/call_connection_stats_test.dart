import 'package:flutter_test/flutter_test.dart';
import 'package:yappa/data/call_connection_stats.dart';

List<CallStatsEntry> _receive({
  required String protocol,
  String candidateType = 'host',
  required int received,
  required int lost,
  required int concealed,
  required int total,
  required int bytes,
}) => [
  (id: 'T1', type: 'transport', values: {'selectedCandidatePairId': 'CP1'}),
  (
    id: 'CP1',
    type: 'candidate-pair',
    values: {
      'localCandidateId': 'L1',
      'remoteCandidateId': 'R1',
      'currentRoundTripTime': 0.042,
    },
  ),
  (
    id: 'CP2',
    type: 'candidate-pair',
    values: {'localCandidateId': 'L2', 'currentRoundTripTime': 0.5},
  ),
  (
    id: 'L1',
    type: 'local-candidate',
    values: {'candidateType': candidateType, 'protocol': protocol},
  ),
  (
    id: 'L2',
    type: 'local-candidate',
    values: {'candidateType': 'relay', 'protocol': 'udp'},
  ),
  (
    id: 'IN',
    type: 'inbound-rtp',
    values: {
      'kind': 'audio',
      'packetsReceived': received,
      'packetsLost': lost,
      'jitter': 0.012,
      'concealedSamples': concealed,
      'totalSamplesReceived': total,
      'bytesReceived': bytes,
      'jitterBufferDelay': total * 0.06,
      'jitterBufferEmittedCount': total,
    },
  ),
];

void main() {
  test('reads the route from the selected pair, not any pair', () {
    final udp = CallAudioSample.fromEntries(
      _receive(
        protocol: 'udp',
        received: 1,
        lost: 0,
        concealed: 0,
        total: 1,
        bytes: 1,
      ),
      fallbackNowMs: 0,
    );
    expect(udp.route, CallRoute.directUdp);
    expect(udp.roundTripMs, closeTo(42, 0.001));

    final tcp = CallAudioSample.fromEntries(
      _receive(
        protocol: 'tcp',
        received: 1,
        lost: 0,
        concealed: 0,
        total: 1,
        bytes: 1,
      ),
      fallbackNowMs: 0,
    );
    expect(tcp.route, CallRoute.directTcp);

    final relay = CallAudioSample.fromEntries(
      _receive(
        protocol: 'udp',
        candidateType: 'relay',
        received: 1,
        lost: 0,
        concealed: 0,
        total: 1,
        bytes: 1,
      ),
      fallbackNowMs: 0,
    );
    expect(relay.route, CallRoute.relay);
  });

  test('receive rates between two samples', () {
    final before = CallAudioSample.fromEntries(
      _receive(
        protocol: 'udp',
        received: 1000,
        lost: 10,
        concealed: 0,
        total: 960000,
        bytes: 100000,
      ),
      fallbackNowMs: 0,
    );
    final now = CallAudioSample.fromEntries(
      _receive(
        protocol: 'udp',
        received: 1095,
        lost: 15,
        concealed: 4800,
        total: 1056000,
        bytes: 124000,
      ),
      fallbackNowMs: 2000,
    );
    final rates = CallAudioRates.between(before, now);
    expect(rates.lossPercent, closeTo(5, 0.001));
    expect(rates.concealedPercent, closeTo(5, 0.001));
    expect(rates.kbps, closeTo(96, 0.001));
    expect(rates.jitterMs, closeTo(12, 0.001));
    expect(rates.jitterBufferMs, closeTo(60, 0.001));
    expect(rates.looksChoppy, isTrue);
  });

  test('send rates use what the server reported back', () {
    CallAudioSample sample(int sent, int remoteLost, int bytes, double at) =>
        CallAudioSample.fromEntries([
          (
            id: 'OUT',
            type: 'outbound-rtp',
            values: {
              'kind': 'audio',
              'packetsSent': sent,
              'bytesSent': bytes,
              'targetBitrate': 96000,
            },
          ),
          (
            id: 'RIN',
            type: 'remote-inbound-rtp',
            values: {
              'kind': 'audio',
              'packetsLost': remoteLost,
              'fractionLost': 0.0,
              'roundTripTime': 0.03,
            },
          ),
        ], fallbackNowMs: at);
    final rates = CallAudioRates.between(
      sample(500, 0, 50000, 0),
      sample(600, 1, 74000, 2000),
    );
    expect(rates.lossPercent, closeTo(1, 0.001));
    expect(rates.kbps, closeTo(96, 0.001));
    expect(rates.targetKbps, 96);
    expect(rates.roundTripMs, closeTo(30, 0.001));
    expect(rates.listenerLossPercent, 0);
    expect(rates.looksChoppy, isFalse);
  });

  test('a listener losing packets shows on the microphone line', () {
    CallAudioSample sample(int sent, double at) => CallAudioSample.fromEntries([
      (
        id: 'OUT',
        type: 'outbound-rtp',
        values: {'kind': 'audio', 'packetsSent': sent, 'bytesSent': sent * 240},
      ),
      (
        id: 'RIN',
        type: 'remote-inbound-rtp',
        values: {'kind': 'audio', 'packetsLost': 0, 'fractionLost': 0.0625},
      ),
    ], fallbackNowMs: at);
    final rates = CallAudioRates.between(sample(500, 0), sample(600, 2000));
    // Nothing lost on the way up, but the server reports a listener's loss.
    expect(rates.lossPercent, 0);
    expect(rates.listenerLossPercent, closeTo(6.25, 0.001));
    expect(rates.looksChoppy, isTrue);
    final text = describeCallConnection([
      CallConnectionLine(peerId: null, rates: rates),
    ], (_) => '?');
    expect(text, contains('listeners lost 6.3%'));
  });

  test('copy text names each line', () {
    final text = describeCallConnection(const [
      CallConnectionLine(
        peerId: null,
        rates: CallAudioRates(route: CallRoute.directUdp, roundTripMs: 20),
      ),
      CallConnectionLine(
        peerId: 'u2',
        rates: CallAudioRates(route: CallRoute.directTcp, lossPercent: 3),
      ),
    ], (id) => id == 'u2' ? 'Ajax' : '?');
    expect(text, contains('My microphone -> server: Direct (UDP), ping 20 ms'));
    expect(text, contains('Ajax -> me: TCP fallback'));
    expect(text, contains('lost 3.0%'));
  });

  test('tells silence arriving from sound arriving', () {
    CallAudioSample sample(String type, double at, double energy) =>
        CallAudioSample.fromEntries([
          (
            id: 'X',
            type: type,
            values: {
              'kind': 'audio',
              'totalAudioEnergy': energy,
              'totalSamplesDuration': at,
            },
          ),
        ], fallbackNowMs: at * 1000);

    // 0.01 energy per second is a mean square of 0.01, i.e. -20 dBFS.
    final talking = CallAudioRates.between(
      sample('inbound-rtp', 10, 1),
      sample('inbound-rtp', 12, 1.02),
    );
    expect(talking.levelDb, closeTo(-20, 0.01));

    final silent = CallAudioRates.between(
      sample('media-source', 10, 1),
      sample('media-source', 12, 1),
    );
    expect(silent.levelDb, -100);
    expect(
      describeCallConnection([
        CallConnectionLine(peerId: null, rates: silent),
        CallConnectionLine(peerId: 'p', rates: talking),
      ], (_) => 'Ajax'),
      allOf(contains('level silent'), contains('level -20 dB')),
    );
  });
}
