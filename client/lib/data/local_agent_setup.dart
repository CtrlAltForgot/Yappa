import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// Runs one program and returns its result. Replaced in tests.
typedef AgentProcessRunner =
    Future<ProcessResult> Function(
      String executable,
      List<String> arguments, {
      Map<String, String>? environment,
    });

class LocalAgentSetupException implements Exception {
  final String message;
  const LocalAgentSetupException(this.message);

  @override
  String toString() => message;
}

class LocalAgentSetupResult {
  /// The name the server gave the agent.
  final String agentName;

  /// One line per app, e.g. "Claude desktop: added. ...".
  final List<String> apps;

  const LocalAgentSetupResult({required this.agentName, required this.apps});

  bool get needsClaudeRestart =>
      apps.any((line) => line.startsWith('Claude desktop: added'));
}

/// "Connect this computer": joins the Agents area from this computer and
/// adds Yappa as an MCP server to the agent apps installed here (Claude
/// desktop, Claude Code, Codex, Gemini CLI).
///
/// It exists because agents often cannot do this themselves: Claude
/// desktop's terminal runs in the cloud and cannot reach a home server, and
/// on the server's own network only Yappa knows the LAN route. The helper
/// script is fetched through Yappa's own connection; the invitation link
/// carries the LAN address, so the helper reaches the server the same way.
/// Nothing is left running: apps start the helper only during a session.
class LocalAgentSetup {
  final AgentProcessRunner _run;
  final String? _homeOverride;
  final bool _windows;

  LocalAgentSetup({AgentProcessRunner? run, String? home, bool? windows})
    : _run = run ?? _defaultRun,
      _homeOverride = home,
      _windows = windows ?? Platform.isWindows;

  static bool get supported =>
      Platform.isLinux || Platform.isMacOS || Platform.isWindows;

  static Future<ProcessResult> _defaultRun(
    String executable,
    List<String> arguments, {
    Map<String, String>? environment,
  }) {
    return Process.run(
      executable,
      arguments,
      environment: environment,
      runInShell: Platform.isWindows,
      stdoutEncoding: utf8,
      stderrEncoding: utf8,
    ).timeout(const Duration(seconds: 90));
  }

  String get _home {
    final override = _homeOverride;
    if (override != null) return override;
    final env = Platform.environment;
    return (_windows ? env['USERPROFILE'] : env['HOME']) ?? '';
  }

  String get helperPath => [
    _home,
    '.config',
    'yappa-agent',
    'yappa-agent.mjs',
  ].join(_windows ? r'\' : '/');

  /// A safe default agent name from this computer's name.
  static String defaultName(String hostname) {
    var base = hostname
        .split('.')
        .first
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9_-]+'), '-')
        .replaceAll(RegExp(r'^-+|-+$'), '');
    if (base.length > 24) base = base.substring(0, 24);
    if (base.length < 2) base = 'my';
    return '$base-agents';
  }

  /// Finds Node.js and the PATH the user's own terminal has, because an app
  /// started from the desktop often has a shorter PATH (nvm, Homebrew).
  Future<({String node, Map<String, String> environment})> findNode() async {
    final environment = Map<String, String>.of(Platform.environment);
    if (_windows) {
      final found = await _safeRun('where', ['node']);
      final node = _firstLine(found?.stdout);
      if (node != null) return (node: node, environment: environment);
    } else {
      final shell = environment['SHELL']?.trim().isNotEmpty == true
          ? environment['SHELL']!
          : '/bin/bash';
      final probe = await _safeRun(shell, [
        '-lic',
        r'printf "\n__YAPPA_PATH__%s\n__YAPPA_NODE__%s\n" "$PATH" "$(command -v node)"',
      ]);
      final out = '${probe?.stdout ?? ''}';
      String? marked(String marker) {
        for (final line in const LineSplitter().convert(out)) {
          if (line.startsWith(marker)) {
            final value = line.substring(marker.length).trim();
            return value.isEmpty ? null : value;
          }
        }
        return null;
      }

      final path = marked('__YAPPA_PATH__');
      if (path != null) environment['PATH'] = path;
      final node = marked('__YAPPA_NODE__');
      if (node != null && node.startsWith('/')) {
        return (node: node, environment: environment);
      }
      for (final candidate in const [
        '/usr/bin/node',
        '/usr/local/bin/node',
        '/opt/homebrew/bin/node',
      ]) {
        if (await File(candidate).exists()) {
          return (node: candidate, environment: environment);
        }
      }
    }
    throw const LocalAgentSetupException(
      'Node.js was not found on this computer. Install Node.js 18 or newer '
      '(the "nodejs" package on Linux), then try again.',
    );
  }

  Future<LocalAgentSetupResult> connect({
    required Future<Uint8List> Function() downloadHelper,
    required Future<String> Function() createInviteLink,
    required String name,
  }) async {
    final node = await findNode();

    final script = await downloadHelper();
    final head = utf8.decode(
      script.sublist(0, script.length < 64 ? script.length : 64),
      allowMalformed: true,
    );
    if (!head.startsWith('#!/usr/bin/env node')) {
      throw const LocalAgentSetupException(
        'The server did not send the agent helper. Update the server from '
        'Server Admin > Server Updates, then try again.',
      );
    }
    final file = File(helperPath);
    await file.parent.create(recursive: true);
    await file.writeAsBytes(script, flush: true);

    final link = await createInviteLink();
    final joined = await _run(node.node, [
      helperPath,
      'join',
      link,
      '--name',
      name,
      '--client',
      'this-computer',
    ], environment: node.environment);
    if (joined.exitCode != 0) {
      throw LocalAgentSetupException(
        _lastLine(joined.stderr) ?? 'Joining failed (exit ${joined.exitCode}).',
      );
    }
    final agentName =
        RegExp(r'as "([^"]+)"').firstMatch('${joined.stdout}')?.group(1) ??
        name;

    final added = await _run(node.node, [
      helperPath,
      'add-to-apps',
    ], environment: node.environment);
    if (added.exitCode != 0) {
      throw LocalAgentSetupException(
        'Joined as "$agentName", but adding Yappa to your apps failed: '
        '${_lastLine(added.stderr) ?? 'exit ${added.exitCode}'}',
      );
    }
    final apps = const LineSplitter()
        .convert('${added.stdout}')
        .map((line) => line.trim())
        .where((line) => line.contains(':'))
        .toList();
    return LocalAgentSetupResult(agentName: agentName, apps: apps);
  }

  Future<ProcessResult?> _safeRun(String executable, List<String> args) async {
    try {
      return await _run(executable, args).timeout(const Duration(seconds: 15));
    } catch (_) {
      return null;
    }
  }

  static String? _firstLine(Object? text) {
    for (final line in const LineSplitter().convert('${text ?? ''}')) {
      if (line.trim().isNotEmpty) return line.trim();
    }
    return null;
  }

  static String? _lastLine(Object? text) {
    final lines = const LineSplitter()
        .convert('${text ?? ''}')
        .where((line) => line.trim().isNotEmpty)
        .toList();
    return lines.isEmpty ? null : lines.last.trim();
  }
}
