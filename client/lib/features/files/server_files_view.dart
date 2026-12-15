import 'dart:async';
import 'dart:io';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../../app/app_state.dart';
import '../../app/theme.dart';
import '../../models/file_library_model.dart';

/// The selected server's shared files, shown in the main area when the Files
/// entry in the channel sidebar is selected. Members browse folders, upload
/// files (with the buttons or by dropping them on the view) and download
/// them. The owner switches the area on in Server Settings, Storage.
class ServerFilesView extends StatefulWidget {
  final AppState appState;

  const ServerFilesView({super.key, required this.appState});

  @override
  State<ServerFilesView> createState() => _ServerFilesViewState();
}

/// An upload or download in progress, shown in the transfer strip.
class _Transfer {
  final String name;
  final bool upload;
  int done = 0;
  int? total;
  String? error;

  _Transfer({required this.name, required this.upload, this.total});

  double? get fraction =>
      total == null || total == 0 ? null : (done / total!).clamp(0.0, 1.0);
}

class _ServerFilesViewState extends State<ServerFilesView> {
  String? _folderId;
  SharedFolderListing? _listing;
  bool _loading = true;
  String? _error;
  int _loadedRevision = -1;
  int _requestNumber = 0;
  bool _dragActive = false;
  // A system file dialog is open. A second one (a double-click on a file,
  // say) is ignored: the Linux portal gives both the same request handle.
  bool _pickerOpen = false;
  final List<_Transfer> _transfers = [];

  AppState get _app => widget.appState;

  @override
  void initState() {
    super.initState();
    _app.addListener(_handleAppStateChanged);
    unawaited(_load());
  }

  @override
  void dispose() {
    _app.removeListener(_handleAppStateChanged);
    super.dispose();
  }

  void _handleAppStateChanged() {
    if (!mounted) return;
    if (_app.filesRevision != _loadedRevision &&
        _app.selectedServerFileLibrary.canView) {
      unawaited(_load());
    } else {
      setState(() {});
    }
  }

  String _message(Object error) =>
      error.toString().replaceFirst(RegExp(r'^Exception: '), '');

  Future<void> _load() async {
    final request = ++_requestNumber;
    _loadedRevision = _app.filesRevision;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final listing = await _app.fetchSelectedSharedFolder(_folderId);
      if (!mounted || request != _requestNumber) return;
      setState(() {
        _listing = listing;
        _loading = false;
      });
    } catch (error) {
      if (!mounted || request != _requestNumber) return;
      final missingFolder =
          _folderId != null &&
          _message(error).contains('folder could not be found');
      setState(() {
        _loading = false;
        _error = _message(error);
      });
      // The folder was deleted or moved away: go back to the top.
      if (missingFolder) _open(null);
    }
  }

  void _open(String? folderId) {
    _folderId = folderId;
    unawaited(_load());
  }

  void _snack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _uploadFiles(List<File> files) async {
    final library = _app.selectedServerFileLibrary;
    if (!library.canUpload || files.isEmpty) return;
    final folderId = _folderId;
    for (final file in files) {
      int length;
      try {
        length = await file.length();
      } catch (_) {
        _snack('Could not read ${_baseName(file.path)}.');
        continue;
      }
      final transfer = _Transfer(
        name: _baseName(file.path),
        upload: true,
        total: length,
      );
      if (library.maxFileBytes > 0 && length > library.maxFileBytes) {
        _snack(
          '${transfer.name} is bigger than the '
          '${formatSharedFileBytes(library.maxFileBytes)} this server allows.',
        );
        continue;
      }
      setState(() => _transfers.add(transfer));
      try {
        await _app.uploadSelectedSharedFile(
          file,
          folderId: folderId,
          onProgress: (sent, total) {
            if (!mounted) return;
            setState(() {
              transfer.done = sent;
              transfer.total = total;
            });
          },
        );
        if (mounted) setState(() => _transfers.remove(transfer));
      } catch (error) {
        if (!mounted) return;
        setState(() => transfer.error = _message(error));
      }
    }
  }

  Future<void> _pickAndUpload() async {
    if (_pickerOpen) return;
    _pickerOpen = true;
    final FilePickerResult? result;
    try {
      result = await FilePicker.platform.pickFiles(
        allowMultiple: true,
        withData: false,
        lockParentWindow: true,
        type: FileType.any,
      );
    } catch (_) {
      _snack('The file picker could not open. Drop files here instead.');
      return;
    } finally {
      _pickerOpen = false;
    }
    if (result == null) return;
    await _uploadFiles([
      for (final picked in result.files)
        if (picked.path != null && picked.path!.isNotEmpty) File(picked.path!),
    ]);
  }

  Future<void> _download(SharedFile file) async {
    if (_pickerOpen) return;
    _pickerOpen = true;
    final String? path;
    try {
      path = await FilePicker.platform.saveFile(
        dialogTitle: 'Save file',
        fileName: file.name,
        lockParentWindow: true,
      );
    } catch (_) {
      _snack('The save dialog could not open.');
      return;
    } finally {
      _pickerOpen = false;
    }
    if (path == null || path.isEmpty) return;
    final transfer = _Transfer(
      name: file.name,
      upload: false,
      total: file.sizeBytes,
    );
    setState(() => _transfers.add(transfer));
    try {
      await _app.downloadSelectedSharedFile(
        file.id,
        File(path),
        onProgress: (received, total) {
          if (!mounted) return;
          setState(() {
            transfer.done = received;
            transfer.total = total ?? file.sizeBytes;
          });
        },
      );
      if (!mounted) return;
      setState(() => _transfers.remove(transfer));
      _snack('Saved ${file.name}');
    } catch (error) {
      if (!mounted) return;
      setState(() => transfer.error = _message(error));
    }
  }

  Future<String?> _askName({
    required String title,
    required String action,
    String initial = '',
  }) {
    return showDialog<String>(
      context: context,
      builder: (context) =>
          _NameDialog(title: title, action: action, initial: initial),
    );
  }

  Future<void> _run(Future<void> Function() action) async {
    try {
      await action();
    } catch (error) {
      _snack(_message(error));
    }
  }

  Future<void> _newFolder() async {
    final name = await _askName(title: 'New folder', action: 'Create');
    if (name == null) return;
    await _run(
      () => _app.createSelectedSharedFolder(name, parentId: _folderId),
    );
  }

  Future<bool> _confirm(String title, String body) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: Text(body),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    return confirmed == true;
  }

  Future<void> _folderAction(SharedFolder folder, String action) async {
    switch (action) {
      case 'open':
        _open(folder.id);
      case 'rename':
        final name = await _askName(
          title: 'Rename folder',
          action: 'Rename',
          initial: folder.name,
        );
        if (name == null || name == folder.name) return;
        await _run(() => _app.renameSelectedSharedFolder(folder.id, name));
      case 'move':
        final target = await _pickDestination(movingFolderId: folder.id);
        if (target == null) return;
        await _run(
          () => _app.moveSelectedSharedFolder(folder.id, target.folderId),
        );
      case 'delete':
        final owner = _app.selectedServerFileLibrary.canManage;
        if (!await _confirm(
          'Delete "${folder.name}"?',
          owner
              ? 'The folder and everything in it will be deleted for everyone.'
              : 'Only empty folders can be deleted.',
        )) {
          return;
        }
        await _run(() => _app.deleteSelectedSharedFolder(folder.id));
    }
  }

  Future<void> _fileAction(SharedFile file, String action) async {
    switch (action) {
      case 'download':
        await _download(file);
      case 'rename':
        final name = await _askName(
          title: 'Rename file',
          action: 'Rename',
          initial: file.name,
        );
        if (name == null || name == file.name) return;
        await _run(() => _app.renameSelectedSharedFile(file.id, name));
      case 'move':
        final target = await _pickDestination();
        if (target == null) return;
        await _run(() => _app.moveSelectedSharedFile(file.id, target.folderId));
      case 'delete':
        if (!await _confirm(
          'Delete "${file.name}"?',
          'The file will be deleted for everyone on this server.',
        )) {
          return;
        }
        await _run(() => _app.deleteSelectedSharedFile(file.id));
    }
  }

  Future<({String? folderId})?> _pickDestination({String? movingFolderId}) {
    return showDialog<({String? folderId})>(
      context: context,
      builder: (context) => _MoveDialog(
        appState: _app,
        startFolderId: _folderId,
        movingFolderId: movingFolderId,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final library = _app.selectedServerFileLibrary;
    if (!library.canView) {
      return Center(
        child: Text(
          'Shared files are not available right now.',
          style: TextStyle(
            color: NewChatColors.textMuted,
            fontWeight: FontWeight.w700,
          ),
        ),
      );
    }
    final listing = _listing;
    final body = Column(
      children: [
        _buildHeader(library),
        Divider(height: 1, color: NewChatColors.outline),
        if (_loading) const LinearProgressIndicator(minHeight: 2),
        if (_error != null) _buildError(_error!),
        Expanded(
          child: listing == null
              ? const SizedBox.shrink()
              : _buildListing(listing, library),
        ),
        if (_transfers.isNotEmpty) _buildTransfers(),
      ],
    );
    if (!library.canUpload) return body;
    return DropTarget(
      onDragEntered: (_) => setState(() => _dragActive = true),
      onDragExited: (_) => setState(() => _dragActive = false),
      onDragDone: (detail) {
        setState(() => _dragActive = false);
        unawaited(
          _uploadFiles([
            for (final item in detail.files)
              if (item.path.isNotEmpty &&
                  FileSystemEntity.isFileSync(item.path))
                File(item.path),
          ]),
        );
      },
      child: Stack(
        children: [
          body,
          if (_dragActive)
            Positioned.fill(
              child: IgnorePointer(
                child: Container(
                  margin: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: NewChatColors.accent.withValues(alpha: 0.18),
                    borderRadius: BorderRadius.circular(20),
                    border: Border.all(
                      color: NewChatColors.accentGlow,
                      width: 2,
                    ),
                  ),
                  alignment: Alignment.center,
                  child: Text(
                    'Drop files to upload them here',
                    style: TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w800,
                      color: NewChatColors.foreground,
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildHeader(ServerFileLibrary library) {
    final trail = _listing?.trail ?? const <SharedFolderCrumb>[];
    final crumbStyle = TextStyle(
      fontSize: 20,
      fontWeight: FontWeight.w800,
      color: NewChatColors.textMuted,
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 14, 16, 14),
      child: Row(
        children: [
          Icon(Icons.folder_shared_rounded, color: NewChatColors.accentGlow),
          const SizedBox(width: 10),
          Expanded(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              reverse: true,
              child: Row(
                children: [
                  InkWell(
                    key: const ValueKey('files-crumb-root'),
                    onTap: trail.isEmpty ? null : () => _open(null),
                    child: Text(
                      'Files',
                      style: trail.isEmpty
                          ? crumbStyle.copyWith(color: NewChatColors.foreground)
                          : crumbStyle,
                    ),
                  ),
                  for (var index = 0; index < trail.length; index++) ...[
                    Icon(
                      Icons.chevron_right_rounded,
                      color: NewChatColors.textMuted,
                    ),
                    InkWell(
                      onTap: index == trail.length - 1
                          ? null
                          : () => _open(trail[index].id),
                      child: Text(
                        trail[index].name,
                        style: index == trail.length - 1
                            ? crumbStyle.copyWith(
                                color: NewChatColors.foreground,
                              )
                            : crumbStyle,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
          const SizedBox(width: 12),
          if (library.maxTotalBytes > 0)
            Tooltip(
              message:
                  'Largest single file: '
                  '${formatSharedFileBytes(library.maxFileBytes)}',
              child: Text(
                '${formatSharedFileBytes(library.usedBytes)} of '
                '${formatSharedFileBytes(library.maxTotalBytes)} used',
                style: TextStyle(
                  color: NewChatColors.textMuted,
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          const SizedBox(width: 8),
          IconButton(
            tooltip: 'Refresh',
            onPressed: _loading ? null : () => unawaited(_load()),
            icon: const Icon(Icons.refresh_rounded),
          ),
          if (library.canUpload) ...[
            IconButton(
              key: const ValueKey('files-new-folder'),
              tooltip: 'New folder',
              onPressed: () => unawaited(_newFolder()),
              icon: const Icon(Icons.create_new_folder_outlined),
            ),
            const SizedBox(width: 6),
            FilledButton.icon(
              key: const ValueKey('files-upload'),
              onPressed: () => unawaited(_pickAndUpload()),
              icon: const Icon(Icons.upload_rounded, size: 18),
              label: const Text('Upload'),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildError(String error) {
    return Container(
      width: double.infinity,
      color: NewChatColors.accentTint,
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
      child: Row(
        children: [
          const Icon(Icons.error_outline_rounded, color: Color(0xFFFFB4BF)),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              error,
              style: const TextStyle(
                color: Color(0xFFFFB4BF),
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          TextButton(
            onPressed: () => unawaited(_load()),
            child: const Text('Try again'),
          ),
        ],
      ),
    );
  }

  Widget _buildListing(SharedFolderListing listing, ServerFileLibrary library) {
    if (listing.folders.isEmpty && listing.files.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.folder_open_rounded,
              size: 48,
              color: NewChatColors.textMuted,
            ),
            const SizedBox(height: 12),
            Text(
              library.canUpload
                  ? 'Nothing here yet. Upload files or drop them here.'
                  : 'Nothing here yet.',
              style: TextStyle(
                color: NewChatColors.textMuted,
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ),
      );
    }
    return ListView(
      padding: const EdgeInsets.symmetric(vertical: 6),
      children: [
        if (listing.trail.isNotEmpty)
          _row(
            icon: Icons.drive_folder_upload_outlined,
            name: '..',
            detail: 'Up one folder',
            onTap: () => _open(
              listing.trail.length > 1
                  ? listing.trail[listing.trail.length - 2].id
                  : null,
            ),
          ),
        for (final folder in listing.folders)
          _row(
            key: ValueKey('files-folder-${folder.id}'),
            icon: Icons.folder_rounded,
            iconColor: NewChatColors.warning,
            name: folder.name,
            detail: [
              if (folder.createdBy != null) folder.createdBy!.displayName,
              if (folder.createdAt != null) _date(folder.createdAt!),
            ].join(' · '),
            onTap: () => _open(folder.id),
            menu: [
              const PopupMenuItem(value: 'open', child: Text('Open')),
              if (folder.canChange) ...[
                const PopupMenuItem(value: 'rename', child: Text('Rename')),
                const PopupMenuItem(value: 'move', child: Text('Move to…')),
                const PopupMenuItem(value: 'delete', child: Text('Delete')),
              ],
            ],
            onMenu: (action) => unawaited(_folderAction(folder, action)),
          ),
        for (final file in listing.files)
          _row(
            key: ValueKey('files-file-${file.id}'),
            icon: _iconFor(file),
            name: file.name,
            size: formatSharedFileBytes(file.sizeBytes),
            detail: [
              if (file.uploadedBy != null) file.uploadedBy!.displayName,
              if (file.createdAt != null) _date(file.createdAt!),
            ].join(' · '),
            onTap: () => unawaited(_download(file)),
            menu: [
              const PopupMenuItem(value: 'download', child: Text('Download')),
              if (file.canChange) ...[
                const PopupMenuItem(value: 'rename', child: Text('Rename')),
                const PopupMenuItem(value: 'move', child: Text('Move to…')),
                const PopupMenuItem(value: 'delete', child: Text('Delete')),
              ],
            ],
            onMenu: (action) => unawaited(_fileAction(file, action)),
          ),
      ],
    );
  }

  Widget _row({
    Key? key,
    required IconData icon,
    Color? iconColor,
    required String name,
    String? size,
    String detail = '',
    required VoidCallback onTap,
    List<PopupMenuEntry<String>>? menu,
    ValueChanged<String>? onMenu,
  }) {
    return InkWell(
      key: key,
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
        child: Row(
          children: [
            Icon(icon, color: iconColor ?? NewChatColors.info, size: 26),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontWeight: FontWeight.w700,
                      color: NewChatColors.foreground,
                    ),
                  ),
                  if (detail.isNotEmpty)
                    Text(
                      detail,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12,
                        color: NewChatColors.textMuted,
                      ),
                    ),
                ],
              ),
            ),
            if (size != null)
              SizedBox(
                width: 90,
                child: Text(
                  size,
                  textAlign: TextAlign.right,
                  style: TextStyle(
                    color: NewChatColors.textMuted,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            if (menu != null && onMenu != null)
              PopupMenuButton<String>(
                tooltip: 'More',
                icon: const Icon(Icons.more_vert_rounded),
                itemBuilder: (_) => menu,
                onSelected: onMenu,
              )
            else
              const SizedBox(width: 48),
          ],
        ),
      ),
    );
  }

  Widget _buildTransfers() {
    return Container(
      constraints: const BoxConstraints(maxHeight: 180),
      decoration: BoxDecoration(
        color: NewChatColors.panelAlt,
        border: Border(top: BorderSide(color: NewChatColors.outline)),
      ),
      child: ListView(
        shrinkWrap: true,
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
        children: [
          for (final transfer in _transfers)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Row(
                children: [
                  Icon(
                    transfer.upload
                        ? Icons.upload_rounded
                        : Icons.download_rounded,
                    size: 18,
                    color: NewChatColors.textMuted,
                  ),
                  const SizedBox(width: 10),
                  SizedBox(
                    width: 220,
                    child: Text(
                      transfer.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: transfer.error != null
                        ? Text(
                            transfer.error!,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: Color(0xFFFFB4BF),
                              fontWeight: FontWeight.w600,
                            ),
                          )
                        : LinearProgressIndicator(value: transfer.fraction),
                  ),
                  if (transfer.error != null)
                    IconButton(
                      tooltip: 'Dismiss',
                      iconSize: 18,
                      onPressed: () =>
                          setState(() => _transfers.remove(transfer)),
                      icon: const Icon(Icons.close_rounded),
                    )
                  else
                    SizedBox(
                      width: 110,
                      child: Text(
                        '${formatSharedFileBytes(transfer.done)}'
                        '${transfer.total == null ? '' : ' / ${formatSharedFileBytes(transfer.total!)}'}',
                        textAlign: TextAlign.right,
                        style: TextStyle(
                          fontSize: 12,
                          color: NewChatColors.textMuted,
                        ),
                      ),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  static String _baseName(String path) {
    final parts = path.split(RegExp(r'[\\/]'));
    return parts.isEmpty ? path : parts.last;
  }

  static String _date(DateTime value) {
    final local = value.toLocal();
    String two(int n) => n.toString().padLeft(2, '0');
    return '${local.year}-${two(local.month)}-${two(local.day)} '
        '${two(local.hour)}:${two(local.minute)}';
  }

  static IconData _iconFor(SharedFile file) {
    final mime = file.mimeType.toLowerCase();
    final name = file.name.toLowerCase();
    if (mime.startsWith('image/')) return Icons.image_outlined;
    if (mime.startsWith('video/')) return Icons.movie_outlined;
    if (mime.startsWith('audio/')) return Icons.audiotrack_outlined;
    if (mime == 'application/pdf' || name.endsWith('.pdf')) {
      return Icons.picture_as_pdf_outlined;
    }
    if (RegExp(r'\.(zip|7z|rar|tar|gz|xz)$').hasMatch(name)) {
      return Icons.folder_zip_outlined;
    }
    return Icons.insert_drive_file_outlined;
  }
}

class _NameDialog extends StatefulWidget {
  final String title;
  final String action;
  final String initial;

  const _NameDialog({
    required this.title,
    required this.action,
    required this.initial,
  });

  @override
  State<_NameDialog> createState() => _NameDialogState();
}

class _NameDialogState extends State<_NameDialog> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.initial,
  );

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    final name = _controller.text.trim();
    if (name.isEmpty) return;
    Navigator.of(context).pop(name);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.title),
      content: TextField(
        key: const ValueKey('files-name-field'),
        controller: _controller,
        autofocus: true,
        maxLength: 120,
        decoration: const InputDecoration(labelText: 'Name'),
        onSubmitted: (_) => _submit(),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(onPressed: _submit, child: Text(widget.action)),
      ],
    );
  }
}

/// Lets the user browse folders and pick where to move something.
class _MoveDialog extends StatefulWidget {
  final AppState appState;
  final String? startFolderId;

  /// The folder being moved, which cannot be opened or chosen as its own
  /// destination.
  final String? movingFolderId;

  const _MoveDialog({
    required this.appState,
    required this.startFolderId,
    this.movingFolderId,
  });

  @override
  State<_MoveDialog> createState() => _MoveDialogState();
}

class _MoveDialogState extends State<_MoveDialog> {
  SharedFolderListing? _listing;
  String? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_open(widget.startFolderId));
  }

  Future<void> _open(String? folderId) async {
    setState(() {
      _listing = null;
      _error = null;
    });
    try {
      final listing = await widget.appState.fetchSelectedSharedFolder(folderId);
      if (mounted) setState(() => _listing = listing);
    } catch (error) {
      if (!mounted) return;
      setState(() => _error = error.toString().replaceFirst('Exception: ', ''));
    }
  }

  @override
  Widget build(BuildContext context) {
    final listing = _listing;
    final trail = listing?.trail ?? const <SharedFolderCrumb>[];
    final insideMoving =
        widget.movingFolderId != null &&
        trail.any((crumb) => crumb.id == widget.movingFolderId);
    return AlertDialog(
      title: Text(
        trail.isEmpty ? 'Move to Files' : 'Move to ${trail.last.name}',
      ),
      content: SizedBox(
        width: 380,
        height: 320,
        child: _error != null
            ? Center(child: Text(_error!))
            : listing == null
            ? const Center(child: CircularProgressIndicator())
            : ListView(
                children: [
                  if (trail.isNotEmpty)
                    ListTile(
                      leading: const Icon(Icons.drive_folder_upload_outlined),
                      title: const Text('..'),
                      onTap: () => unawaited(
                        _open(
                          trail.length > 1 ? trail[trail.length - 2].id : null,
                        ),
                      ),
                    ),
                  for (final folder in listing.folders)
                    if (folder.id != widget.movingFolderId)
                      ListTile(
                        leading: Icon(
                          Icons.folder_rounded,
                          color: NewChatColors.warning,
                        ),
                        title: Text(folder.name),
                        onTap: () => unawaited(_open(folder.id)),
                      ),
                ],
              ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: listing == null || insideMoving
              ? null
              : () => Navigator.of(context).pop((folderId: listing.folderId)),
          child: const Text('Move here'),
        ),
      ],
    );
  }
}
