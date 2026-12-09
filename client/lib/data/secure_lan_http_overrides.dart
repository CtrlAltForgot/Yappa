import 'dart:io';

/// Keeps the public TLS hostname while connecting LiveKit signaling over LAN.
class SecureLanHttpOverrides extends HttpOverrides {
  final String expectedHost;
  final String lanHost;
  final int lanPort;

  SecureLanHttpOverrides({
    required this.expectedHost,
    required this.lanHost,
    required this.lanPort,
  });

  @override
  HttpClient createHttpClient(SecurityContext? context) {
    // Calling HttpClient() here would invoke this override again. The base
    // implementation creates a fresh client for each HTTP/WebSocket request.
    final client = super.createHttpClient(context);
    client.findProxy = (_) => 'DIRECT';
    client.connectionTimeout = const Duration(seconds: 6);
    client.connectionFactory = (requestUri, proxyHost, proxyPort) async {
      if (proxyHost != null ||
          proxyPort != null ||
          requestUri.host.toLowerCase() != expectedHost.toLowerCase()) {
        throw const SocketException('Invalid secure LAN media route.');
      }
      final rawTask = await Socket.startConnect(lanHost, lanPort);
      final secureSocket = rawTask.socket.then(
        (socket) => SecureSocket.secure(socket, host: requestUri.host),
      );
      return ConnectionTask.fromSocket(secureSocket, rawTask.cancel);
    };
    return client;
  }
}
