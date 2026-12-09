import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../../app/theme.dart';
import '../../models/calendar_model.dart';
import '../../shared/network_asset_scope.dart';

/// The colour to draw an event in. The default follows the app accent.
Color calendarEventColor(String hex) {
  final argb = CalendarEventColor.argbOf(hex);
  return argb == null ? NewChatColors.accentSoft : Color(argb);
}

/// Signed links change on every refetch, so pictures are cached by the
/// attachment's address without its signature to avoid reloading (and
/// flickering) each time the calendar refreshes. The cache belongs to the
/// asset loader in use, so it never outlives the session that filled it.
final Expando<Map<String, Future<Uint8List>>> _imageCaches = Expando();

Future<Uint8List> _loadCached(BuildContext context, CalendarAttachment item) {
  final loader = NetworkAssetScope.of(context);
  final cache = _imageCaches[loader] ??= <String, Future<Uint8List>>{};
  final key = item.url.split('?').first;
  final cached = cache[key];
  if (cached != null) return cached;
  if (cache.length > 64) cache.remove(cache.keys.first);
  final future = loader(item.url);
  cache[key] = future;
  future.catchError((Object _) {
    cache.remove(key);
    return Uint8List(0);
  });
  return future;
}

class _CachedAttachmentImage extends StatefulWidget {
  final CalendarAttachment attachment;
  final BoxFit fit;

  const _CachedAttachmentImage({required this.attachment, required this.fit});

  @override
  State<_CachedAttachmentImage> createState() => _CachedAttachmentImageState();
}

class _CachedAttachmentImageState extends State<_CachedAttachmentImage> {
  Future<Uint8List>? _future;

  @override
  void initState() {
    super.initState();
    NetworkAssetRetry.signal.addListener(_onConnectionRestored);
  }

  @override
  void dispose() {
    NetworkAssetRetry.signal.removeListener(_onConnectionRestored);
    super.dispose();
  }

  /// A failed download is dropped from the cache, so asking again after a
  /// reconnect retries it; a picture that loaded returns the same future.
  void _onConnectionRestored() {
    if (!mounted) return;
    setState(() => _future = _loadCached(context, widget.attachment));
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _future ??= _loadCached(context, widget.attachment);
  }

  @override
  void didUpdateWidget(covariant _CachedAttachmentImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.attachment.id != widget.attachment.id) {
      _future = _loadCached(context, widget.attachment);
    }
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<Uint8List>(
      future: _future,
      builder: (context, snapshot) {
        final bytes = snapshot.data;
        if (bytes != null && bytes.isNotEmpty) {
          return Image.memory(
            bytes,
            fit: widget.fit,
            gaplessPlayback: true,
            errorBuilder: (_, _, _) => const _BrokenImage(),
          );
        }
        if (snapshot.hasError || bytes != null) return const _BrokenImage();
        return const Center(
          child: SizedBox(
            width: 18,
            height: 18,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
        );
      },
    );
  }
}

class _BrokenImage extends StatelessWidget {
  const _BrokenImage();

  @override
  Widget build(BuildContext context) => Center(
    child: Icon(Icons.broken_image_outlined, color: NewChatColors.textMuted),
  );
}

IconData _fileIcon(CalendarAttachment attachment) {
  final mime = attachment.mimeType;
  if (attachment.isImage) return Icons.image_outlined;
  if (mime.startsWith('video/')) return Icons.movie_outlined;
  if (mime.startsWith('audio/')) return Icons.audiotrack_outlined;
  if (mime == 'application/pdf') return Icons.picture_as_pdf_outlined;
  return Icons.insert_drive_file_outlined;
}

Future<void> _saveAttachment(
  BuildContext context,
  CalendarAttachment attachment,
) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  try {
    final bytes = await NetworkAssetScope.of(context)(attachment.url);
    final path = await FilePicker.platform.saveFile(
      dialogTitle: 'Save file',
      fileName: attachment.name,
      bytes: bytes,
    );
    if (path == null || path.isEmpty) return;
    await File(path).writeAsBytes(bytes, flush: true);
    messenger?.showSnackBar(
      SnackBar(content: Text('Saved ${attachment.name}')),
    );
  } catch (error) {
    messenger?.showSnackBar(
      SnackBar(
        content: Text(
          'Could not save ${attachment.name}: '
          '${error.toString().replaceFirst('Exception: ', '')}',
        ),
      ),
    );
  }
}

Future<void> _showImage(BuildContext context, CalendarAttachment attachment) {
  return showDialog<void>(
    context: context,
    builder: (dialogContext) => Dialog(
      backgroundColor: NewChatColors.panel,
      insetPadding: const EdgeInsets.all(32),
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(
            child: InteractiveViewer(
              maxScale: 5,
              child: _CachedAttachmentImage(
                attachment: attachment,
                fit: BoxFit.contain,
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 6, 6, 6),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    attachment.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                ),
                TextButton.icon(
                  onPressed: () => _saveAttachment(dialogContext, attachment),
                  icon: const Icon(Icons.download_rounded, size: 18),
                  label: const Text('Save'),
                ),
                TextButton(
                  onPressed: () => Navigator.of(dialogContext).pop(),
                  child: const Text('Close'),
                ),
              ],
            ),
          ),
        ],
      ),
    ),
  );
}

/// An attached file in the event editor, with a remove button.
class CalendarAttachmentChip extends StatelessWidget {
  final CalendarAttachment attachment;
  final VoidCallback? onRemove;

  const CalendarAttachmentChip({
    super.key,
    required this.attachment,
    required this.onRemove,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      constraints: const BoxConstraints(maxWidth: 220),
      padding: const EdgeInsets.fromLTRB(10, 4, 2, 4),
      decoration: BoxDecoration(
        color: NewChatColors.surface,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: NewChatColors.outline),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(_fileIcon(attachment), size: 16, color: NewChatColors.textMuted),
          const SizedBox(width: 6),
          Flexible(
            child: Text(
              attachment.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
            ),
          ),
          IconButton(
            tooltip: 'Remove',
            onPressed: onRemove,
            visualDensity: VisualDensity.compact,
            iconSize: 16,
            icon: const Icon(Icons.close_rounded),
          ),
        ],
      ),
    );
  }
}

/// An event's pictures as thumbnails and its other files as rows.
class CalendarAttachmentGallery extends StatelessWidget {
  final List<CalendarAttachment> attachments;

  const CalendarAttachmentGallery({super.key, required this.attachments});

  @override
  Widget build(BuildContext context) {
    final images = attachments.where((item) => item.isImage).toList();
    final files = attachments.where((item) => !item.isImage).toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (images.isNotEmpty)
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final image in images)
                Tooltip(
                  message: image.name,
                  child: Material(
                    color: NewChatColors.panelAlt,
                    borderRadius: BorderRadius.circular(8),
                    clipBehavior: Clip.antiAlias,
                    child: InkWell(
                      onTap: () => _showImage(context, image),
                      child: SizedBox(
                        width: 84,
                        height: 64,
                        child: _CachedAttachmentImage(
                          attachment: image,
                          fit: BoxFit.cover,
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        if (images.isNotEmpty && files.isNotEmpty) const SizedBox(height: 6),
        for (final file in files)
          Padding(
            padding: const EdgeInsets.only(bottom: 4),
            child: Material(
              color: NewChatColors.panelAlt,
              borderRadius: BorderRadius.circular(8),
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                onTap: () => _saveAttachment(context, file),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 6,
                  ),
                  child: Row(
                    children: [
                      Icon(
                        _fileIcon(file),
                        size: 18,
                        color: NewChatColors.textMuted,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          file.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      Text(
                        file.sizeLabel,
                        style: TextStyle(
                          color: NewChatColors.textMuted,
                          fontSize: 12,
                        ),
                      ),
                      const SizedBox(width: 6),
                      Icon(
                        Icons.download_rounded,
                        size: 16,
                        color: NewChatColors.textMuted,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}
