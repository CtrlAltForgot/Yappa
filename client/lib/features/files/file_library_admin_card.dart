import 'dart:async';

import 'package:flutter/material.dart';

import '../../app/app_state.dart';
import '../../app/theme.dart';
import '../../models/file_library_model.dart';

/// The "Shared files" card in Server Settings, Storage: switches the file
/// area on or off, sets who can see it and who can upload, and sets its
/// space limits.
class FileLibraryAdminCard extends StatefulWidget {
  final AppState appState;

  const FileLibraryAdminCard({super.key, required this.appState});

  @override
  State<FileLibraryAdminCard> createState() => _FileLibraryAdminCardState();
}

class _FileLibraryAdminCardState extends State<FileLibraryAdminCard> {
  bool _loading = true;
  bool _saving = false;
  String? _error;
  final _totalController = TextEditingController();
  final _fileController = TextEditingController();
  SizeUnit _totalUnit = SizeUnit.gb;
  SizeUnit _fileUnit = SizeUnit.mb;

  @override
  void initState() {
    super.initState();
    widget.appState.addListener(_handleAppStateChanged);
    unawaited(_refresh());
  }

  @override
  void dispose() {
    widget.appState.removeListener(_handleAppStateChanged);
    _totalController.dispose();
    _fileController.dispose();
    super.dispose();
  }

  void _handleAppStateChanged() {
    if (mounted) setState(() {});
  }

  void _fillLimits(ServerFileLibrary library) {
    _totalUnit = SizeUnit.forBytes(library.maxTotalBytes);
    _fileUnit = SizeUnit.forBytes(library.maxFileBytes);
    _totalController.text = _totalUnit.format(library.maxTotalBytes);
    _fileController.text = _fileUnit.format(library.maxFileBytes);
  }

  /// Switching the unit keeps the same size: 1 GB becomes 1024 MB.
  void _switchUnit(
    TextEditingController controller,
    SizeUnit from,
    SizeUnit to,
  ) {
    final value = double.tryParse(controller.text.trim());
    if (value != null && from != to) {
      controller.text = to.format((value * from.bytes).round());
    }
  }

  Future<void> _refresh() async {
    await widget.appState.refreshSelectedServerFileLibrary();
    if (!mounted) return;
    _fillLimits(widget.appState.selectedServerFileLibrary);
    setState(() => _loading = false);
  }

  Future<void> _apply(Map<String, dynamic> patch) async {
    if (_saving) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final updated = await widget.appState.updateSelectedFileLibrarySettings(
        patch,
      );
      if (patch.containsKey('maxTotalBytes')) {
        setState(() => _fillLimits(updated));
      }
    } catch (error) {
      if (!mounted) return;
      _error = error.toString().replaceFirst(RegExp(r'^Exception: '), '');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  void _saveLimits() {
    final total = double.tryParse(_totalController.text.trim());
    final file = double.tryParse(_fileController.text.trim());
    if (total == null || file == null || total <= 0 || file <= 0) {
      setState(() => _error = 'Enter the limits as numbers.');
      return;
    }
    unawaited(
      _apply({
        'maxTotalBytes': _totalUnit.toBytes(total),
        'maxFileBytes': _fileUnit.toBytes(file),
      }),
    );
  }

  String _roleLabel(String role) => switch (role) {
    'owner' => 'Owner',
    'member' => 'Members',
    _ => role,
  };

  Widget _roleChips({
    required ServerFileLibrary library,
    required List<String> selected,
    required String field,
    List<String>? limitedTo,
  }) {
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        for (final role in library.availableRoles)
          FilterChip(
            label: Text(_roleLabel(role)),
            selected: selected.contains(role),
            onSelected:
                role == 'owner' ||
                    _saving ||
                    (limitedTo != null && !limitedTo.contains(role))
                ? null
                : (value) {
                    final next = [
                      for (final item in library.availableRoles)
                        if (item == role ? value : selected.contains(item))
                          item,
                    ];
                    unawaited(_apply({field: next}));
                  },
          ),
      ],
    );
  }

  Widget _limitField({
    required String key,
    required String label,
    required TextEditingController controller,
    required SizeUnit unit,
    required ValueChanged<SizeUnit> onUnit,
  }) {
    return SizedBox(
      width: 190,
      child: TextField(
        key: ValueKey(key),
        controller: controller,
        keyboardType: const TextInputType.numberWithOptions(decimal: true),
        decoration: InputDecoration(
          labelText: label,
          suffixIcon: Padding(
            padding: const EdgeInsets.only(right: 6),
            child: DropdownButtonHideUnderline(
              child: DropdownButton<SizeUnit>(
                key: ValueKey('$key-unit'),
                value: unit,
                isDense: true,
                borderRadius: BorderRadius.circular(12),
                onChanged: _saving
                    ? null
                    : (value) {
                        if (value != null) onUnit(value);
                      },
                items: [
                  for (final option in SizeUnit.values)
                    DropdownMenuItem(
                      value: option,
                      child: Text(
                        option.label,
                        style: const TextStyle(fontWeight: FontWeight.w700),
                      ),
                    ),
                ],
              ),
            ),
          ),
          suffixIconConstraints: const BoxConstraints(minWidth: 0),
        ),
      ),
    );
  }

  Widget _label(String text) => Padding(
    padding: const EdgeInsets.only(top: 18, bottom: 8),
    child: Text(
      text,
      style: const TextStyle(fontWeight: FontWeight.w800, color: Colors.white),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final library = widget.appState.selectedServerFileLibrary;
    Widget child;
    if (_loading) {
      child = const LinearProgressIndicator();
    } else if (!library.canManage) {
      child = Text(
        'Update this server\'s backend to use shared files.',
        style: TextStyle(
          color: NewChatColors.textMuted,
          fontWeight: FontWeight.w700,
        ),
      );
    } else {
      child = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Switch(
                key: const ValueKey('files-enabled'),
                value: library.enabled,
                onChanged: _saving
                    ? null
                    : (value) => unawaited(_apply({'enabled': value})),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  library.enabled
                      ? 'On. Files appears in the channel list.'
                      : 'Off',
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            '${formatSharedFileBytes(library.usedBytes)} used by '
            '${library.fileCount} ${library.fileCount == 1 ? 'file' : 'files'}',
            style: TextStyle(color: NewChatColors.textMuted),
          ),
          _label('Who can see and download'),
          _roleChips(
            library: library,
            selected: library.viewRoles,
            field: 'viewRoles',
          ),
          _label('Who can upload and make folders'),
          _roleChips(
            library: library,
            selected: library.uploadRoles,
            field: 'uploadRoles',
            limitedTo: library.viewRoles,
          ),
          _label('Space'),
          Wrap(
            spacing: 12,
            runSpacing: 12,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              _limitField(
                key: 'files-max-total',
                label: 'Total space',
                controller: _totalController,
                unit: _totalUnit,
                onUnit: (unit) => setState(() {
                  _switchUnit(_totalController, _totalUnit, unit);
                  _totalUnit = unit;
                }),
              ),
              _limitField(
                key: 'files-max-file',
                label: 'Largest file',
                controller: _fileController,
                unit: _fileUnit,
                onUnit: (unit) => setState(() {
                  _switchUnit(_fileController, _fileUnit, unit);
                  _fileUnit = unit;
                }),
              ),
              OutlinedButton(
                onPressed: _saving ? null : _saveLimits,
                child: const Text('Save limits'),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Text(
            'Members can rename, move and delete what they uploaded. The '
            'owner can change or delete anything. Shared files are stored '
            'unencrypted on the server and are included in server backups.',
            style: TextStyle(color: NewChatColors.textMuted, fontSize: 12),
          ),
          if (_error != null) ...[
            const SizedBox(height: 12),
            Text(
              _error!,
              style: const TextStyle(
                color: Color(0xFFFFB4BF),
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ],
      );
    }
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: NewChatColors.surface,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: NewChatColors.outline),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Shared files',
            style: TextStyle(
              fontSize: 18,
              fontWeight: FontWeight.w800,
              color: Colors.white,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            'A server file area where members browse, upload and download '
            'files, separate from chat attachments.',
            style: TextStyle(color: NewChatColors.textMuted),
          ),
          const SizedBox(height: 14),
          child,
        ],
      ),
    );
  }
}
