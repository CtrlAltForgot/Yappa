import 'package:flutter_test/flutter_test.dart';
import 'package:yappa/data/voice_transport_service.dart';

void main() {
  test('media publication requires a ready non-failed frame cryptor', () {
    expect(
      mediaPublicationAllowed(localE2eeReady: false, e2eeFailed: false),
      false,
    );
    expect(
      mediaPublicationAllowed(localE2eeReady: true, e2eeFailed: true),
      false,
    );
    expect(
      mediaPublicationAllowed(localE2eeReady: false, e2eeFailed: true),
      false,
    );
    expect(
      mediaPublicationAllowed(localE2eeReady: true, e2eeFailed: false),
      true,
    );
  });

  group('publication gate', () {
    MediaPublicationGate joined() {
      final gate = MediaPublicationGate()..joinStarted();
      expect(gate.allowed, isFalse);
      expect(gate.localFrameEncrypted(), isTrue);
      expect(gate.allowed, isTrue);
      return gate;
    }

    test('nothing may be published before the first encrypted frame', () {
      final gate = MediaPublicationGate();
      expect(gate.allowed, isFalse);
      // A stray report outside a join proves nothing.
      expect(gate.localFrameEncrypted(), isFalse);
      expect(gate.allowed, isFalse);

      gate.joinStarted();
      // A key arriving while joining does not replace that first frame.
      gate.realKeyInstalled();
      expect(gate.allowed, isFalse);
      expect(gate.localFrameEncrypted(), isTrue);
      expect(gate.allowed, isTrue);
    });

    test('a key change after joining needs no new report from the cryptor', () {
      // The second person in a call gets the room key again whenever the
      // room changes. The cryptor stays silent because nothing went wrong,
      // and that silence must not be treated as a failure.
      final gate = joined();
      gate.realKeyInstalled();
      expect(gate.allowed, isTrue);
      expect(gate.failed, isFalse);
      expect(gate.localFrameEncrypted(), isFalse);
      expect(gate.allowed, isTrue);
    });

    test('rotation shuts the gate until the next real key', () {
      final gate = joined();
      gate.quarantineKeyInstalled();
      expect(gate.allowed, isFalse);
      expect(gate.failed, isFalse);
      // The cryptor happily encrypts with the throwaway key too.
      expect(gate.localFrameEncrypted(), isFalse);
      expect(gate.allowed, isFalse);
      gate.realKeyInstalled();
      expect(gate.allowed, isTrue);
    });

    test('a quarantine during the join keeps the gate shut', () {
      final gate = MediaPublicationGate()..joinStarted();
      gate.quarantineKeyInstalled();
      expect(gate.localFrameEncrypted(), isTrue);
      expect(gate.allowed, isFalse);
      gate.realKeyInstalled();
      expect(gate.allowed, isTrue);
    });

    test(
      'a failure stays shut through quarantine and reopens on a real key',
      () {
        final gate = joined();
        gate.fail();
        expect(gate.allowed, isFalse);
        expect(gate.failed, isTrue);
        gate.quarantineKeyInstalled();
        expect(gate.localFrameEncrypted(), isFalse);
        expect(gate.allowed, isFalse);
        expect(gate.failed, isTrue);
        gate.realKeyInstalled();
        expect(gate.allowed, isTrue);
        expect(gate.failed, isFalse);
      },
    );

    test('a failure while joining ends the wait for the first frame', () {
      final gate = MediaPublicationGate()..joinStarted();
      gate.fail();
      expect(gate.localFrameEncrypted(), isFalse);
      expect(gate.allowed, isFalse);
    });

    test('leaving resets everything', () {
      final gate = joined()..fail();
      gate.reset();
      expect(gate.failed, isFalse);
      expect(gate.ready, isFalse);
      expect(gate.allowed, isFalse);
    });
  });
}
