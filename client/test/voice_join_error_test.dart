import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:livekit_client/livekit_client.dart' as livekit;
import 'package:yappa/data/voice_transport_service.dart';

void main() {
  livekit.ConnectException connect(String msg, int status) =>
      livekit.ConnectException(
        msg,
        reason: livekit.ConnectionErrorReason.InternalError,
        statusCode: status,
      );

  test('an empty refusal names the status instead of a bare class name', () {
    final text = describeVoiceJoinError(connect('', 502));
    expect(text, contains('HTTP 502'));
    expect(text, isNot(contains('ConnectException')));
  });

  test('a token refusal says so', () {
    expect(
      describeVoiceJoinError(connect('invalid token', 401)),
      'The voice server refused the call: invalid token (HTTP 401).',
    );
  });

  test(
    'server errors, timeouts and ICE failures are retried, refusals not',
    () {
      expect(voiceJoinErrorIsTransient(connect('', 502)), isTrue);
      expect(voiceJoinErrorIsTransient(connect('no answer', 0)), isTrue);
      expect(
        voiceJoinErrorIsTransient(livekit.MediaConnectException()),
        isTrue,
      );
      expect(voiceJoinErrorIsTransient(TimeoutException('slow')), isTrue);
      expect(voiceJoinErrorIsTransient(connect('invalid token', 401)), isFalse);
      expect(voiceJoinErrorIsTransient(StateError('changed')), isFalse);
    },
  );
}
