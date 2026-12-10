import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:yappa/data/mls_delivery_models.dart';
import 'package:yappa/data/mls_event_store.dart';
import 'package:yappa/data/secret_storage.dart';

class _MemorySecrets implements SecretStorage {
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

MlsApplicationEvent _event() => MlsApplicationEvent(
  serverSequence: 1,
  epoch: 0,
  eventId: 'a' * 22,
  channelId: '1',
  kind: EncryptedApplicationEventKind.message,
  targetEventId: null,
  createdAt: DateTime.utc(2026),
  body: const {'content': 'encrypted locally'},
  senderCredential: Uint8List.fromList([1, 2, 3]),
  senderSignaturePublicKey: Uint8List.fromList(List<int>.filled(32, 4)),
);

MlsApplicationEvent _historyEvent({
  required int sequence,
  required String eventId,
  EncryptedApplicationEventKind kind = EncryptedApplicationEventKind.message,
  String? targetEventId,
  Map<String, dynamic> body = const {'content': 'recovered'},
  int credential = 7,
}) => MlsApplicationEvent(
  serverSequence: sequence,
  epoch: 2,
  eventId: eventId,
  channelId: '1',
  kind: kind,
  targetEventId: targetEventId,
  createdAt: DateTime.utc(2026, 7, 28, 12, sequence),
  body: body,
  senderCredential: Uint8List.fromList([credential]),
  senderSignaturePublicKey: Uint8List.fromList(
    List<int>.filled(32, credential),
  ),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'encrypted MLS history survives restart and rejects tampering',
    () async {
      final root = await Directory.systemTemp.createTemp('yappa-mls-events-');
      final secrets = _MemorySecrets();
      addTearDown(() => root.delete(recursive: true));
      final first = await MlsEventStore.open(
        serverId: 'server-id',
        deviceId: 'device_${'d' * 24}',
        channelId: '1',
        secretStorage: secrets,
        supportDirectory: () async => root,
      );
      await first.apply(_event(), senderIsOwner: false);
      await first.close();

      final restored = await MlsEventStore.open(
        serverId: 'server-id',
        deviceId: 'device_${'d' * 24}',
        channelId: '1',
        secretStorage: secrets,
        supportDirectory: () async => root,
      );
      expect(restored.events.single.body['content'], 'encrypted locally');
      await restored.close();

      final file = root
          .listSync(recursive: true)
          .whereType<File>()
          .singleWhere((item) => item.path.endsWith('events.v1.journal'));
      final bytes = await file.readAsBytes();
      bytes[bytes.length - 20] ^= 1;
      await file.writeAsBytes(bytes, flush: true);
      expect(
        () => MlsEventStore.open(
          serverId: 'server-id',
          deviceId: 'device_${'d' * 24}',
          channelId: '1',
          secretStorage: secrets,
          supportDirectory: () async => root,
        ),
        throwsA(isA<FormatException>()),
      );
    },
  );

  test('exports and atomically merges authenticated recovery records', () async {
    final root = await Directory.systemTemp.createTemp('yappa-mls-recovery-');
    final secrets = _MemorySecrets();
    addTearDown(() => root.delete(recursive: true));
    final source = await MlsEventStore.open(
      serverId: 'server-id',
      deviceId: 'device_${'s' * 24}',
      channelId: '1',
      secretStorage: secrets,
      supportDirectory: () async => root,
    );
    final originalId = 'm' * 22;
    await source.apply(
      _historyEvent(sequence: 1, eventId: originalId),
      senderIsOwner: false,
    );
    await source.apply(
      _historyEvent(
        sequence: 3,
        eventId: 'e' * 22,
        kind: EncryptedApplicationEventKind.edit,
        targetEventId: originalId,
        body: const {'content': 'edited after recovery'},
      ),
      senderIsOwner: false,
    );
    final records = source.exportRecoveryRecords(
      firstServerSequence: 1,
      lastServerSequence: 3,
    );
    await source.close();

    final destination = await MlsEventStore.open(
      serverId: 'server-id',
      deviceId: 'device_${'d' * 24}',
      channelId: '1',
      secretStorage: secrets,
      supportDirectory: () async => root,
    );
    const receipt = MlsHistoryRecoveryReceipt(
      transferId: 'recovery_abcdefghijklmnopqrstuv',
      manifestSha256:
          '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef',
      sourceDeviceId: 'device_ssssssssssssssssssssssss',
      destinationDeviceId: 'device_dddddddddddddddddddddddd',
      firstServerSequence: 1,
      lastServerSequence: 3,
      eventCount: 2,
    );
    var authorizationChecks = 0;
    expect(
      await destination.mergeRecoveryRecords(
        canonicalRecords: records,
        receipt: receipt,
        authorizeSender: (event) async {
          authorizationChecks += 1;
          return const MlsRecoveredSenderAuthorization(
            authorized: true,
            senderIsOwner: false,
          );
        },
      ),
      isTrue,
    );
    expect(authorizationChecks, 2);
    expect(destination.events.map((event) => event.serverSequence), [1, 3]);
    expect(destination.recoveryReceipts.single.transferId, receipt.transferId);
    expect(
      await destination.mergeRecoveryRecords(
        canonicalRecords: records,
        receipt: receipt,
        authorizeSender: (_) async =>
            throw StateError('Exact replay must not be reprocessed.'),
      ),
      isFalse,
    );
    await expectLater(
      destination.mergeRecoveryRecords(
        canonicalRecords: records,
        receipt: const MlsHistoryRecoveryReceipt(
          transferId: 'recovery_abcdefghijklmnopqrstuv',
          manifestSha256:
              'abcdef0123456789abcdef0123456789abcdef0123456789abcdef0123456789',
          sourceDeviceId: 'device_ssssssssssssssssssssssss',
          destinationDeviceId: 'device_dddddddddddddddddddddddd',
          firstServerSequence: 1,
          lastServerSequence: 3,
          eventCount: 2,
        ),
        authorizeSender: (_) async =>
            throw StateError('Conflicting replay must fail first.'),
      ),
      throwsA(isA<FormatException>()),
    );
    expect(destination.events, hasLength(2));
    expect(destination.recoveryReceipts, hasLength(1));
    await destination.close();

    final restored = await MlsEventStore.open(
      serverId: 'server-id',
      deviceId: 'device_${'d' * 24}',
      channelId: '1',
      secretStorage: secrets,
      supportDirectory: () async => root,
    );
    expect(restored.events, hasLength(2));
    expect(
      restored.recoveryReceipts.single.manifestSha256,
      receipt.manifestSha256,
    );
    await restored.close();
  });

  test('rejects conflicting overlap without a partial merge', () async {
    final root = await Directory.systemTemp.createTemp(
      'yappa-mls-recovery-overlap-',
    );
    final secrets = _MemorySecrets();
    addTearDown(() => root.delete(recursive: true));
    final source = await MlsEventStore.open(
      serverId: 'server-id',
      deviceId: 'device_${'s' * 24}',
      channelId: '1',
      secretStorage: secrets,
      supportDirectory: () async => root,
    );
    await source.apply(
      _historyEvent(sequence: 1, eventId: 's' * 22),
      senderIsOwner: false,
    );
    final records = source.exportRecoveryRecords(
      firstServerSequence: 1,
      lastServerSequence: 1,
    );

    final destination = await MlsEventStore.open(
      serverId: 'server-id',
      deviceId: 'device_${'d' * 24}',
      channelId: '1',
      secretStorage: secrets,
      supportDirectory: () async => root,
    );
    await destination.apply(
      _historyEvent(sequence: 1, eventId: 'd' * 22),
      senderIsOwner: false,
    );
    await expectLater(
      destination.mergeRecoveryRecords(
        canonicalRecords: records,
        receipt: const MlsHistoryRecoveryReceipt(
          transferId: 'recovery_zyxwvutsrqponmlkjihgfe',
          manifestSha256:
              'abcdef0123456789abcdef0123456789abcdef0123456789abcdef0123456789',
          sourceDeviceId: 'device_ssssssssssssssssssssssss',
          destinationDeviceId: 'device_dddddddddddddddddddddddd',
          firstServerSequence: 1,
          lastServerSequence: 1,
          eventCount: 1,
        ),
        authorizeSender: (_) async => const MlsRecoveredSenderAuthorization(
          authorized: true,
          senderIsOwner: false,
        ),
      ),
      throwsA(isA<FormatException>()),
    );
    expect(destination.events.single.eventId, 'd' * 22);
    expect(destination.recoveryReceipts, isEmpty);
    await source.close();
    await destination.close();
  });

  test(
    'rejects unauthorized recovered senders without a partial merge',
    () async {
      final root = await Directory.systemTemp.createTemp(
        'yappa-mls-recovery-denied-',
      );
      final secrets = _MemorySecrets();
      addTearDown(() => root.delete(recursive: true));
      final source = await MlsEventStore.open(
        serverId: 'server-id',
        deviceId: 'device_${'s' * 24}',
        channelId: '1',
        secretStorage: secrets,
        supportDirectory: () async => root,
      );
      await source.apply(
        _historyEvent(sequence: 1, eventId: 'm' * 22),
        senderIsOwner: false,
      );
      final records = source.exportRecoveryRecords(
        firstServerSequence: 1,
        lastServerSequence: 1,
      );
      final destination = await MlsEventStore.open(
        serverId: 'server-id',
        deviceId: 'device_${'d' * 24}',
        channelId: '1',
        secretStorage: secrets,
        supportDirectory: () async => root,
      );
      await expectLater(
        destination.mergeRecoveryRecords(
          canonicalRecords: records,
          receipt: const MlsHistoryRecoveryReceipt(
            transferId: 'recovery_zyxwvutsrqponmlkjihgfe',
            manifestSha256:
                'abcdef0123456789abcdef0123456789abcdef0123456789abcdef0123456789',
            sourceDeviceId: 'device_ssssssssssssssssssssssss',
            destinationDeviceId: 'device_dddddddddddddddddddddddd',
            firstServerSequence: 1,
            lastServerSequence: 1,
            eventCount: 1,
          ),
          authorizeSender: (_) async => const MlsRecoveredSenderAuthorization(
            authorized: false,
            senderIsOwner: false,
          ),
        ),
        throwsA(isA<FormatException>()),
      );
      expect(destination.events, isEmpty);
      expect(destination.recoveryReceipts, isEmpty);
      await source.close();
      await destination.close();
    },
  );

  group('append-only journal', () {
    Future<MlsEventStore> open(Directory root, _MemorySecrets secrets) =>
        MlsEventStore.open(
          serverId: 'server-id',
          deviceId: 'device_${'d' * 24}',
          channelId: '1',
          secretStorage: secrets,
          supportDirectory: () async => root,
        );

    MlsApplicationEvent numbered(int sequence) => _historyEvent(
      sequence: sequence,
      eventId: sequence.toString().padLeft(22, 'e'),
      body: {'content': 'message $sequence'},
    );

    File fileEnding(Directory root, String suffix) => root
        .listSync(recursive: true)
        .whereType<File>()
        .singleWhere((item) => item.path.endsWith(suffix));

    test('new events are appended and survive a restart', () async {
      final root = await Directory.systemTemp.createTemp('yappa-mls-journal-');
      final secrets = _MemorySecrets();
      addTearDown(() => root.delete(recursive: true));
      final first = await open(root, secrets);
      await first.apply(numbered(1), senderIsOwner: false);
      final journal = fileEnding(root, 'events.v1.journal');
      final sizeAfterOne = await journal.length();
      await first.apply(numbered(2), senderIsOwner: false);
      await first.apply(numbered(5), senderIsOwner: false);
      // Appended to, not rewritten: storing a message no longer costs more
      // as the history grows.
      expect(await journal.length(), greaterThan(sizeAfterOne));
      expect(
        root
            .listSync(recursive: true)
            .whereType<File>()
            .where((item) => item.path.endsWith('events.v1.bin')),
        isEmpty,
      );
      await first.close();

      final restored = await open(root, secrets);
      expect(restored.events.map((event) => event.serverSequence), [1, 2, 5]);
      await restored.apply(numbered(6), senderIsOwner: false);
      await restored.close();
      final again = await open(root, secrets);
      expect(again.events.map((event) => event.serverSequence), [1, 2, 5, 6]);
      await again.close();
    });

    test('the journal folds into the snapshot and keeps every event', () async {
      final root = await Directory.systemTemp.createTemp('yappa-mls-journal-');
      final secrets = _MemorySecrets();
      addTearDown(() => root.delete(recursive: true));
      final store = await open(root, secrets);
      for (var sequence = 1; sequence <= 300; sequence += 1) {
        await store.apply(numbered(sequence), senderIsOwner: false);
      }
      await store.close();
      expect(fileEnding(root, 'events.v1.bin').existsSync(), isTrue);
      final restored = await open(root, secrets);
      expect(restored.events, hasLength(300));
      expect(restored.events.last.body['content'], 'message 300');
      await restored.close();
    });

    test('a record cut short by a crash is dropped, not fatal', () async {
      final root = await Directory.systemTemp.createTemp('yappa-mls-journal-');
      final secrets = _MemorySecrets();
      addTearDown(() => root.delete(recursive: true));
      final store = await open(root, secrets);
      await store.apply(numbered(1), senderIsOwner: false);
      await store.apply(numbered(2), senderIsOwner: false);
      await store.close();
      final journal = fileEnding(root, 'events.v1.journal');
      final bytes = await journal.readAsBytes();
      await journal.writeAsBytes(
        bytes.sublist(0, bytes.length - 9),
        flush: true,
      );

      final restored = await open(root, secrets);
      expect(restored.events.map((event) => event.serverSequence), [1]);
      await restored.apply(numbered(2), senderIsOwner: false);
      await restored.close();
      final again = await open(root, secrets);
      expect(again.events.map((event) => event.serverSequence), [1, 2]);
      await again.close();
    });

    test('removing a record from the middle is rejected', () async {
      final root = await Directory.systemTemp.createTemp('yappa-mls-journal-');
      final secrets = _MemorySecrets();
      addTearDown(() => root.delete(recursive: true));
      final store = await open(root, secrets);
      await store.apply(numbered(1), senderIsOwner: false);
      final journal = fileEnding(root, 'events.v1.journal');
      final afterFirst = await journal.length();
      await store.apply(numbered(2), senderIsOwner: false);
      final afterSecond = await journal.length();
      await store.apply(numbered(3), senderIsOwner: false);
      await store.close();
      final bytes = await journal.readAsBytes();
      await journal.writeAsBytes([
        ...bytes.sublist(0, afterFirst),
        ...bytes.sublist(afterSecond),
      ], flush: true);

      expect(() => open(root, secrets), throwsA(isA<FormatException>()));
    });
  });
}
