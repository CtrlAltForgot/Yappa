import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app/theme.dart';
import '../../data/call_connection_stats.dart';
import '../../data/noise_suppression_controller.dart';

typedef CallConnectionSampler = Future<List<CallConnectionLine>> Function();

/// Reads the noise suppressor's line for the readout, null when it is off.
typedef NoiseSuppressionSampler = Future<String?> Function();

Future<String?> _sampleNoiseSuppression() async =>
    describeNoiseSuppression(await YappaNoiseSuppressionController.refresh());

/// Opens the call's connection readout. It samples every two seconds while
/// it is open and not at all once closed.
Future<void> showCallConnectionDialog({
  required BuildContext context,
  required CallConnectionSampler sample,
  required String Function(String peerId) nameFor,
}) {
  return showDialog<void>(
    context: context,
    builder: (context) =>
        CallConnectionDialog(sample: sample, nameFor: nameFor),
  );
}

class CallConnectionDialog extends StatefulWidget {
  final CallConnectionSampler sample;
  final String Function(String peerId) nameFor;
  final Duration every;
  final NoiseSuppressionSampler sampleNoiseSuppression;

  const CallConnectionDialog({
    super.key,
    required this.sample,
    required this.nameFor,
    this.every = const Duration(seconds: 2),
    this.sampleNoiseSuppression = _sampleNoiseSuppression,
  });

  @override
  State<CallConnectionDialog> createState() => _CallConnectionDialogState();
}

class _CallConnectionDialogState extends State<CallConnectionDialog> {
  Timer? _timer;
  List<CallConnectionLine>? _lines;
  String? _noiseLine;
  bool _sampling = false;
  bool _copied = false;

  @override
  void initState() {
    super.initState();
    unawaited(_refresh());
    _timer = Timer.periodic(widget.every, (_) => unawaited(_refresh()));
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _refresh() async {
    if (_sampling) return;
    _sampling = true;
    try {
      final lines = await widget.sample();
      String? noiseLine;
      try {
        noiseLine = await widget.sampleNoiseSuppression();
      } catch (_) {}
      if (mounted) {
        setState(() {
          _lines = lines;
          _noiseLine = noiseLine;
        });
      }
    } catch (_) {
    } finally {
      _sampling = false;
    }
  }

  Future<void> _copy() async {
    final lines = _lines;
    if (lines == null) return;
    final noiseLine = _noiseLine;
    final text = describeCallConnection(lines, widget.nameFor);
    await Clipboard.setData(
      ClipboardData(text: noiseLine == null ? text : '$text\n$noiseLine'),
    );
    if (!mounted) return;
    setState(() => _copied = true);
    Future<void>.delayed(const Duration(seconds: 2), () {
      if (mounted) setState(() => _copied = false);
    });
  }

  @override
  Widget build(BuildContext context) {
    final lines = _lines;
    return Dialog(
      backgroundColor: Colors.transparent,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 460),
        child: Container(
          padding: const EdgeInsets.fromLTRB(22, 20, 22, 16),
          decoration: yappaPanelDecoration(),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text(
                'Call connection',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
              ),
              const SizedBox(height: 4),
              Text(
                'Updated every two seconds. Packet loss or "patched" audio '
                'is what makes a voice sound choppy.',
                style: TextStyle(
                  color: NewChatColors.textMuted,
                  fontSize: 12.5,
                ),
              ),
              const SizedBox(height: 14),
              AnimatedSwitcher(
                duration: const Duration(milliseconds: 250),
                child: lines == null
                    ? const Padding(
                        key: ValueKey('loading'),
                        padding: EdgeInsets.all(18),
                        child: Center(
                          child: SizedBox(
                            width: 22,
                            height: 22,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          ),
                        ),
                      )
                    : Column(
                        key: const ValueKey('lines'),
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          if (lines.isEmpty)
                            Text(
                              'Nothing to measure yet.',
                              style: TextStyle(color: NewChatColors.textMuted),
                            ),
                          for (final line in lines)
                            _LineCard(
                              title: line.peerId == null
                                  ? 'Your microphone, to the server'
                                  : '${widget.nameFor(line.peerId!)}, to you',
                              rates: line.rates,
                              sending: line.peerId == null,
                            ),
                          if (_noiseLine != null)
                            Padding(
                              key: const ValueKey('call-connection-noise'),
                              padding: const EdgeInsets.only(top: 4),
                              child: Text(
                                _noiseLine!,
                                style: TextStyle(
                                  color: NewChatColors.textMuted,
                                  fontSize: 12.5,
                                ),
                              ),
                            ),
                        ],
                      ),
              ),
              const SizedBox(height: 8),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  TextButton.icon(
                    key: const ValueKey('call-connection-copy'),
                    onPressed: lines == null ? null : _copy,
                    icon: Icon(
                      _copied ? Icons.check_rounded : Icons.copy_rounded,
                      size: 16,
                    ),
                    label: Text(_copied ? 'Copied' : 'Copy'),
                  ),
                  const SizedBox(width: 6),
                  TextButton(
                    onPressed: () => Navigator.of(context).pop(),
                    child: const Text('Close'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _LineCard extends StatelessWidget {
  final String title;
  final CallAudioRates rates;
  final bool sending;

  const _LineCard({
    required this.title,
    required this.rates,
    required this.sending,
  });

  static String _n(double? value, String unit, {int digits = 0}) =>
      value == null ? '–' : '${value.toStringAsFixed(digits)} $unit';

  @override
  Widget build(BuildContext context) {
    final choppy = rates.looksChoppy;
    final accent = choppy ? const Color(0xFFFFB454) : const Color(0xFF54D17A);
    final facts = <(String, String)>[
      ('Route', callRouteLabel(rates.route)),
      ('Ping', _n(rates.roundTripMs, 'ms')),
      ('Lost', _n(rates.lossPercent, '%', digits: 1)),
      if (sending)
        ('Listeners lost', _n(rates.listenerLossPercent, '%', digits: 1)),
      if (!sending) ('Patched', _n(rates.concealedPercent, '%', digits: 1)),
      if (!sending) ('Jitter', _n(rates.jitterMs, 'ms')),
      if (!sending) ('Buffer', _n(rates.jitterBufferMs, 'ms')),
      (sending ? 'Sending' : 'Receiving', _n(rates.kbps, 'kbit/s')),
      if (sending) ('Encoder asked', _n(rates.targetKbps, 'kbit/s')),
      (
        'Level',
        rates.levelDb == null
            ? '–'
            : rates.levelDb! <= -90
            ? 'silent'
            : _n(rates.levelDb, 'dB'),
      ),
    ];
    return AnimatedContainer(
      duration: const Duration(milliseconds: 300),
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(16),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [accent.withValues(alpha: 0.12), const Color(0x0DFFFFFF)],
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 8,
                height: 8,
                decoration: BoxDecoration(
                  color: accent,
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  title,
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 16,
            runSpacing: 6,
            children: [
              for (final (label, value) in facts)
                Text.rich(
                  TextSpan(
                    children: [
                      TextSpan(
                        text: '$label ',
                        style: TextStyle(color: NewChatColors.textMuted),
                      ),
                      TextSpan(
                        text: value,
                        style: const TextStyle(
                          fontWeight: FontWeight.w600,
                          fontFeatures: [FontFeature.tabularFigures()],
                        ),
                      ),
                    ],
                  ),
                  style: const TextStyle(fontSize: 12.5),
                ),
            ],
          ),
        ],
      ),
    );
  }
}
