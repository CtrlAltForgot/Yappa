import 'dart:async';
import 'dart:typed_data';

import '../models/message_model.dart';
import 'decrypted_attachment_preview.dart';

/// Fetches, verifies and decrypts one encrypted attachment into [outputPath].
typedef DecryptAttachmentToFile =
    Future<void> Function(ChatAttachment attachment, String outputPath);

/// Decrypted attachment previews for encrypted chats, kept in memory only.
///
/// A picture in an encrypted chat is decrypted on this device when its
/// message is shown, so it previews like a picture in any other chat. The
/// plaintext passes through a private temporary file only for as long as the
/// decryption takes and is erased straight after; what stays is held in
/// memory, bounded by [maxBytes], and is gone when Yappa closes.
class DecryptedAttachmentCache {
  /// Pictures above this size keep the file card and are not decrypted
  /// until the person saves them.
  static const int maxImagePreviewBytes = 32 * 1024 * 1024;

  /// Text files above this size get no inline text preview.
  static const int maxTextPreviewBytes = 1024 * 1024;

  static final DecryptedAttachmentCache instance = DecryptedAttachmentCache();

  final int maxBytes;

  // Insertion order is least recently used first.
  final Map<String, Uint8List> _ready = {};
  final Map<String, Future<Uint8List>> _pending = {};
  int _readyBytes = 0;
  int _generation = 0;

  DecryptedAttachmentCache({this.maxBytes = 160 * 1024 * 1024});

  static bool canPreviewImage(ChatAttachment attachment) =>
      attachment.url.isEmpty &&
      attachment.isImage &&
      attachment.sizeBytes <= maxImagePreviewBytes;

  static bool canPreviewText(ChatAttachment attachment) =>
      attachment.url.isEmpty && attachment.sizeBytes <= maxTextPreviewBytes;

  /// The decrypted bytes when they are already in memory.
  Uint8List? peek(ChatAttachment attachment) {
    final bytes = _ready.remove(attachment.id);
    if (bytes != null) _ready[attachment.id] = bytes;
    return bytes;
  }

  /// The decrypted bytes, decrypting once however many widgets ask.
  Future<Uint8List> bytesFor(
    ChatAttachment attachment,
    DecryptAttachmentToFile decrypt,
  ) {
    final ready = peek(attachment);
    if (ready != null) return Future.value(ready);
    return _pending[attachment.id] ??= _decrypt(attachment, decrypt)
        .whenComplete(() {
          // A block, so the removed future is not returned and waited on.
          _pending.remove(attachment.id);
        });
  }

  Future<Uint8List> _decrypt(
    ChatAttachment attachment,
    DecryptAttachmentToFile decrypt,
  ) async {
    final generation = _generation;
    final lease = await DecryptedAttachmentPreview.create(attachment);
    try {
      await decrypt(attachment, lease.file.path);
      await lease.protect();
      final bytes = await lease.file.readAsBytes();
      if (generation == _generation) _remember(attachment.id, bytes);
      return bytes;
    } finally {
      await lease.dispose();
    }
  }

  void _remember(String id, Uint8List bytes) {
    if (bytes.length > maxBytes) return;
    final previous = _ready.remove(id);
    if (previous != null) _readyBytes -= previous.length;
    _ready[id] = bytes;
    _readyBytes += bytes.length;
    while (_readyBytes > maxBytes && _ready.length > 1) {
      final oldest = _ready.keys.first;
      _readyBytes -= _ready.remove(oldest)!.length;
    }
  }

  /// Forgets every decrypted preview, for example when signing out.
  void clear() {
    _generation += 1;
    _ready.clear();
    _readyBytes = 0;
  }
}
