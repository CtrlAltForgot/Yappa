import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../data/api_client.dart' show ApiException;
import 'window_activity.dart';

/// Tells pictures that failed to download that it is worth trying again.
///
/// A picture that fails while the server is unreachable (dropped internet, a
/// server restart during an update) would otherwise keep showing its fallback
/// until its widget is rebuilt from scratch, such as by leaving the server and
/// coming back. The app bumps this when a server connection comes back.
class NetworkAssetRetry {
  NetworkAssetRetry._();

  static final ValueNotifier<int> signal = ValueNotifier<int>(0);

  static void connectionRestored() => signal.value++;

  /// Waits between automatic retries of one failed picture. After these run
  /// out, only [connectionRestored] triggers another try.
  static const List<Duration> backoff = [
    Duration(seconds: 3),
    Duration(seconds: 6),
    Duration(seconds: 12),
    Duration(seconds: 24),
    Duration(seconds: 48),
  ];

  /// Whether retrying on a timer is pointless: the server answered and said
  /// no (missing or forbidden), as opposed to being unreachable or busy.
  static bool isPermanent(Object error) {
    if (error is! ApiException) return false;
    final status = error.statusCode;
    if (status == null) return false;
    return status >= 400 && status < 500 && status != 408 && status != 429;
  }
}

typedef NetworkAssetLoader = Future<Uint8List> Function(String url);

class NetworkAssetScope extends InheritedWidget {
  final NetworkAssetLoader loader;

  const NetworkAssetScope({
    super.key,
    required this.loader,
    required super.child,
  });

  /// The loader, or null where no scope was set up around this widget.
  static NetworkAssetLoader? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<NetworkAssetScope>()?.loader;

  static NetworkAssetLoader of(BuildContext context) {
    final scope = context
        .dependOnInheritedWidgetOfExactType<NetworkAssetScope>();
    if (scope == null) {
      throw StateError('NetworkAssetScope is missing.');
    }
    return scope.loader;
  }

  @override
  bool updateShouldNotify(NetworkAssetScope oldWidget) =>
      loader != oldWidget.loader;
}

class RoutedNetworkImage extends StatefulWidget {
  final String url;
  final double? width;
  final double? height;
  final BoxFit? fit;
  final int? cacheWidth;
  final int? cacheHeight;
  final FilterQuality filterQuality;
  final bool gaplessPlayback;
  final ImageErrorWidgetBuilder? errorBuilder;
  final ImageLoadingBuilder? loadingBuilder;

  const RoutedNetworkImage(
    this.url, {
    super.key,
    this.width,
    this.height,
    this.fit,
    this.cacheWidth,
    this.cacheHeight,
    this.filterQuality = FilterQuality.medium,
    this.gaplessPlayback = false,
    this.errorBuilder,
    this.loadingBuilder,
  });

  @override
  State<RoutedNetworkImage> createState() => _RoutedNetworkImageState();
}

class _RoutedNetworkImageState extends State<RoutedNetworkImage> {
  Future<Uint8List>? _future;
  NetworkAssetLoader? _loader;
  String? _url;
  bool _failed = false;
  int _attempts = 0;
  Timer? _retryTimer;

  @override
  void initState() {
    super.initState();
    NetworkAssetRetry.signal.addListener(_onConnectionRestored);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final loader = NetworkAssetScope.of(context);
    if (_loader != loader || _url != widget.url) {
      _loader = loader;
      _url = widget.url;
      _load();
    }
  }

  @override
  void didUpdateWidget(covariant RoutedNetworkImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.url != widget.url && _loader != null) {
      _url = widget.url;
      _load();
    }
  }

  @override
  void dispose() {
    NetworkAssetRetry.signal.removeListener(_onConnectionRestored);
    _retryTimer?.cancel();
    super.dispose();
  }

  void _load({bool resetAttempts = true}) {
    _retryTimer?.cancel();
    _retryTimer = null;
    if (resetAttempts) _attempts = 0;
    _failed = false;
    final future = _loader!(widget.url);
    _future = future;
    future.then<void>(
      (_) {},
      onError: (Object error, StackTrace _) {
        if (!mounted || !identical(_future, future)) return;
        _failed = true;
        if (NetworkAssetRetry.isPermanent(error)) return;
        if (_attempts >= NetworkAssetRetry.backoff.length) return;
        _retryTimer = Timer(NetworkAssetRetry.backoff[_attempts], () {
          if (!mounted || !_failed) return;
          _attempts += 1;
          setState(() => _load(resetAttempts: false));
        });
      },
    );
  }

  void _onConnectionRestored() {
    if (!mounted || !_failed || _loader == null) return;
    setState(_load);
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<Uint8List>(
      future: _future,
      builder: (context, snapshot) {
        if (snapshot.hasData) {
          // An animated picture holds still while the window is not in
          // front, so it costs nothing behind a game.
          return PlaysOnlyInFront(
            child: Image.memory(
              snapshot.data!,
              width: widget.width,
              height: widget.height,
              fit: widget.fit,
              cacheWidth: widget.cacheWidth,
              cacheHeight: widget.cacheHeight,
              filterQuality: widget.filterQuality,
              gaplessPlayback: widget.gaplessPlayback,
              errorBuilder: widget.errorBuilder,
            ),
          );
        }
        if (snapshot.hasError) {
          return widget.errorBuilder?.call(
                context,
                snapshot.error!,
                snapshot.stackTrace,
              ) ??
              const SizedBox.shrink();
        }
        if (widget.loadingBuilder != null) {
          return widget.loadingBuilder!(context, const SizedBox.shrink(), null);
        }
        return SizedBox(width: widget.width, height: widget.height);
      },
    );
  }
}
