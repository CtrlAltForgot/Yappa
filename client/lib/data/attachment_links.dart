import 'dart:collection';
import 'dart:typed_data';

import '../models/message_model.dart';

/// Pictures and files in plain (not end-to-end encrypted) chats are served
/// from signed links (`/api/attachments/<id>/content?user=&expires=&signature=`)
/// that the server lets expire after about 15 minutes. A message kept on this
/// device keeps the link it arrived with, so after a while every picture in
/// it failed with "Could not load image preview". These helpers spot such
/// links and fetch the same messages again for fresh ones.
class AttachmentLinks {
  AttachmentLinks._();

  static final RegExp _contentPath = RegExp(
    r'/api/attachments/([0-9]+)/content$',
  );

  /// The attachment id in a signed chat attachment link, or null when [url]
  /// is some other address.
  static String? attachmentIdOf(String url) {
    final uri = Uri.tryParse(url.trim());
    if (uri == null) return null;
    final match = _contentPath.firstMatch(uri.path);
    if (match == null || !uri.queryParameters.containsKey('signature')) {
      return null;
    }
    return match.group(1);
  }

  /// When the server stops accepting [url], or null when it carries no
  /// expiry.
  static DateTime? expiresAt(String url) {
    final uri = Uri.tryParse(url.trim());
    final seconds = int.tryParse(uri?.queryParameters['expires'] ?? '');
    if (seconds == null) return null;
    return DateTime.fromMillisecondsSinceEpoch(seconds * 1000, isUtc: true);
  }

  /// Whether any signed attachment link in [messages] has expired or will
  /// within [margin].
  static bool anyExpiring(
    Iterable<ChatMessage> messages, {
    DateTime? now,
    Duration margin = const Duration(minutes: 1),
  }) {
    final limit = (now ?? DateTime.now()).toUtc().add(margin);
    for (final message in messages) {
      for (final attachment in message.attachments) {
        if (attachmentIdOf(attachment.url) == null) continue;
        final expires = expiresAt(attachment.url);
        if (expires != null && !expires.isAfter(limit)) return true;
      }
    }
    return false;
  }
}

typedef HistoryPageFetcher =
    Future<MessageHistoryPage> Function({String? cursor, required int limit});
typedef HistoryCursorFactory =
    Future<String> Function({
      required String messageId,
      required String direction,
    });

/// Fetches the server's current copy of every message in [cached] that has a
/// linked (not encrypted) attachment, and returns their attachments by
/// message id. Messages the server no longer has are left out.
///
/// The server pages history only from a message boundary, so this asks for
/// the oldest such message by itself and then walks forward from it until it
/// has passed the newest one. A channel window holds at most a few hundred
/// messages, so that is a handful of requests.
Future<Map<String, List<ChatAttachment>>> fetchFreshAttachments({
  required List<ChatMessage> cached,
  required HistoryPageFetcher fetchPage,
  required HistoryCursorFactory createCursor,
  int maxPages = 12,
}) async {
  int? serverId(ChatMessage message) {
    if (message.deliveryState != MessageDeliveryState.sent) return null;
    final id = int.tryParse(message.id);
    return id != null && id > 0 ? id : null;
  }

  final known = cached.where((message) => serverId(message) != null).toList()
    ..sort((left, right) => serverId(left)!.compareTo(serverId(right)!));
  final targets = known
      .where(
        (message) => message.attachments.any(
          (attachment) => attachment.url.trim().isNotEmpty,
        ),
      )
      .toList();
  if (targets.isEmpty) return const {};

  final wanted = targets.map((message) => message.id).toSet();
  final fresh = <String, List<ChatAttachment>>{};
  void take(MessageHistoryPage page) {
    for (final message in page.messages) {
      if (wanted.contains(message.id)) {
        fresh[message.id] = message.attachments;
      }
    }
  }

  final oldest = targets.first;
  final newestId = serverId(targets.last)!;
  final index = known.indexOf(oldest);

  // The oldest one on its own: just before the next message this device
  // has, or just after the previous one.
  if (index + 1 < known.length) {
    final cursor = await createCursor(
      messageId: known[index + 1].id,
      direction: 'before',
    );
    take(await fetchPage(cursor: cursor, limit: 1));
  } else if (index > 0) {
    final cursor = await createCursor(
      messageId: known[index - 1].id,
      direction: 'after',
    );
    take(await fetchPage(cursor: cursor, limit: 1));
  } else {
    take(await fetchPage(cursor: null, limit: 100));
  }

  // Everything after it, up to the newest one.
  if (newestId > serverId(oldest)!) {
    String? cursor = await createCursor(
      messageId: oldest.id,
      direction: 'after',
    );
    for (var pages = 0; cursor != null && pages < maxPages; pages++) {
      final page = await fetchPage(cursor: cursor, limit: 100);
      take(page);
      final last = page.messages.isEmpty
          ? null
          : int.tryParse(page.messages.last.id);
      if (!page.hasMore || last == null || last >= newestId) break;
      cursor = page.nextCursor;
    }
  }
  return fresh;
}

/// A small in-memory store of downloaded chat pictures by attachment, so a
/// picture is not downloaded again each time it scrolls back into view or
/// its link is renewed.
class AttachmentBytesCache {
  AttachmentBytesCache({this.maxBytes = 48 * 1024 * 1024, this.maxEntry});

  final int maxBytes;
  final int? maxEntry;
  final LinkedHashMap<String, Uint8List> _entries = LinkedHashMap();
  int _total = 0;

  Uint8List? get(String key) {
    final bytes = _entries.remove(key);
    if (bytes != null) _entries[key] = bytes;
    return bytes;
  }

  void put(String key, Uint8List bytes) {
    final entryLimit = maxEntry ?? maxBytes ~/ 4;
    if (bytes.length > entryLimit) return;
    final previous = _entries.remove(key);
    if (previous != null) _total -= previous.length;
    _entries[key] = bytes;
    _total += bytes.length;
    while (_total > maxBytes && _entries.isNotEmpty) {
      final oldestKey = _entries.keys.first;
      _total -= _entries.remove(oldestKey)!.length;
    }
  }

  void clear() {
    _entries.clear();
    _total = 0;
  }
}
