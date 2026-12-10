import 'dart:async';
import 'dart:typed_data';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/material.dart';
import 'package:webview_all/webview_all.dart';

import '../../shared/embedded_web.dart';
import '../../app/theme.dart';
import '../../data/decrypted_attachment_preview.dart';
import '../../data/encrypted_attachment_failure.dart';
import '../../data/local_media_server.dart';
import '../../models/message_model.dart';

/// Fetches an attachment's bytes: downloaded for an ordinary chat, decrypted
/// on this device for an encrypted one.
typedef AttachmentBytesLoader = Future<Uint8List> Function();

/// Which videos and sounds play right in the chat. A playing file is held in
/// memory, so very large ones keep the plain file card.
class InlineMediaLimits {
  InlineMediaLimits._();

  static const int maxVideoBytes = 150 * 1024 * 1024;
  static const int maxAudioBytes = 100 * 1024 * 1024;

  static bool playsInline(ChatAttachment attachment) {
    if (attachment.isImage) return false;
    if (attachment.isVideo) return attachment.sizeBytes <= maxVideoBytes;
    if (attachment.isAudio) return attachment.sizeBytes <= maxAudioBytes;
    return false;
  }
}

String _loadFailureMessage(Object error, ChatAttachment attachment) {
  if (attachment.url.isEmpty) {
    return encryptedAttachmentFailureMessage(
      error,
      operation: EncryptedAttachmentOperation.preview,
    );
  }
  return 'Could not load this file. Check the connection and retry.';
}

String _formatPosition(Duration value) {
  final seconds = value.inSeconds;
  final minutes = seconds ~/ 60;
  final rest = (seconds % 60).toString().padLeft(2, '0');
  if (minutes < 60) return '$minutes:$rest';
  return '${minutes ~/ 60}:${(minutes % 60).toString().padLeft(2, '0')}:$rest';
}

/// A video attachment that plays where it sits in the chat. Nothing is
/// fetched until the person presses play.
class VideoAttachmentPlayer extends StatefulWidget {
  final ChatAttachment attachment;
  final AttachmentBytesLoader loadBytes;

  const VideoAttachmentPlayer({
    super.key,
    required this.attachment,
    required this.loadBytes,
  });

  @override
  State<VideoAttachmentPlayer> createState() => _VideoAttachmentPlayerState();
}

class _VideoAttachmentPlayerState extends State<VideoAttachmentPlayer> {
  WebViewController? _controller;
  Uri? _playerPage;
  bool _loading = false;
  String? _error;

  Future<void> _play() async {
    if (_loading || _controller != null) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    Uri? page;
    try {
      final bytes = await widget.loadBytes();
      page = await LocalMediaServer.instance.publish(
        bytes,
        mimeType: widget.attachment.mimeType,
      );
      final playerPage = page;
      await prepareEmbeddedWeb();
      final controller = WebViewController(
        onPermissionRequest: (request) {
          request.deny();
        },
      );
      // The page carries no script of its own (its policy forbids any), but
      // the built-in playback controls need the script engine on.
      await controller.setJavaScriptMode(JavaScriptMode.unrestricted);
      await controller.setNavigationDelegate(
        NavigationDelegate(
          onNavigationRequest: (request) {
            return LocalMediaServer.isSamePlayer(playerPage, request.url)
                ? NavigationDecision.navigate
                : NavigationDecision.prevent;
          },
          onWebResourceError: (error) {
            if (!mounted || error.isForMainFrame != true) return;
            _fail('This video could not be played here.');
          },
        ),
      );
      await controller.loadRequest(playerPage);
      if (!mounted) {
        await LocalMediaServer.instance.revoke(playerPage);
        return;
      }
      setState(() {
        _controller = controller;
        _playerPage = playerPage;
        _loading = false;
      });
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        Scrollable.ensureVisible(
          context,
          alignment: 0.5,
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOut,
        );
      });
    } catch (error) {
      if (page != null) await LocalMediaServer.instance.revoke(page);
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = page == null
            ? _loadFailureMessage(error, widget.attachment)
            : 'This video could not be played here.';
      });
    }
  }

  void _fail(String message) {
    final page = _playerPage;
    if (page != null) unawaited(LocalMediaServer.instance.revoke(page));
    setState(() {
      _controller = null;
      _playerPage = null;
      _loading = false;
      _error = message;
    });
  }

  @override
  void dispose() {
    final controller = _controller;
    final page = _playerPage;
    if (controller != null) {
      // Leaving the page stops the sound of a video that scrolled away.
      unawaited(
        controller.loadRequest(Uri.parse('about:blank')).catchError((_) {}),
      );
    }
    if (page != null) unawaited(LocalMediaServer.instance.revoke(page));
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final controller = _controller;
    final error = _error;
    Widget child;
    if (controller != null) {
      child = ViewportContainedWebView(controller: controller);
    } else if (_loading) {
      child = const Center(child: CircularProgressIndicator(strokeWidth: 2));
    } else {
      child = Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: _play,
          child: Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 64,
                  height: 64,
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: 0.14),
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: Colors.white.withValues(alpha: 0.5),
                    ),
                  ),
                  child: Icon(
                    error == null
                        ? Icons.play_arrow_rounded
                        : Icons.refresh_rounded,
                    size: 38,
                    color: Colors.white,
                  ),
                ),
                if (error != null) ...[
                  const SizedBox(height: 10),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: Text(
                      error,
                      textAlign: TextAlign.center,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: NewChatColors.textMuted,
                        fontSize: 12,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      );
    }

    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 520),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(16),
        child: AspectRatio(
          aspectRatio: 16 / 9,
          child: ColoredBox(
            color: Colors.black,
            child: Tooltip(
              message: controller != null || _loading
                  ? ''
                  : error == null
                  ? 'Play video'
                  : 'Try again',
              child: child,
            ),
          ),
        ),
      ),
    );
  }
}

/// A sound attachment with play, pause and a seek bar, right in the chat.
/// Nothing is fetched until the person presses play.
class AudioAttachmentPlayer extends StatefulWidget {
  final ChatAttachment attachment;
  final AttachmentBytesLoader loadBytes;

  const AudioAttachmentPlayer({
    super.key,
    required this.attachment,
    required this.loadBytes,
  });

  @override
  State<AudioAttachmentPlayer> createState() => _AudioAttachmentPlayerState();
}

class _AudioAttachmentPlayerState extends State<AudioAttachmentPlayer> {
  AudioPlayer? _player;
  DecryptedAttachmentPreview? _file;
  DeviceFileSource? _source;
  final List<StreamSubscription<Object?>> _subscriptions = [];

  bool _loading = false;
  bool _playing = false;
  bool _finished = false;
  String? _error;
  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;

  /// Where the thumb is while it is being dragged.
  double? _dragFraction;

  Future<void> _toggle() async {
    if (_loading) return;
    final player = _player;
    if (player == null) {
      await _start();
      return;
    }
    try {
      if (_playing) {
        await player.pause();
      } else if (_finished) {
        _finished = false;
        await player.play(_source!);
      } else {
        await player.resume();
      }
    } catch (_) {
      if (mounted) setState(() => _error = 'This sound could not be played.');
    }
  }

  Future<void> _start() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    DecryptedAttachmentPreview? file;
    AudioPlayer? player;
    var loaded = false;
    try {
      final bytes = await widget.loadBytes();
      loaded = true;
      file = await DecryptedAttachmentPreview.forPlayback(widget.attachment);
      await file.file.writeAsBytes(bytes, flush: true);
      await file.protect();
      if (!mounted) {
        await file.dispose();
        return;
      }
      player = AudioPlayer();
      final current = player;
      _subscriptions.addAll([
        current.onDurationChanged.listen((value) {
          if (mounted) setState(() => _duration = value);
        }),
        current.onPositionChanged.listen((value) {
          if (mounted) setState(() => _position = value);
        }),
        current.onPlayerStateChanged.listen((state) {
          if (mounted) {
            setState(() => _playing = state == PlayerState.playing);
          }
        }),
        current.onPlayerComplete.listen((_) {
          if (!mounted) return;
          setState(() {
            _playing = false;
            _finished = true;
            _position = Duration.zero;
          });
        }),
      ]);
      await current.setReleaseMode(ReleaseMode.stop);
      final mimeType = widget.attachment.mimeType.toLowerCase();
      final source = DeviceFileSource(
        file.file.path,
        mimeType: mimeType.startsWith('audio/') ? mimeType : null,
      );
      _player = current;
      _file = file;
      _source = source;
      await current.play(source);
      if (mounted) setState(() => _loading = false);
    } catch (error) {
      await _release(player: player, file: file);
      if (!mounted) return;
      setState(() {
        _loading = false;
        _playing = false;
        _error = loaded
            ? 'This sound could not be played.'
            : _loadFailureMessage(error, widget.attachment);
      });
    }
  }

  Future<void> _seek(double fraction) async {
    final player = _player;
    if (player == null || _duration <= Duration.zero) return;
    final target = _duration * fraction;
    setState(() => _position = target);
    try {
      await player.seek(target);
    } catch (_) {}
  }

  Future<void> _release({
    AudioPlayer? player,
    DecryptedAttachmentPreview? file,
  }) async {
    for (final subscription in _subscriptions) {
      unawaited(subscription.cancel());
    }
    _subscriptions.clear();
    _player = null;
    _file = null;
    _source = null;
    try {
      await player?.dispose();
    } catch (_) {}
    try {
      await file?.dispose();
    } catch (_) {}
  }

  @override
  void dispose() {
    unawaited(_release(player: _player, file: _file));
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final hasDuration = _duration > Duration.zero;
    final fraction =
        _dragFraction ??
        (hasDuration
            ? (_position.inMilliseconds / _duration.inMilliseconds).clamp(
                0.0,
                1.0,
              )
            : 0.0);
    final error = _error;

    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 520),
      child: Container(
        padding: const EdgeInsets.fromLTRB(8, 6, 14, 6),
        decoration: BoxDecoration(
          color: NewChatColors.surface,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: NewChatColors.outline),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                IconButton(
                  tooltip: _playing ? 'Pause' : 'Play',
                  onPressed: _loading ? null : _toggle,
                  icon: _loading
                      ? const SizedBox(
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : Icon(
                          _playing
                              ? Icons.pause_rounded
                              : Icons.play_arrow_rounded,
                          color: NewChatColors.accentGlow,
                          size: 28,
                        ),
                ),
                Expanded(
                  child: SliderTheme(
                    data: SliderTheme.of(context).copyWith(
                      trackHeight: 3,
                      thumbShape: const RoundSliderThumbShape(
                        enabledThumbRadius: 6,
                      ),
                      overlayShape: const RoundSliderOverlayShape(
                        overlayRadius: 12,
                      ),
                    ),
                    child: Slider(
                      value: fraction,
                      onChanged: hasDuration
                          ? (value) => setState(() => _dragFraction = value)
                          : null,
                      onChangeEnd: hasDuration
                          ? (value) {
                              setState(() => _dragFraction = null);
                              unawaited(_seek(value));
                            }
                          : null,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  hasDuration
                      ? '${_formatPosition(_position)} / '
                            '${_formatPosition(_duration)}'
                      : _formatPosition(_position),
                  style: TextStyle(
                    color: NewChatColors.textMuted,
                    fontSize: 12,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
            if (error != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 0, 0, 6),
                child: Text(
                  error,
                  style: const TextStyle(
                    color: Color(0xFFFFB4BF),
                    fontSize: 12,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// Linux desktop WebViews are native GTK overlays, so Flutter cannot clip
/// them at a scrolling viewport edge. Detach the native surface whenever the
/// complete player is not inside the message viewport. This also prevents the
/// player from painting over the composer while a message scrolls away.
class ViewportContainedWebView extends StatefulWidget {
  final WebViewController controller;

  const ViewportContainedWebView({super.key, required this.controller});

  @override
  State<ViewportContainedWebView> createState() =>
      _ViewportContainedWebViewState();
}

class _ViewportContainedWebViewState extends State<ViewportContainedWebView> {
  final GlobalKey _boundsKey = GlobalKey();
  ScrollPosition? _scrollPosition;
  bool _fullyVisible = false;
  bool _visibilityCheckScheduled = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final nextPosition = Scrollable.maybeOf(context)?.position;
    if (!identical(nextPosition, _scrollPosition)) {
      _scrollPosition?.removeListener(_scheduleVisibilityCheck);
      _scrollPosition = nextPosition;
      _scrollPosition?.addListener(_scheduleVisibilityCheck);
    }
    _scheduleVisibilityCheck();
  }

  @override
  void dispose() {
    _scrollPosition?.removeListener(_scheduleVisibilityCheck);
    super.dispose();
  }

  void _scheduleVisibilityCheck() {
    if (_visibilityCheckScheduled) return;
    _visibilityCheckScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _visibilityCheckScheduled = false;
      if (!mounted) return;
      final playerBox =
          _boundsKey.currentContext?.findRenderObject() as RenderBox?;
      final viewportBox =
          _scrollPosition?.context.storageContext.findRenderObject()
              as RenderBox?;
      var visible = false;
      if (playerBox != null &&
          viewportBox != null &&
          playerBox.hasSize &&
          viewportBox.hasSize) {
        final playerRect =
            playerBox.localToGlobal(Offset.zero) & playerBox.size;
        final viewportRect =
            viewportBox.localToGlobal(Offset.zero) & viewportBox.size;
        final intersection = playerRect.intersect(viewportRect);
        visible =
            intersection.width >= playerRect.width - 1 &&
            intersection.height >= playerRect.height - 1;
      }
      if (visible != _fullyVisible) {
        setState(() => _fullyVisible = visible);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox.expand(
      key: _boundsKey,
      child: _fullyVisible
          ? WebViewWidget(controller: widget.controller)
          : ColoredBox(
              color: Colors.black,
              child: Center(
                child: Text(
                  'Scroll the video fully into view to play',
                  style: TextStyle(color: NewChatColors.textMuted),
                ),
              ),
            ),
    );
  }
}
