import 'dart:io';

import '../models/message_model.dart';

class DecryptedAttachmentPreview {
  final Directory directory;
  final File file;
  bool _disposed = false;

  DecryptedAttachmentPreview._({required this.directory, required this.file});

  static Future<DecryptedAttachmentPreview> create(
    ChatAttachment attachment,
  ) async {
    if (attachment.url.isNotEmpty) {
      throw const FormatException(
        'Only encrypted attachments can use a local preview.',
      );
    }
    return _createPrivate(
      'preview.${attachment.isImage ? _extensionFor(attachment.mimeType) : 'bin'}',
    );
  }

  /// A private place for a sound file while it plays: the audio player
  /// reads from a file. Used for any chat, encrypted or not, and erased when
  /// playback ends.
  static Future<DecryptedAttachmentPreview> forPlayback(
    ChatAttachment attachment,
  ) {
    final dot = attachment.name.lastIndexOf('.');
    final extension = dot < 0
        ? ''
        : attachment.name.substring(dot + 1).toLowerCase();
    final safe = RegExp(r'^[a-z0-9]{1,5}$').hasMatch(extension)
        ? extension
        : 'bin';
    return _createPrivate('audio.$safe');
  }

  static Future<DecryptedAttachmentPreview> _createPrivate(
    String fileName,
  ) async {
    final directory = await Directory.systemTemp.createTemp(
      'yappa-decrypted-preview-',
    );
    try {
      await _chmod(directory.path, '700');
      final file = File('${directory.path}${Platform.pathSeparator}$fileName');
      return DecryptedAttachmentPreview._(directory: directory, file: file);
    } catch (_) {
      await directory.delete(recursive: true);
      rethrow;
    }
  }

  Future<void> protect() async {
    if (_disposed || !await file.exists()) {
      throw const FileSystemException(
        'The decrypted preview file is unavailable.',
      );
    }
    try {
      await _chmod(file.path, '600');
    } catch (_) {
      await dispose();
      rethrow;
    }
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    if (await directory.exists()) {
      await directory.delete(recursive: true);
    }
  }

  static String _extensionFor(String mimeType) {
    return switch (mimeType.toLowerCase()) {
      'image/jpeg' => 'jpg',
      'image/gif' => 'gif',
      'image/webp' => 'webp',
      'image/bmp' => 'bmp',
      _ => 'png',
    };
  }

  static Future<void> _chmod(String path, String mode) async {
    if (!Platform.isLinux && !Platform.isMacOS) return;
    final result = await Process.run('chmod', [mode, path]);
    if (result.exitCode != 0) {
      throw const FileSystemException(
        'Could not protect the decrypted preview.',
      );
    }
  }
}
