import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'api_client.dart';
import 'mls_delivery_models.dart';
import 'mls_event_store.dart';
import 'mls_local_state.dart';
import 'mls_native.dart';

class MlsSendCoordinator {
  final ApiClient api;
  final MlsLocalDevice localDevice;
  final MlsEventStore eventStore;
  final String baseUrl;
  final String token;
  final String serverId;
  final String channelId;
  final bool senderIsOwner;
  final Random _random;

  MlsSendCoordinator({
    required this.api,
    required this.localDevice,
    required this.eventStore,
    required this.baseUrl,
    required this.token,
    required this.serverId,
    required this.channelId,
    required this.senderIsOwner,
    Random? random,
  }) : _random = random ?? Random.secure();

  Uint8List get groupId =>
      Uint8List.fromList(utf8.encode('yappa-text-v1|$serverId|$channelId'));

  Future<MlsDeliveryMessage> send({
    required EncryptedApplicationEventKind kind,
    required Map<String, dynamic> body,
    String? targetEventId,
    DateTime? createdAt,
  }) async {
    final outgoing = await stage(
      kind: kind,
      body: body,
      targetEventId: targetEventId,
      createdAt: createdAt,
    );
    return _submit(outgoing.operationId);
  }

  /// Sends one event so that calling it again with the same [operationId]
  /// after a failure finishes that send instead of starting a second one.
  ///
  /// Sends in this channel that staged their ciphertext earlier and then lost
  /// the network are delivered first, in order. Pending work in other
  /// channels is independent (each channel is its own MLS group) and no
  /// longer blocks this one.
  Future<MlsDeliveryMessage> sendResumable({
    required EncryptedApplicationEventKind kind,
    required Map<String, dynamic> body,
    String? targetEventId,
    String? eventId,
    String? operationId,
    DateTime? createdAt,
  }) async {
    final own = await resumeUnsent(except: operationId);
    if (own != null) return _submit(own.operationId);
    final selectedOperationId = operationId ?? 'mlsop_${_randomId()}';
    final selectedEventId = eventId ?? _randomId();
    final outgoing = await localDevice.mutate(
      (native) => native.stageOutgoingApplication(
        groupId,
        selectedOperationId,
        _plaintext(
          kind: kind,
          body: body,
          targetEventId: targetEventId,
          eventId: selectedEventId,
          createdAt: createdAt,
        ),
      ),
    );
    return _submit(outgoing.operationId);
  }

  /// Submits this channel's staged sends in order, apart from [except],
  /// which is returned for the caller to finish.
  Future<MlsOutgoingApplication?> resumeUnsent({String? except}) async {
    final pending = await _pendingInThisChannel();
    MlsOutgoingApplication? own;
    for (final item in pending) {
      if (except != null && item.operationId == except) {
        own = item;
        continue;
      }
      final routing = MlsApplicationEvent.routingFromPlaintext(
        plaintext: item.plaintext,
        channelId: channelId,
      );
      if (routing.kind == EncryptedApplicationEventKind.attachment) {
        // Its files may still be uploading; only that send can finish it.
        throw const FormatException(
          'Resume the pending encrypted message before sending another.',
        );
      }
      await _submit(item.operationId);
    }
    return own;
  }

  /// Identifiers a caller can choose up front, to show a message before it is
  /// sent and to resume exactly that send later.
  static String newEventId() => _randomIdFrom(Random.secure());
  static String newOperationId() => 'mlsop_${newEventId()}';

  /// Text messages of this channel whose ciphertext was staged but never
  /// confirmed by the server, oldest first.
  Future<List<MlsUnsentTextMessage>> unsentTextMessages() async {
    final pending = await _pendingInThisChannel();
    final unsent = <MlsUnsentTextMessage>[];
    for (final item in pending) {
      try {
        final json = Map<String, dynamic>.from(
          jsonDecode(utf8.decode(item.plaintext)) as Map,
        );
        if (json['kind'] != EncryptedApplicationEventKind.message.name) {
          continue;
        }
        unsent.add(
          MlsUnsentTextMessage(
            operationId: item.operationId,
            eventId: json['eventId'] as String,
            content: (json['body'] as Map)['content'] as String,
            createdAt: DateTime.parse(json['createdAt'] as String),
          ),
        );
      } catch (_) {
        continue;
      }
    }
    unsent.sort((a, b) => a.createdAt.compareTo(b.createdAt));
    return unsent;
  }

  Future<bool> hasPendingOperation(String operationId) async {
    final pending = await _pendingInThisChannel();
    return pending.any((item) => item.operationId == operationId);
  }

  Future<List<MlsOutgoingApplication>> _pendingInThisChannel() =>
      localDevice.read(
        (native) => native
            .pendingOutgoingApplications()
            .where((item) => _sameBytes(item.groupId, groupId))
            .toList(growable: false),
      );

  Uint8List _plaintext({
    required EncryptedApplicationEventKind kind,
    required Map<String, dynamic> body,
    required String? targetEventId,
    required String eventId,
    required DateTime? createdAt,
  }) {
    final plaintext = Uint8List.fromList(
      utf8.encode(
        jsonEncode({
          'protocol': 'yappa-message-v1',
          'eventId': eventId,
          'channelId': channelId,
          'kind': kind.name,
          'targetEventId': targetEventId,
          'createdAt': (createdAt ?? DateTime.now()).toUtc().toIso8601String(),
          'body': body,
        }),
      ),
    );
    MlsApplicationEvent.routingFromPlaintext(
      plaintext: plaintext,
      channelId: channelId,
    );
    return plaintext;
  }

  Future<MlsOutgoingApplication> stage({
    required EncryptedApplicationEventKind kind,
    required Map<String, dynamic> body,
    String? targetEventId,
    DateTime? createdAt,
    String? eventId,
    String? operationId,
  }) async {
    // Each channel is its own MLS group, so only this channel's unfinished
    // sends have to be resumed first.
    if ((await _pendingInThisChannel()).isNotEmpty) {
      throw const FormatException(
        'Resume the pending encrypted message before sending another.',
      );
    }
    final plaintext = _plaintext(
      kind: kind,
      body: body,
      targetEventId: targetEventId,
      eventId: eventId ?? _randomId(),
      createdAt: createdAt,
    );
    final selectedOperationId = operationId ?? 'mlsop_${_randomId()}';
    return localDevice.mutate(
      (native) => native.stageOutgoingApplication(
        groupId,
        selectedOperationId,
        plaintext,
      ),
    );
  }

  Future<MlsDeliveryMessage> submitPendingOperation(String operationId) =>
      _submit(operationId);

  Future<List<MlsDeliveryMessage>> resumePending() async {
    final pending = await localDevice.read(
      (native) => native.pendingOutgoingApplications(),
    );
    final delivered = <MlsDeliveryMessage>[];
    for (final item in pending) {
      delivered.add(await _submit(item.operationId));
    }
    return delivered;
  }

  Future<MlsDeliveryMessage> _submit(String operationId) async {
    final outgoing = await localDevice.read(
      (native) => native.pendingOutgoingApplications().singleWhere(
        (item) => item.operationId == operationId,
      ),
    );
    if (!_sameBytes(outgoing.groupId, groupId)) {
      throw const FormatException(
        'The pending encrypted message belongs to another channel.',
      );
    }
    final routing = MlsApplicationEvent.routingFromPlaintext(
      plaintext: outgoing.plaintext,
      channelId: channelId,
    );
    late final MlsDeliveryMessage delivery;
    try {
      delivery = await api.submitMlsDeliveryMessage(
        baseUrl: baseUrl,
        token: token,
        channelId: channelId,
        clientOperationId: operationId,
        messageClass: MlsDeliveryMessageClass.application,
        acceptedEpoch: outgoing.epoch,
        wireMessage: outgoing.wire,
        event: routing,
      );
    } on ApiException catch (error) {
      if (error.code == 'mls_epoch_conflict') {
        await localDevice.mutate(
          (native) => native.clearOutgoingApplication(operationId),
        );
      }
      rethrow;
    }
    final signatureKey = await localDevice.read(
      (native) => native.signaturePublicKey,
    );
    final materialized = MlsApplicationEvent.parse(
      delivery: delivery,
      application: MlsDecryptedApplication(
        epoch: outgoing.epoch,
        senderCredential: localDevice.identity,
        senderSignaturePublicKey: signatureKey,
        plaintext: outgoing.plaintext,
      ),
    );
    await eventStore.apply(materialized, senderIsOwner: senderIsOwner);
    await localDevice.mutate(
      (native) => native.clearOutgoingApplication(operationId),
    );
    return delivery;
  }

  String _randomId() => _randomIdFrom(_random);

  static String _randomIdFrom(Random random) {
    final bytes = List<int>.generate(
      16,
      (_) => random.nextInt(256),
      growable: false,
    );
    return base64Url.encode(bytes).replaceAll('=', '');
  }
}

class MlsUnsentTextMessage {
  final String operationId;
  final String eventId;
  final String content;
  final DateTime createdAt;

  const MlsUnsentTextMessage({
    required this.operationId,
    required this.eventId,
    required this.content,
    required this.createdAt,
  });
}

bool _sameBytes(List<int> first, List<int> second) {
  if (first.length != second.length) return false;
  var difference = 0;
  for (var index = 0; index < first.length; index += 1) {
    difference |= first[index] ^ second[index];
  }
  return difference == 0;
}
