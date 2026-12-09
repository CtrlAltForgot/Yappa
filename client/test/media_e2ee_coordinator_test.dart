import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yappa/data/media_device_identity_service.dart';
import 'package:yappa/data/media_e2ee_coordinator.dart';
import 'package:yappa/data/media_key_envelope.dart';
import 'package:yappa/data/media_room_state.dart';
import 'package:yappa/data/secret_storage.dart';
import 'package:yappa/data/yuid_identity_service.dart';

class _MemorySecretStorage implements SecretStorage {
  final Map<String, String> values = {};

  @override
  Future<void> delete(String key) async => values.remove(key);

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String value) async {
    values[key] = value;
  }
}

Future<MediaDevicePublicIdentity> _publicIdentity({
  required String serverId,
  required String username,
  required String nonce,
  required MediaDeviceIdentityService deviceService,
  required YuidIdentityService yuidService,
}) async {
  final device = await deviceService.getOrCreateIdentity();
  final yuid = await yuidService.getOrCreateIdentity();
  final authorization = await yuidService.signMediaDeviceAuthorization(
    serverId: serverId,
    username: username,
    nonce: nonce,
    deviceId: device.deviceId,
    mediaPublicKey: device.publicKeyBase64Url,
  );
  return MediaDevicePublicIdentity(
    id: device.deviceId,
    userId: username,
    publicKey: device.publicKeyBase64Url,
    yuidAuthorizationSignature: authorization,
    authorizationNonce: nonce,
    authorizedUsername: username,
    username: username,
    yuid: yuid.yuid,
    yuidPublicKey: yuid.publicKeyBase64Url,
  );
}

Future<MediaE2eeSessionKey> _waitForEpoch(
  MediaE2eeCoordinator coordinator,
  int epoch,
) async {
  for (var attempt = 0; attempt < 100; attempt += 1) {
    final key = coordinator.sessionKey;
    if (key != null && key.epoch == epoch) return key;
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  throw TimeoutException('Coordinator did not reach epoch $epoch.');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'two verified devices share and rotate a client-owned room key',
    () async {
      SharedPreferences.setMockInitialValues({});
      const serverId = 'node_coordinator_test';
      const channelId = '7';
      final firstDeviceService = MediaDeviceIdentityService(
        secretStorage: _MemorySecretStorage(),
      );
      final secondDeviceService = MediaDeviceIdentityService(
        secretStorage: _MemorySecretStorage(),
      );
      final firstYuidService = YuidIdentityService(
        secretStorage: _MemorySecretStorage(),
      );
      final secondYuidService = YuidIdentityService(
        secretStorage: _MemorySecretStorage(),
      );
      final firstPublic = await _publicIdentity(
        serverId: serverId,
        username: 'first',
        nonce: 'AAAAAAAAAAAAAAAAAAAAAA',
        deviceService: firstDeviceService,
        yuidService: firstYuidService,
      );
      final secondPublic = await _publicIdentity(
        serverId: serverId,
        username: 'second',
        nonce: 'BBBBBBBBBBBBBBBBBBBBBB',
        deviceService: secondDeviceService,
        yuidService: secondYuidService,
      );

      late MediaE2eeCoordinator first;
      late MediaE2eeCoordinator second;
      final errors = <Object>[];
      final installedEpochs = <int>[];
      Future<void> deliver(MediaKeyEnvelope envelope) async {
        if (envelope.recipientDeviceId == firstPublic.id) {
          first.handleEnvelope(envelope);
        } else if (envelope.recipientDeviceId == secondPublic.id) {
          second.handleEnvelope(envelope);
        } else {
          throw StateError('Unknown test recipient.');
        }
      }

      first = MediaE2eeCoordinator(
        deviceIdentity: firstDeviceService,
        yuidIdentity: firstYuidService,
        sendEnvelope: deliver,
        onKeyChanged: (key, _) async => installedEpochs.add(key.epoch),
        onKeyUnavailable: (_, _) async {},
        onError: errors.add,
        onStatusChanged: (_) {},
      );
      second = MediaE2eeCoordinator(
        deviceIdentity: secondDeviceService,
        yuidIdentity: secondYuidService,
        sendEnvelope: deliver,
        onKeyChanged: (key, _) async => installedEpochs.add(key.epoch),
        onKeyUnavailable: (_, _) async {},
        onError: errors.add,
        onStatusChanged: (_) {},
      );
      await first.begin(serverId: serverId, channelId: channelId);
      await second.begin(serverId: serverId, channelId: channelId);

      final devices = [firstPublic, secondPublic]
        ..sort((first, second) => first.id.compareTo(second.id));
      final state = MediaRoomState(
        protocol: 'yappa-media-room-v1',
        serverId: serverId,
        channelId: channelId,
        epoch: 1,
        membershipSequence: 1,
        leaderDeviceId: devices.first.id,
        devices: devices,
      );
      first.handleRoomState(state);
      second.handleRoomState(state);
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(errors, isEmpty);
      final firstKey = await first.waitForKey();
      final secondKey = await second.waitForKey();
      expect(firstKey.bytes, secondKey.bytes);
      expect(firstKey.keyIndex, 1);
      expect(errors, isEmpty);

      final remaining = devices.first.id == firstPublic.id ? first : second;
      final removed = devices.first.id == firstPublic.id ? second : first;
      final previousBytes = [...remaining.sessionKey!.bytes];
      removed.end();
      remaining.handleRoomState(
        MediaRoomState(
          protocol: 'yappa-media-room-v1',
          serverId: serverId,
          channelId: channelId,
          epoch: 2,
          membershipSequence: 2,
          leaderDeviceId: devices.first.id,
          devices: [devices.first],
        ),
      );
      final rotatedKey = await _waitForEpoch(remaining, 2);
      expect(rotatedKey.bytes, isNot(equals(previousBytes)));
      expect(rotatedKey.keyIndex, 2);
      expect(installedEpochs, containsAll(<int>[1, 2]));
      expect(errors, isEmpty);

      remaining.end();
    },
  );

  test(
    'a join that starts waiting before the room state is handled gets its key',
    () async {
      // The server sends the room state and the reply to the join together.
      // When the join began waiting first, the coordinator used to swap in a
      // new completer and the join timed out with the key already in hand.
      SharedPreferences.setMockInitialValues({});
      const serverId = 'node_wait_race_test';
      const channelId = '11';
      final deviceService = MediaDeviceIdentityService(
        secretStorage: _MemorySecretStorage(),
      );
      final yuidService = YuidIdentityService(
        secretStorage: _MemorySecretStorage(),
      );
      final public = await _publicIdentity(
        serverId: serverId,
        username: 'racer',
        nonce: 'DDDDDDDDDDDDDDDDDDDDDD',
        deviceService: deviceService,
        yuidService: yuidService,
      );
      final errors = <Object>[];
      final coordinator = MediaE2eeCoordinator(
        deviceIdentity: deviceService,
        yuidIdentity: yuidService,
        sendEnvelope: (_) async {},
        onKeyChanged: (_, _) async {},
        onKeyUnavailable: (_, _) async {},
        onError: errors.add,
        onStatusChanged: (_) {},
      );
      await coordinator.begin(serverId: serverId, channelId: channelId);

      final waiting = coordinator.waitForKey(
        timeout: const Duration(seconds: 3),
      );
      coordinator.handleRoomState(
        MediaRoomState(
          protocol: 'yappa-media-room-v1',
          serverId: serverId,
          channelId: channelId,
          epoch: 1,
          membershipSequence: 1,
          leaderDeviceId: public.id,
          devices: [public],
        ),
      );

      final key = await waiting;
      expect(key.epoch, 1);
      expect(key.bytes, coordinator.sessionKey!.bytes);
      expect(errors, isEmpty);

      // A later rotation still gives later waiters the new key.
      coordinator.handleRoomState(
        MediaRoomState(
          protocol: 'yappa-media-room-v1',
          serverId: serverId,
          channelId: channelId,
          epoch: 2,
          membershipSequence: 2,
          leaderDeviceId: public.id,
          devices: [public],
        ),
      );
      final rotated = await _waitForEpoch(coordinator, 2);
      expect((await coordinator.waitForKey()).epoch, 2);
      expect(rotated.bytes, isNot(equals(key.bytes)));
      expect(errors, isEmpty);
      coordinator.end();
    },
  );

  test('someone joining later is covered by the key on every device', () async {
    SharedPreferences.setMockInitialValues({});
    const serverId = 'node_late_join_test';
    const channelId = '12';
    final firstDeviceService = MediaDeviceIdentityService(
      secretStorage: _MemorySecretStorage(),
    );
    final secondDeviceService = MediaDeviceIdentityService(
      secretStorage: _MemorySecretStorage(),
    );
    final firstYuidService = YuidIdentityService(
      secretStorage: _MemorySecretStorage(),
    );
    final secondYuidService = YuidIdentityService(
      secretStorage: _MemorySecretStorage(),
    );
    final firstPublic = await _publicIdentity(
      serverId: serverId,
      username: 'first',
      nonce: 'EEEEEEEEEEEEEEEEEEEEEE',
      deviceService: firstDeviceService,
      yuidService: firstYuidService,
    );
    final secondPublic = await _publicIdentity(
      serverId: serverId,
      username: 'second',
      nonce: 'FFFFFFFFFFFFFFFFFFFFFF',
      deviceService: secondDeviceService,
      yuidService: secondYuidService,
    );
    final devices = [firstPublic, secondPublic]
      ..sort((first, second) => first.id.compareTo(second.id));
    // The leader is whoever sorts first; they are in the room alone, and
    // the other person joins afterwards without the epoch changing.
    final leaderIsFirst = devices.first.id == firstPublic.id;
    final leaderPublic = devices.first;

    late MediaE2eeCoordinator leader;
    late MediaE2eeCoordinator joiner;
    final errors = <Object>[];
    final leaderInstalls = <List<String>>[];
    final joinerInstalls = <List<String>>[];
    Future<void> deliver(MediaKeyEnvelope envelope) async {
      if (envelope.recipientDeviceId == leaderPublic.id) {
        leader.handleEnvelope(envelope);
      } else {
        joiner.handleEnvelope(envelope);
      }
    }

    leader = MediaE2eeCoordinator(
      deviceIdentity: leaderIsFirst ? firstDeviceService : secondDeviceService,
      yuidIdentity: leaderIsFirst ? firstYuidService : secondYuidService,
      sendEnvelope: deliver,
      onKeyChanged: (_, participants) async => leaderInstalls.add(participants),
      onKeyUnavailable: (_, _) async {},
      onError: errors.add,
      onStatusChanged: (_) {},
    );
    joiner = MediaE2eeCoordinator(
      deviceIdentity: leaderIsFirst ? secondDeviceService : firstDeviceService,
      yuidIdentity: leaderIsFirst ? secondYuidService : firstYuidService,
      sendEnvelope: deliver,
      onKeyChanged: (_, participants) async => joinerInstalls.add(participants),
      onKeyUnavailable: (_, _) async {},
      onError: errors.add,
      onStatusChanged: (_) {},
    );

    await leader.begin(serverId: serverId, channelId: channelId);
    leader.handleRoomState(
      MediaRoomState(
        protocol: 'yappa-media-room-v1',
        serverId: serverId,
        channelId: channelId,
        epoch: 1,
        membershipSequence: 1,
        leaderDeviceId: leaderPublic.id,
        devices: [leaderPublic],
      ),
    );
    final leaderKey = await leader.waitForKey();
    expect(leaderInstalls, [
      [leaderPublic.id],
    ]);

    // The joiner starts waiting before its copy of the room state lands,
    // exactly as a real join does.
    await joiner.begin(serverId: serverId, channelId: channelId);
    final joinerWaiting = joiner.waitForKey(
      timeout: const Duration(seconds: 3),
    );
    final shared = MediaRoomState(
      protocol: 'yappa-media-room-v1',
      serverId: serverId,
      channelId: channelId,
      epoch: 1,
      membershipSequence: 2,
      leaderDeviceId: leaderPublic.id,
      devices: devices,
    );
    leader.handleRoomState(shared);
    joiner.handleRoomState(shared);

    final joinerKey = await joinerWaiting;
    expect(joinerKey.bytes, leaderKey.bytes);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    final everyone = devices.map((device) => device.id).toList();
    // The leader now holds the key for the newcomer too.
    expect(leaderInstalls.last, everyone);
    expect(joinerInstalls.last, everyone);
    expect(leader.status, MediaE2eeStatus.encrypted);
    expect(joiner.status, MediaE2eeStatus.encrypted);
    expect(errors, isEmpty);

    leader.end();
    joiner.end();
  });

  test(
    'enhanced channels never hand an existing key to a late arrival',
    () async {
      SharedPreferences.setMockInitialValues({});
      const serverId = 'node_enhanced_test';
      const channelId = '9';
      final services = [
        for (var index = 0; index < 2; index += 1)
          (
            device: MediaDeviceIdentityService(
              secretStorage: _MemorySecretStorage(),
            ),
            yuid: YuidIdentityService(secretStorage: _MemorySecretStorage()),
          ),
      ];
      final identities = <MediaDevicePublicIdentity>[
        for (var index = 0; index < 2; index += 1)
          await _publicIdentity(
            serverId: serverId,
            username: 'member$index',
            nonce: index == 0
                ? 'AAAAAAAAAAAAAAAAAAAAAA'
                : 'BBBBBBBBBBBBBBBBBBBBBB',
            deviceService: services[index].device,
            yuidService: services[index].yuid,
          ),
      ];
      final leaderIndex = identities[0].id.compareTo(identities[1].id) < 0
          ? 0
          : 1;
      final leaderIdentity = identities[leaderIndex];
      final joinerIdentity = identities[1 - leaderIndex];

      var enhanced = true;
      var joinerListening = true;
      final errors = <Object>[];
      final sent = <MediaKeyEnvelope>[];
      late MediaE2eeCoordinator joiner;
      final leader = MediaE2eeCoordinator(
        deviceIdentity: services[leaderIndex].device,
        yuidIdentity: services[leaderIndex].yuid,
        sendEnvelope: (envelope) async {
          sent.add(envelope);
          if (joinerListening) joiner.handleEnvelope(envelope);
        },
        onKeyChanged: (_, _) async {},
        onKeyUnavailable: (_, _) async {},
        onError: errors.add,
        onStatusChanged: (_) {},
        freshKeyForEveryJoin: (id) => id == channelId && enhanced,
      );
      joiner = MediaE2eeCoordinator(
        deviceIdentity: services[1 - leaderIndex].device,
        yuidIdentity: services[1 - leaderIndex].yuid,
        sendEnvelope: (_) async {},
        onKeyChanged: (_, _) async {},
        onKeyUnavailable: (_, _) async {},
        onError: errors.add,
        onStatusChanged: (_) {},
      );
      MediaRoomState room(int epoch, int sequence, bool both) => MediaRoomState(
        protocol: 'yappa-media-room-v1',
        serverId: serverId,
        channelId: channelId,
        epoch: epoch,
        membershipSequence: sequence,
        leaderDeviceId: leaderIdentity.id,
        devices: both ? [leaderIdentity, joinerIdentity] : [leaderIdentity],
      );

      await leader.begin(serverId: serverId, channelId: channelId);
      leader.handleRoomState(room(1, 1, false));
      final aloneKey = [...(await _waitForEpoch(leader, 1)).bytes];

      // A server that adds someone without starting a new epoch gets nothing
      // for them: the key that covered the earlier audio stays where it was.
      await joiner.begin(serverId: serverId, channelId: channelId);
      leader.handleRoomState(room(1, 2, true));
      joiner.handleRoomState(room(1, 2, true));
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(sent, isEmpty);
      expect(joiner.sessionKey, isNull);
      expect(leader.sessionKey!.bytes, aloneKey);

      // The new epoch the server is meant to start brings a new key for both.
      leader.handleRoomState(room(2, 2, true));
      joiner.handleRoomState(room(2, 2, true));
      final sharedKey = await _waitForEpoch(joiner, 2);
      expect(sent, hasLength(1));
      expect(sent.single.recipientDeviceId, joinerIdentity.id);
      expect(sharedKey.bytes, leader.sessionKey!.bytes);
      expect(sharedKey.bytes, isNot(equals(aloneKey)));

      // An ordinary channel keeps the earlier behaviour: the current key is
      // handed to whoever joins.
      enhanced = false;
      joinerListening = false;
      sent.clear();
      leader.handleRoomState(room(3, 3, false));
      await _waitForEpoch(leader, 3);
      leader.handleRoomState(room(3, 4, true));
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(sent, hasLength(1));
      expect(errors, isEmpty);

      leader.end();
      joiner.end();
    },
  );

  test('key slots stay inside the native key ring', () {
    expect(mediaKeyRingSize, 16);
    // Epochs that fit keep the slot the earlier rule gave them.
    for (var epoch = 1; epoch < 16; epoch += 1) {
      expect(mediaKeyIndexForEpoch(epoch), epoch % 256);
    }
    expect(mediaKeyIndexForEpoch(16), 0);
    expect(mediaKeyIndexForEpoch(17), 1);
    expect(mediaKeyIndexForEpoch(255), 15);
    for (var epoch = 1; epoch < 2000; epoch += 1) {
      expect(mediaKeyIndexForEpoch(epoch), lessThan(mediaKeyRingSize));
    }
  });

  test(
    'a long-lived room wraps its key slot and can reinstall its key',
    () async {
      SharedPreferences.setMockInitialValues({});
      const serverId = 'node_reinstall_test';
      const channelId = '9';
      final deviceService = MediaDeviceIdentityService(
        secretStorage: _MemorySecretStorage(),
      );
      final yuidService = YuidIdentityService(
        secretStorage: _MemorySecretStorage(),
      );
      final public = await _publicIdentity(
        serverId: serverId,
        username: 'solo',
        nonce: 'CCCCCCCCCCCCCCCCCCCCCC',
        deviceService: deviceService,
        yuidService: yuidService,
      );
      final errors = <Object>[];
      final installs = <(int, List<int>, List<String>)>[];
      final quarantinedSlots = <int>[];
      final coordinator = MediaE2eeCoordinator(
        deviceIdentity: deviceService,
        yuidIdentity: yuidService,
        sendEnvelope: (_) async {},
        onKeyChanged: (key, participants) async {
          installs.add((key.keyIndex, [...key.bytes], participants));
        },
        onKeyUnavailable: (slot, _) async => quarantinedSlots.add(slot),
        onError: errors.add,
        onStatusChanged: (_) {},
      );

      // Nothing to reinstall before a room key exists.
      coordinator.reinstallCurrentKey();
      await coordinator.begin(serverId: serverId, channelId: channelId);
      coordinator.reinstallCurrentKey();
      expect(installs, isEmpty);

      coordinator.handleRoomState(
        MediaRoomState(
          protocol: 'yappa-media-room-v1',
          serverId: serverId,
          channelId: channelId,
          epoch: 17,
          membershipSequence: 1,
          leaderDeviceId: public.id,
          devices: [public],
        ),
      );
      final key = await _waitForEpoch(coordinator, 17);
      expect(key.keyIndex, 1);
      expect(quarantinedSlots, [1]);
      expect(installs, hasLength(1));

      coordinator.reinstallCurrentKey();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(installs, hasLength(2));
      expect(installs[1].$1, 1);
      expect(installs[1].$2, installs[0].$2);
      expect(installs[1].$3, [public.id]);
      expect(coordinator.status, MediaE2eeStatus.encrypted);
      expect(errors, isEmpty);

      coordinator.end();
      coordinator.reinstallCurrentKey();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(installs, hasLength(2));
    },
  );

  test('leaving a room cancels an in-flight key installation', () async {
    SharedPreferences.setMockInitialValues({});
    const serverId = 'node_generation_test';
    const channelId = '9';
    final deviceService = MediaDeviceIdentityService(
      secretStorage: _MemorySecretStorage(),
    );
    final yuidService = YuidIdentityService(
      secretStorage: _MemorySecretStorage(),
    );
    final publicIdentity = await _publicIdentity(
      serverId: serverId,
      username: 'leader',
      nonce: 'CCCCCCCCCCCCCCCCCCCCCC',
      deviceService: deviceService,
      yuidService: yuidService,
    );
    final quarantineStarted = Completer<void>();
    final releaseQuarantine = Completer<void>();
    final installedKeys = <MediaE2eeSessionKey>[];
    final errors = <Object>[];
    final coordinator = MediaE2eeCoordinator(
      deviceIdentity: deviceService,
      yuidIdentity: yuidService,
      sendEnvelope: (_) async {},
      onKeyChanged: (key, _) async => installedKeys.add(key),
      onKeyUnavailable: (_, _) async {
        quarantineStarted.complete();
        await releaseQuarantine.future;
      },
      onError: errors.add,
      onStatusChanged: (_) {},
    );
    await coordinator.begin(serverId: serverId, channelId: channelId);
    coordinator.handleRoomState(
      MediaRoomState(
        protocol: 'yappa-media-room-v1',
        serverId: serverId,
        channelId: channelId,
        epoch: 1,
        membershipSequence: 1,
        leaderDeviceId: publicIdentity.id,
        devices: [publicIdentity],
      ),
    );
    await quarantineStarted.future;

    coordinator.end();
    releaseQuarantine.complete();
    await Future<void>.delayed(const Duration(milliseconds: 20));

    expect(coordinator.status, MediaE2eeStatus.idle);
    expect(coordinator.sessionKey, isNull);
    expect(installedKeys, isEmpty);
    expect(errors, isEmpty);
  });

  test(
    'coordination failure clears keys and invokes fail-closed quarantine',
    () async {
      SharedPreferences.setMockInitialValues({});
      const serverId = 'node_failure_test';
      const channelId = '11';
      final deviceService = MediaDeviceIdentityService(
        secretStorage: _MemorySecretStorage(),
      );
      final yuidService = YuidIdentityService(
        secretStorage: _MemorySecretStorage(),
      );
      final publicIdentity = await _publicIdentity(
        serverId: serverId,
        username: 'failureleader',
        nonce: 'DDDDDDDDDDDDDDDDDDDDDD',
        deviceService: deviceService,
        yuidService: yuidService,
      );
      final errors = <Object>[];
      var quarantines = 0;
      final coordinator = MediaE2eeCoordinator(
        deviceIdentity: deviceService,
        yuidIdentity: yuidService,
        sendEnvelope: (_) async {},
        onKeyChanged: (_, _) async {},
        onKeyUnavailable: (_, _) async {
          quarantines += 1;
        },
        onError: errors.add,
        onStatusChanged: (_) {},
      );
      await coordinator.begin(serverId: serverId, channelId: channelId);
      coordinator.handleRoomState(
        MediaRoomState(
          protocol: 'yappa-media-room-v1',
          serverId: serverId,
          channelId: channelId,
          epoch: 1,
          membershipSequence: 1,
          leaderDeviceId: publicIdentity.id,
          devices: [publicIdentity],
        ),
      );
      for (var attempt = 0; attempt < 100; attempt += 1) {
        if (coordinator.status == MediaE2eeStatus.encrypted ||
            coordinator.status == MediaE2eeStatus.failed) {
          break;
        }
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(errors, isEmpty, reason: errors.join('\n'));
      final installed = await coordinator.waitForKey();
      expect(installed.bytes, isNot(everyElement(0)));
      expect(quarantines, 1);

      coordinator.handleRoomState(
        MediaRoomState(
          protocol: 'yappa-media-room-v1',
          serverId: serverId,
          channelId: channelId,
          epoch: 1,
          membershipSequence: 0,
          leaderDeviceId: publicIdentity.id,
          devices: [publicIdentity],
        ),
      );
      for (var attempt = 0; attempt < 100; attempt += 1) {
        if (coordinator.status == MediaE2eeStatus.failed) break;
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }

      expect(coordinator.status, MediaE2eeStatus.failed);
      expect(coordinator.sessionKey, isNull);
      expect(installed.bytes, everyElement(0));
      expect(quarantines, 2);
      expect(errors, isNotEmpty);
      await expectLater(
        coordinator.waitForKey(),
        throwsA(
          isA<StateError>().having(
            (error) => error.message,
            'message',
            contains('room-state verification failed'),
          ),
        ),
      );
      coordinator.end();
    },
  );
}
