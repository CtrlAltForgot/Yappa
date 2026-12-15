import 'dart:io';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:pasteboard/pasteboard.dart';

import '../../app/theme.dart';
import '../../data/encrypted_attachment_failure.dart';
import '../../data/window_chrome.dart';
import '../../models/channel_model.dart';
import '../../models/message_model.dart';
import '../../shared/network_asset_scope.dart';
import '../../shared/window_activity.dart';
import 'emoji_catalog.dart';
import 'emoji_picker.dart';
import 'slash_command_panel.dart';
import 'slash_commands.dart';

class MessageInput extends StatefulWidget {
  final ChatChannel channel;
  final ValueChanged<String> onSend;
  final Future<void> Function(String content, List<String> attachmentIds)?
  onSendWithAttachments;
  final Future<ChatAttachment> Function(File file)? onUploadAttachment;
  final Future<void> Function(List<File> files, String content)?
  onSendEncryptedAttachment;
  final String? editingMessageId;
  final String? editingContent;
  final String? editingAuthorName;
  final Future<void> Function(String messageId, String content)? onEdit;
  final VoidCallback? onCancelEdit;
  final bool dragHandlingEnabled;

  /// Works out the slash command helper for the text typed so far. Null when
  /// this message box offers no commands.
  final SlashAssist? Function(String text)? slashAssist;

  /// An extra control shown before the text field, such as the TTS button
  /// in a voice channel's chat.
  final Widget? leadingAction;

  const MessageInput({
    super.key,
    required this.channel,
    required this.onSend,
    this.onSendWithAttachments,
    this.onUploadAttachment,
    this.onSendEncryptedAttachment,
    this.editingMessageId,
    this.editingContent,
    this.editingAuthorName,
    this.onEdit,
    this.onCancelEdit,
    this.dragHandlingEnabled = true,
    this.slashAssist,
    this.leadingAction,
  });

  @override
  State<MessageInput> createState() => MessageInputState();
}

class _SubmitMessageIntent extends Intent {
  const _SubmitMessageIntent();
}

class _PasteMessageIntent extends Intent {
  const _PasteMessageIntent();
}

class _SlashMoveIntent extends Intent {
  final int step;

  const _SlashMoveIntent(this.step);
}

class _SlashAcceptIntent extends Intent {
  const _SlashAcceptIntent();
}

class _SlashDismissIntent extends Intent {
  const _SlashDismissIntent();
}

class MessageInputState extends State<MessageInput> {
  late final TextEditingController _controller;
  late final FocusNode _focusNode;
  final List<ChatAttachment> _pendingAttachments = [];
  bool _isUploading = false;
  bool _isSending = false;
  bool _isDragActive = false;
  String? _uploadError;

  SlashAssist? _slashAssist;
  int _slashIndex = 0;

  /// The arrow keys were used, so Enter takes the highlighted choice.
  bool _slashChosenByHand = false;

  /// The text the helper was closed on with Escape; it stays closed until
  /// the text changes.
  String? _slashDismissedText;
  String _slashLastText = '';

  bool _updatingWidget = false;

  final LayerLink _emojiLink = LayerLink();
  final OverlayPortalController _emojiPortal = OverlayPortalController();
  final Object _emojiTapGroup = Object();

  bool get _slashOpen => _slashAssist != null;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController();
    _controller.addListener(_refreshSlashAssist);
    _focusNode = FocusNode();
    _windowFocused = _windowHasFocus;
    WindowChrome.state.addListener(_onWindowFocusChanged);
    WindowActivity.inFront.addListener(_onWindowFocusChanged);
  }

  /// Whether Yappa's window was focused when last checked.
  late bool _windowFocused;

  /// Yappa's own title bar knows whether the window is focused; without it
  /// the app lifecycle says the same thing.
  static bool get _windowHasFocus =>
      WindowChrome.state.value?.active ?? WindowActivity.inFront.value;

  void _onWindowFocusChanged() {
    final focused = _windowHasFocus;
    final cameBack = focused && !_windowFocused;
    _windowFocused = focused;
    if (!cameBack) return;
    // After the frame, so Flutter has first put back whatever had focus
    // when the window was left.
    final binding = WidgetsBinding.instance;
    binding.addPostFrameCallback((_) => _focusOnReturn());
    binding.ensureVisualUpdate();
  }

  /// Puts the typing cursor back in the message box when the person tabs
  /// back into Yappa, so they can type without clicking it first. Leaves
  /// focus alone when another text box has it or a dialog is open.
  void _focusOnReturn() {
    if (!mounted || _focusNode.hasFocus) return;
    final route = ModalRoute.of(context);
    if (route != null && !route.isCurrent) return;
    final current = FocusManager.instance.primaryFocus;
    final currentContext = current?.context;
    if (currentContext != null &&
        currentContext.mounted &&
        (currentContext.widget is EditableText ||
            currentContext.findAncestorStateOfType<EditableTextState>() !=
                null)) {
      return;
    }
    _focusNode.requestFocus();
  }

  void _refreshSlashAssist() {
    final value = _controller.value;
    final text = value.text;
    final cursor = value.selection.isValid && value.selection.isCollapsed
        ? value.selection.baseOffset
        : -1;
    final key = '$cursor|$text';
    if (key == _slashLastText) return;
    _slashLastText = key;

    if (key != _slashDismissedText) _slashDismissedText = null;

    SlashAssist? next;
    if (_slashDismissedText == null) {
      if (!_isEditing) next = widget.slashAssist?.call(text);
      next ??= _emojiAssistFor(text, cursor);
    }
    if (next == null && _slashAssist == null) return;
    void apply() {
      _slashAssist = next;
      _slashIndex = 0;
      _slashChosenByHand = false;
    }

    // While the widget itself is being updated a rebuild is already on the
    // way, and asking for another one is not allowed.
    if (_updatingWidget) {
      apply();
    } else {
      setState(apply);
    }
  }

  /// Suggests emojis while a `:shortcode` is typed before the cursor.
  SlashAssist? _emojiAssistFor(String text, int cursor) {
    final query = activeShortcodeQuery(text, cursor);
    if (query == null) return null;
    final matches = searchEmojis(query.query, limit: 6);
    if (matches.isEmpty) return null;
    return SlashAssist(
      syntax: const [],
      acceptOnEnter: true,
      suggestions: [
        for (final entry in matches)
          () {
            final edit = completeShortcode(text, query, entry.emoji);
            return SlashSuggestion(
              label: ':${entry.shortcode}:',
              detail: entry.name,
              completion: edit.text,
              cursor: edit.cursor,
              leading: entry.emoji,
            );
          }(),
      ],
    );
  }

  /// Puts [text] where the cursor is, replacing any selected text.
  void _insertAtCursor(String text) {
    final value = _controller.value;
    final selection = value.selection.isValid
        ? value.selection
        : TextSelection.collapsed(offset: value.text.length);
    final next = value.text.replaceRange(selection.start, selection.end, text);
    _controller.value = TextEditingValue(
      text: next,
      selection: TextSelection.collapsed(offset: selection.start + text.length),
    );
  }

  void _toggleEmojiPicker() {
    if (_emojiPortal.isShowing) {
      _closeEmojiPicker();
    } else {
      setState(_emojiPortal.show);
    }
  }

  void _closeEmojiPicker() {
    if (!_emojiPortal.isShowing) return;
    setState(_emojiPortal.hide);
    _focusNode.requestFocus();
  }

  void _onEmojiPicked(String emoji, {required bool keepOpen}) {
    _insertAtCursor(emoji);
    if (!keepOpen) _closeEmojiPicker();
  }

  void _moveSlashSelection(int step) {
    final count = _slashAssist?.suggestions.length ?? 0;
    if (count == 0) return;
    setState(() {
      _slashIndex = (_slashIndex + step) % count;
      _slashChosenByHand = true;
    });
  }

  /// Fills the message box with the highlighted choice. Returns false when
  /// there is nothing to take.
  bool _acceptSlashSuggestion([SlashSuggestion? chosen]) {
    final suggestions = _slashAssist?.suggestions ?? const [];
    if (suggestions.isEmpty) return false;
    final suggestion =
        chosen ??
        suggestions[_slashIndex < suggestions.length ? _slashIndex : 0];
    _controller.value = TextEditingValue(
      text: suggestion.completion,
      selection: TextSelection.collapsed(
        offset: suggestion.cursor ?? suggestion.completion.length,
      ),
    );
    _focusNode.requestFocus();
    return true;
  }

  void _dismissSlashAssist() {
    if (!_slashOpen) return;
    setState(() {
      _slashDismissedText = _slashLastText;
      _slashAssist = null;
    });
  }

  @override
  void didUpdateWidget(covariant MessageInput oldWidget) {
    super.didUpdateWidget(oldWidget);

    if (oldWidget.editingMessageId != widget.editingMessageId) {
      _updatingWidget = true;
      try {
        if (widget.editingMessageId == null) {
          _controller.clear();
        } else {
          _pendingAttachments.clear();
          final nextText = widget.editingContent ?? '';
          _controller.value = TextEditingValue(
            text: nextText,
            selection: TextSelection(
              baseOffset: 0,
              extentOffset: nextText.length,
            ),
          );
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted) return;
            _focusNode.requestFocus();
          });
        }
      } finally {
        _updatingWidget = false;
      }
    }
  }

  @override
  void dispose() {
    WindowChrome.state.removeListener(_onWindowFocusChanged);
    WindowActivity.inFront.removeListener(_onWindowFocusChanged);
    _controller.removeListener(_refreshSlashAssist);
    _controller.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  bool get _canAttach =>
      widget.channel.hasTextFeed &&
      (widget.onUploadAttachment != null ||
          widget.onSendEncryptedAttachment != null);
  bool get _isEditing =>
      widget.editingMessageId != null && widget.onEdit != null;

  Future<void> uploadDroppedFiles(List<File> files) async {
    await _uploadFiles(files);
  }

  /// Puts [quote] (already written as "> " lines) on its own lines at the
  /// cursor, leaves the cursor on a fresh line under it, and focuses the box.
  void insertQuote(String quote) {
    if (!mounted || quote.trim().isEmpty) return;
    final value = _controller.value;
    final text = value.text;
    final selection = value.selection;
    // Never replaces highlighted text (an edit starts fully highlighted).
    final at = selection.isValid ? selection.end : text.length;
    final before = text.substring(0, at);
    final after = text.substring(at);
    final lead = before.isEmpty || before.endsWith('\n') ? '' : '\n';
    final inserted = '$lead$quote\n';
    final trail = after.isEmpty || after.startsWith('\n') ? '' : '\n';
    _controller.value = TextEditingValue(
      text: '$before$inserted$trail$after',
      selection: TextSelection.collapsed(
        offset: before.length + inserted.length,
      ),
    );
    _focusNode.requestFocus();
  }

  /// Shows why something dropped on the chat could not be attached.
  void showAttachError(String message) {
    if (!mounted) return;
    setState(() => _uploadError = message);
  }

  Future<void> _submit() async {
    // A half-typed command or emoji is finished by Enter instead of being
    // sent.
    final assist = _slashAssist;
    if (assist != null &&
        (assist.acceptOnEnter || _slashChosenByHand) &&
        _acceptSlashSuggestion()) {
      return;
    }

    // Shortcodes that were pasted, or typed without their closing colon
    // turning them, still go out as emojis.
    final text = replaceShortcodes(_controller.text.trim());
    if (_isEditing) {
      if (text.isEmpty || _isSending) return;

      setState(() {
        _isSending = true;
        _uploadError = null;
      });

      try {
        await widget.onEdit!(widget.editingMessageId!, text);
        if (!mounted) return;
        _controller.clear();
      } catch (error) {
        if (!mounted) rethrow;
        setState(() {
          _uploadError = error.toString().replaceFirst('Exception: ', '');
        });
      } finally {
        if (mounted) {
          setState(() {
            _isSending = false;
          });
        }
      }
      return;
    }

    if (text.isEmpty && _pendingAttachments.isEmpty) return;

    if (widget.onSendWithAttachments != null) {
      setState(() {
        _isSending = true;
        _uploadError = null;
      });

      try {
        await widget.onSendWithAttachments!(
          text,
          _pendingAttachments.map((item) => item.id).toList(),
        );

        if (!mounted) return;
        _controller.clear();
        setState(() {
          _pendingAttachments.clear();
        });
      } finally {
        if (mounted) {
          setState(() {
            _isSending = false;
          });
        }
      }

      return;
    }

    if (text.isEmpty) return;
    widget.onSend(text);
    _controller.clear();
  }

  Future<void> _pickFiles() async {
    if (!_canAttach || _isUploading || _isSending) return;

    final result = await FilePicker.platform.pickFiles(
      allowMultiple: true,
      withData: false,
      lockParentWindow: true,
      type: FileType.any,
    );

    if (result == null || result.files.isEmpty) {
      return;
    }

    final files = <File>[];
    for (final picked in result.files) {
      final path = picked.path;
      if (path == null || path.isEmpty) continue;
      files.add(File(path));
    }

    if (files.isEmpty) return;
    await _uploadFiles(files);
  }

  Future<void> _pasteFromClipboard() async {
    if (_canAttach && !_isEditing && !_isUploading && !_isSending) {
      try {
        final pastedFile = await _clipboardImageFile();
        if (pastedFile != null) {
          try {
            await _uploadFiles([pastedFile]);
          } finally {
            try {
              await pastedFile.delete();
            } catch (_) {}
          }
          return;
        }
      } catch (error) {
        if (mounted) {
          setState(() {
            _uploadError =
                'Could not read the clipboard image: '
                '${error.toString().replaceFirst('Exception: ', '')}';
          });
        }
        return;
      }
    }

    final clipboardData = await Clipboard.getData(Clipboard.kTextPlain);
    final text = clipboardData?.text;
    if (text == null || text.isEmpty) {
      return;
    }

    final value = _controller.value;
    final selection = value.selection.isValid
        ? value.selection
        : TextSelection.collapsed(offset: value.text.length);
    final nextText = value.text.replaceRange(
      selection.start,
      selection.end,
      text,
    );
    _controller.value = TextEditingValue(
      text: nextText,
      selection: TextSelection.collapsed(offset: selection.start + text.length),
    );
  }

  Future<File?> _clipboardImageFile() async {
    final clipboardFiles = await Pasteboard.files();
    for (final path in clipboardFiles) {
      final file = File(path);
      final extension = file.path.split('.').last.toLowerCase();
      if (await file.exists() &&
          const {'png', 'jpg', 'jpeg', 'gif', 'webp'}.contains(extension)) {
        return _writeClipboardImage(await file.readAsBytes(), extension);
      }
    }

    final bytes = await Pasteboard.image;
    if (bytes != null && bytes.isNotEmpty) {
      return _writeClipboardImage(bytes, 'png');
    }

    return null;
  }

  Future<File> _writeClipboardImage(Uint8List bytes, String extension) async {
    final timestamp = DateTime.now().microsecondsSinceEpoch;
    final file = File(
      '${Directory.systemTemp.path}'
      '${Platform.pathSeparator}yappa-pasted-image-$timestamp.$extension',
    );
    await file.writeAsBytes(bytes, flush: true);
    return file;
  }

  Future<void> _uploadFiles(List<File> files) async {
    if (!_canAttach || _isUploading || _isSending) return;

    setState(() {
      _isUploading = true;
      _uploadError = null;
    });

    try {
      if (widget.onSendEncryptedAttachment != null) {
        final availableFiles = files
            .where((file) => file.existsSync())
            .toList(growable: false);
        if (availableFiles.isEmpty) return;
        if (availableFiles.length > 10) {
          setState(() {
            _uploadError = 'Send no more than 10 encrypted files at once.';
          });
          return;
        }
        try {
          final content = _controller.text.trim();
          await widget.onSendEncryptedAttachment!(availableFiles, content);
          if (!mounted) return;
          _controller.clear();
        } catch (error) {
          if (!mounted) return;
          setState(() {
            _uploadError = encryptedAttachmentFailureMessage(
              error,
              operation: EncryptedAttachmentOperation.send,
            );
          });
        }
        return;
      }
      for (final file in files) {
        if (!file.existsSync()) continue;

        try {
          final attachment = await widget.onUploadAttachment!(file);
          if (!mounted) return;

          setState(() {
            final exists = _pendingAttachments.any(
              (item) => item.id == attachment.id,
            );
            if (!exists) {
              _pendingAttachments.add(attachment);
            }
          });
        } catch (error) {
          if (!mounted) return;
          setState(() {
            _uploadError = error.toString().replaceFirst('Exception: ', '');
          });
          break;
        }
      }
    } finally {
      if (mounted) {
        setState(() {
          _isUploading = false;
        });
      }
    }
  }

  void _removePendingAttachment(String attachmentId) {
    setState(() {
      _pendingAttachments.removeWhere((item) => item.id == attachmentId);
    });
  }

  Widget _buildComposer() => LayoutBuilder(
    builder: (context, constraints) => _buildComposerFor(
      narrow: constraints.maxWidth < 460,
      // In the narrowest voice chat panel the text needs the room;
      // typed :shortcodes: still work there.
      showEmojiButton: constraints.maxWidth >= 280,
    ),
  );

  Widget _buildComposerFor({
    required bool narrow,
    required bool showEmojiButton,
  }) {
    final hintText = 'Message ${widget.channel.name}';

    // The voice chat panel is narrow, so the margins shrink with it.
    return Padding(
      padding: narrow
          ? const EdgeInsets.fromLTRB(8, 4, 8, 10)
          : const EdgeInsets.fromLTRB(20, 8, 20, 20),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 140),
        padding: EdgeInsets.all(narrow ? 4 : 10),
        decoration: BoxDecoration(
          color: _isDragActive
              ? NewChatColors.surface.withValues(alpha: 0.7)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(22),
          border: Border.all(
            color: _isDragActive
                ? NewChatColors.accentGlow
                : Colors.transparent,
            width: 1.4,
          ),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (_isDragActive && _canAttach)
              Container(
                width: double.infinity,
                margin: const EdgeInsets.only(bottom: 10),
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 12,
                ),
                decoration: BoxDecoration(
                  color: NewChatColors.panel,
                  borderRadius: BorderRadius.circular(18),
                  border: Border.all(color: NewChatColors.outline),
                ),
                child: Row(
                  children: [
                    Icon(
                      Icons.file_upload_rounded,
                      color: NewChatColors.accentGlow,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        'Drop files here to attach them',
                        style: TextStyle(
                          color: NewChatColors.textMuted,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            if (_isEditing)
              Container(
                width: double.infinity,
                margin: const EdgeInsets.only(bottom: 10),
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 12,
                ),
                decoration: BoxDecoration(
                  color: NewChatColors.panel,
                  borderRadius: BorderRadius.circular(18),
                  border: Border.all(color: NewChatColors.outline),
                ),
                child: Row(
                  children: [
                    Icon(Icons.edit_rounded, color: NewChatColors.accentGlow),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        widget.editingAuthorName == null ||
                                widget.editingAuthorName!.trim().isEmpty
                            ? 'Editing message'
                            : "Editing ${widget.editingAuthorName!}'s message",
                        style: TextStyle(
                          color: NewChatColors.textMuted,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    TextButton(
                      onPressed: _isSending ? null : widget.onCancelEdit,
                      child: const Text('Cancel'),
                    ),
                  ],
                ),
              ),
            if (_pendingAttachments.isNotEmpty)
              Container(
                width: double.infinity,
                margin: const EdgeInsets.only(bottom: 10),
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: NewChatColors.panel,
                  borderRadius: BorderRadius.circular(18),
                  border: Border.all(color: NewChatColors.outline),
                ),
                child: Wrap(
                  spacing: 10,
                  runSpacing: 10,
                  children: _pendingAttachments
                      .map(
                        (attachment) => _PendingAttachmentChip(
                          attachment: attachment,
                          onRemove: () =>
                              _removePendingAttachment(attachment.id),
                        ),
                      )
                      .toList(),
                ),
              ),
            if (_uploadError != null)
              Container(
                width: double.infinity,
                margin: const EdgeInsets.only(bottom: 10),
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: NewChatColors.accentTint,
                  borderRadius: BorderRadius.circular(18),
                  border: Border.all(color: const Color(0xFF6B2833)),
                ),
                child: Text(
                  _uploadError!,
                  style: const TextStyle(color: Color(0xFFFFB4BF)),
                ),
              ),
            AnimatedSize(
              duration: const Duration(milliseconds: 140),
              curve: Curves.easeOutCubic,
              alignment: Alignment.bottomCenter,
              child: _slashAssist == null
                  ? const SizedBox(width: double.infinity)
                  : SlashCommandPanel(
                      assist: _slashAssist!,
                      selectedIndex: _slashIndex,
                      onHover: (index) {
                        if (index == _slashIndex) return;
                        setState(() => _slashIndex = index);
                      },
                      onAccept: _acceptSlashSuggestion,
                    ),
            ),
            // One box holds everything, so the text keeps the width that is
            // left however narrow the panel is.
            ListenableBuilder(
              listenable: _focusNode,
              builder: (context, child) => AnimatedContainer(
                key: const ValueKey('composer-box'),
                duration: const Duration(milliseconds: 120),
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                // A soft pill with no outline. Focus shows as a glow of the
                // accent under it rather than a line around it.
                decoration: BoxDecoration(
                  color: Color.alphaBlend(
                    const Color(0x12FFFFFF),
                    NewChatColors.panel,
                  ),
                  borderRadius: BorderRadius.circular(24),
                  boxShadow: [
                    BoxShadow(
                      color: NewChatColors.accentSoft.withValues(
                        alpha: _focusNode.hasFocus ? 0.38 : 0,
                      ),
                      blurRadius: 26,
                      spreadRadius: -6,
                    ),
                  ],
                ),
                child: child,
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  _ComposerTool(
                    key: const ValueKey('composer-attach'),
                    icon: _isEditing
                        ? Icons.edit_outlined
                        : Icons.attach_file_rounded,
                    tooltip: _isEditing
                        ? 'Editing your message'
                        : 'Attach files',
                    onTap: _isEditing ? null : (_canAttach ? _pickFiles : null),
                    busy: _isUploading,
                  ),
                  const SizedBox(width: 4),
                  Expanded(
                    child: Shortcuts(
                      shortcuts: <ShortcutActivator, Intent>{
                        SingleActivator(LogicalKeyboardKey.enter):
                            const _SubmitMessageIntent(),
                        SingleActivator(LogicalKeyboardKey.numpadEnter):
                            const _SubmitMessageIntent(),
                        SingleActivator(LogicalKeyboardKey.keyV, control: true):
                            const _PasteMessageIntent(),
                        SingleActivator(LogicalKeyboardKey.keyV, meta: true):
                            const _PasteMessageIntent(),
                        if (_slashOpen) ...<ShortcutActivator, Intent>{
                          SingleActivator(LogicalKeyboardKey.arrowUp):
                              const _SlashMoveIntent(-1),
                          SingleActivator(LogicalKeyboardKey.arrowDown):
                              const _SlashMoveIntent(1),
                          SingleActivator(LogicalKeyboardKey.tab):
                              const _SlashAcceptIntent(),
                          SingleActivator(LogicalKeyboardKey.escape):
                              const _SlashDismissIntent(),
                        },
                      },
                      child: Actions(
                        actions: <Type, Action<Intent>>{
                          _SubmitMessageIntent:
                              CallbackAction<_SubmitMessageIntent>(
                                onInvoke: (intent) {
                                  _submit();
                                  return null;
                                },
                              ),
                          _PasteMessageIntent:
                              CallbackAction<_PasteMessageIntent>(
                                onInvoke: (intent) {
                                  _pasteFromClipboard();
                                  return null;
                                },
                              ),
                          _SlashMoveIntent: CallbackAction<_SlashMoveIntent>(
                            onInvoke: (intent) {
                              _moveSlashSelection(intent.step);
                              return null;
                            },
                          ),
                          _SlashAcceptIntent:
                              CallbackAction<_SlashAcceptIntent>(
                                onInvoke: (intent) {
                                  _acceptSlashSuggestion();
                                  return null;
                                },
                              ),
                          _SlashDismissIntent:
                              CallbackAction<_SlashDismissIntent>(
                                onInvoke: (intent) {
                                  _dismissSlashAssist();
                                  return null;
                                },
                              ),
                        },
                        child: TextField(
                          controller: _controller,
                          focusNode: _focusNode,
                          inputFormatters: const [ShortcodeEmojiFormatter()],
                          keyboardType: TextInputType.multiline,
                          textInputAction: TextInputAction.newline,
                          minLines: 1,
                          maxLines: 6,
                          decoration: InputDecoration(
                            hintText: _isEditing
                                ? 'Edit your message'
                                : hintText,
                            // A long channel name is cut short rather than
                            // wrapped, which made the box grow tall.
                            hintMaxLines: 1,
                            isDense: true,
                            filled: false,
                            border: InputBorder.none,
                            enabledBorder: InputBorder.none,
                            focusedBorder: InputBorder.none,
                            contentPadding: const EdgeInsets.symmetric(
                              horizontal: 4,
                              vertical: 10,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 4),
                  if (showEmojiButton) _buildEmojiButton(),
                  ?widget.leadingAction,
                  _ComposerTool(
                    key: const ValueKey('composer-send'),
                    icon: _isEditing ? Icons.check_rounded : Icons.send_rounded,
                    tooltip: _isEditing ? 'Save' : 'Send',
                    onTap: _isSending ? null : _submit,
                    busy: _isSending,
                    filled: true,
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildEmojiButton() {
    return TapRegion(
      groupId: _emojiTapGroup,
      child: CompositedTransformTarget(
        link: _emojiLink,
        child: OverlayPortal(
          controller: _emojiPortal,
          overlayChildBuilder: (context) {
            final screen = MediaQuery.sizeOf(context);
            final width = (screen.width - 24).clamp(260.0, 360.0);
            final height = (screen.height - 140).clamp(220.0, 420.0);
            return Positioned(
              left: 0,
              top: 0,
              child: CompositedTransformFollower(
                link: _emojiLink,
                targetAnchor: Alignment.topRight,
                followerAnchor: Alignment.bottomRight,
                offset: const Offset(0, -10),
                child: TapRegion(
                  groupId: _emojiTapGroup,
                  onTapOutside: (_) => _closeEmojiPicker(),
                  child: EmojiPicker(
                    width: width,
                    height: height,
                    onPicked: _onEmojiPicked,
                    onClose: _closeEmojiPicker,
                  ),
                ),
              ),
            );
          },
          child: _ComposerTool(
            key: const ValueKey('composer-emoji'),
            icon: _emojiPortal.isShowing
                ? Icons.emoji_emotions_rounded
                : Icons.emoji_emotions_outlined,
            tooltip: 'Emoji',
            onTap: _toggleEmojiPicker,
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.dragHandlingEnabled) {
      return _buildComposer();
    }

    return DropTarget(
      onDragDone: (detail) async {
        if (!_canAttach) return;

        final files = <File>[];
        for (final item in detail.files) {
          final path = item.path;
          if (path.isEmpty) continue;
          files.add(File(path));
        }

        if (mounted) {
          setState(() {
            _isDragActive = false;
          });
        }

        if (files.isEmpty) return;
        await _uploadFiles(files);
      },
      onDragEntered: (_) {
        if (!_canAttach) return;
        setState(() {
          _isDragActive = true;
        });
      },
      onDragExited: (_) {
        if (!_canAttach) return;
        setState(() {
          _isDragActive = false;
        });
      },
      child: _buildComposer(),
    );
  }
}

/// A small button inside the message box.
class _ComposerTool extends StatelessWidget {
  final IconData icon;
  final String tooltip;
  final VoidCallback? onTap;
  final bool busy;

  /// The send button stands out in the accent colour.
  final bool filled;

  const _ComposerTool({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.onTap,
    this.busy = false,
    this.filled = false,
  });

  @override
  Widget build(BuildContext context) {
    final disabled = onTap == null;
    final Color color = filled
        ? Colors.white
        : disabled
        ? NewChatColors.textMuted.withValues(alpha: 0.5)
        : NewChatColors.textMuted;

    return Tooltip(
      message: tooltip,
      child: InkWell(
        onTap: disabled || busy ? null : onTap,
        mouseCursor: disabled || busy
            ? SystemMouseCursors.basic
            : SystemMouseCursors.click,
        borderRadius: BorderRadius.circular(12),
        child: Container(
          width: 36,
          height: 36,
          decoration: BoxDecoration(
            gradient: filled ? yappaAccentGradient() : null,
            borderRadius: BorderRadius.circular(18),
          ),
          child: busy
              ? const Padding(
                  padding: EdgeInsets.all(10),
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : Icon(icon, size: 20, color: color),
        ),
      ),
    );
  }
}

class _PendingAttachmentChip extends StatelessWidget {
  final ChatAttachment attachment;
  final VoidCallback onRemove;

  const _PendingAttachmentChip({
    required this.attachment,
    required this.onRemove,
  });

  @override
  Widget build(BuildContext context) {
    final isImage = attachment.isImage;

    return Container(
      width: isImage ? 164 : 260,
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: NewChatColors.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: NewChatColors.outline),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (isImage)
            ClipRRect(
              borderRadius: BorderRadius.circular(10),
              child: Container(
                height: 110,
                width: double.infinity,
                color: Colors.transparent,
                child: RoutedNetworkImage(
                  attachment.url,
                  fit: BoxFit.contain,
                  errorBuilder: (context, error, stackTrace) {
                    return Center(
                      child: Icon(
                        Icons.broken_image_rounded,
                        color: NewChatColors.textMuted,
                      ),
                    );
                  },
                  loadingBuilder: (context, child, progress) {
                    if (progress == null) return child;
                    return const Center(
                      child: CircularProgressIndicator(strokeWidth: 2),
                    );
                  },
                ),
              ),
            )
          else
            Row(
              children: [
                Icon(
                  attachment.isVideo
                      ? Icons.movie_rounded
                      : attachment.isAudio
                      ? Icons.audiotrack_rounded
                      : Icons.insert_drive_file_rounded,
                  size: 16,
                  color: NewChatColors.accentGlow,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    attachment.name,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ],
            ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: Text(
                  attachment.name,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              InkWell(
                onTap: onRemove,
                mouseCursor: SystemMouseCursors.click,
                borderRadius: BorderRadius.circular(10),
                child: const Padding(
                  padding: EdgeInsets.all(2),
                  child: Icon(Icons.close_rounded, size: 16),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
