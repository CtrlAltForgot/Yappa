import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;

/// Identifies the packaged build that is running.
///
/// Release packages carry a `yappa-build.json` file beside the executable.
/// Local development builds do not, which keeps the updater switched off for
/// them.
class YappaBuildInfo {
  static const fileName = 'yappa-build.json';

  final String version;
  final String commit;
  final DateTime committedAt;

  const YappaBuildInfo({
    required this.version,
    required this.commit,
    required this.committedAt,
  });

  static final RegExp _commitPattern = RegExp(r'^[a-f0-9]{40}$');

  static YappaBuildInfo? tryParse(String source) {
    try {
      final decoded = jsonDecode(source);
      if (decoded is! Map) return null;
      final commit = (decoded['commit'] ?? '').toString().trim().toLowerCase();
      final committedAt = DateTime.tryParse(
        (decoded['committedAt'] ?? '').toString().trim(),
      );
      if (!_commitPattern.hasMatch(commit) || committedAt == null) {
        return null;
      }
      return YappaBuildInfo(
        version: (decoded['version'] ?? '').toString().trim(),
        commit: commit,
        committedAt: committedAt.toUtc(),
      );
    } catch (_) {
      return null;
    }
  }

  static Future<YappaBuildInfo?> readFromDirectory(Directory directory) async {
    try {
      final file = File(_join(directory.path, fileName));
      if (!await file.exists()) return null;
      return tryParse(await file.readAsString());
    } catch (_) {
      return null;
    }
  }

  static Future<YappaBuildInfo?> readInstalled() {
    return readFromDirectory(File(Platform.resolvedExecutable).parent);
  }
}

enum AppUpdatePlatform {
  linuxX64('-linux-x64.tar.gz'),
  windowsX64('-windows-x64.zip');

  final String packageSuffix;

  const AppUpdatePlatform(this.packageSuffix);

  static AppUpdatePlatform? get current {
    if (Platform.isLinux) return AppUpdatePlatform.linuxX64;
    if (Platform.isWindows) return AppUpdatePlatform.windowsX64;
    return null;
  }
}

/// One published Yappa release that is newer than the running build.
class AppUpdateRelease {
  final String tag;
  final String commit;
  final DateTime publishedAt;
  final String packageName;
  final Uri packageUrl;
  final int packageSize;

  /// Lowercase SHA-256 from GitHub's asset metadata, when it supplied one.
  final String? packageSha256;

  /// The release's separate `.sha256` asset, when it has one.
  final Uri? checksumUrl;
  final Uri pageUrl;

  const AppUpdateRelease({
    required this.tag,
    required this.commit,
    required this.publishedAt,
    required this.packageName,
    required this.packageUrl,
    required this.packageSize,
    required this.packageSha256,
    required this.checksumUrl,
    required this.pageUrl,
  });
}

class AppUpdateException implements Exception {
  final String message;

  const AppUpdateException(this.message);

  @override
  String toString() => message;
}

/// An update that has been downloaded, verified, and unpacked next to the
/// current installation, ready to be swapped in.
class PreparedAppUpdate {
  final AppUpdateRelease release;
  final Directory installDirectory;
  final Directory stagingRoot;
  final Directory stagedApp;

  const PreparedAppUpdate({
    required this.release,
    required this.installDirectory,
    required this.stagingRoot,
    required this.stagedApp,
  });
}

String _join(String first, String second) {
  final separator = Platform.pathSeparator;
  if (first.endsWith(separator)) return '$first$second';
  return '$first$separator$second';
}

final RegExp _releaseTagPattern = RegExp(
  r'^v[0-9]+\.[0-9]+\.[0-9]+(-dev\.[0-9]{8}(\.[0-9]+)?)?$',
);
final RegExp _fullCommitPattern = RegExp(r'^[a-f0-9]{40}$');
final RegExp _bodyCommitPattern = RegExp(
  r'Exact source commit:\s*`?([a-f0-9]{40})`?',
);
final RegExp _sha256Pattern = RegExp(r'[a-fA-F0-9]{64}');

/// Picks the newest published release that carries a verifiable package for
/// [platform] and is newer than [build]. Returns null when the running build
/// is already that release, or is newer than everything published.
AppUpdateRelease? selectAppUpdate({
  required Object? releases,
  required AppUpdatePlatform platform,
  required YappaBuildInfo build,
  String repository = AppUpdateService.defaultRepository,
}) {
  if (releases is! List) return null;
  final downloadPrefix = 'https://github.com/$repository/releases/download/';
  final pagePrefix = 'https://github.com/$repository/releases/';

  AppUpdateRelease? newest;
  for (final entry in releases) {
    if (entry is! Map) continue;
    if (entry['draft'] == true) continue;

    final tag = (entry['tag_name'] ?? '').toString();
    if (!_releaseTagPattern.hasMatch(tag)) continue;

    final publishedAt = DateTime.tryParse(
      (entry['published_at'] ?? '').toString(),
    );
    if (publishedAt == null) continue;

    var commit = (entry['target_commitish'] ?? '').toString().toLowerCase();
    if (!_fullCommitPattern.hasMatch(commit)) {
      final match = _bodyCommitPattern.firstMatch(
        (entry['body'] ?? '').toString(),
      );
      if (match == null) continue;
      commit = match.group(1)!;
    }

    final assets = entry['assets'];
    if (assets is! List) continue;

    Map<dynamic, dynamic>? package;
    for (final asset in assets) {
      if (asset is! Map) continue;
      final name = (asset['name'] ?? '').toString();
      final state = (asset['state'] ?? 'uploaded').toString();
      if (name.startsWith('Yappa-') &&
          name.endsWith(platform.packageSuffix) &&
          state == 'uploaded') {
        package = asset;
        break;
      }
    }
    if (package == null) continue;

    final packageName = package['name'].toString();
    final packageUrlText = (package['browser_download_url'] ?? '').toString();
    if (!packageUrlText.startsWith(downloadPrefix)) continue;
    final packageUrl = Uri.tryParse(packageUrlText);
    if (packageUrl == null) continue;

    final sizeValue = package['size'];
    final packageSize = sizeValue is num ? sizeValue.toInt() : 0;
    if (packageSize <= 0 || packageSize > AppUpdateService.maxPackageBytes) {
      continue;
    }

    String? packageSha256;
    final digest = (package['digest'] ?? '').toString().toLowerCase();
    if (digest.startsWith('sha256:') &&
        RegExp(r'^[a-f0-9]{64}$').hasMatch(digest.substring(7))) {
      packageSha256 = digest.substring(7);
    }

    Uri? checksumUrl;
    for (final asset in assets) {
      if (asset is! Map) continue;
      if ((asset['name'] ?? '').toString() != '$packageName.sha256') continue;
      final text = (asset['browser_download_url'] ?? '').toString();
      if (text.startsWith(downloadPrefix)) {
        checksumUrl = Uri.tryParse(text);
      }
      break;
    }
    // Never offer a package whose integrity cannot be checked.
    if (packageSha256 == null && checksumUrl == null) continue;

    final pageUrlText = (entry['html_url'] ?? '').toString();
    final pageUrl = pageUrlText.startsWith(pagePrefix)
        ? Uri.tryParse(pageUrlText)
        : null;

    final candidate = AppUpdateRelease(
      tag: tag,
      commit: commit,
      publishedAt: publishedAt.toUtc(),
      packageName: packageName,
      packageUrl: packageUrl,
      packageSize: packageSize,
      packageSha256: packageSha256,
      checksumUrl: checksumUrl,
      pageUrl: pageUrl ?? Uri.parse('${pagePrefix}tag/$tag'),
    );
    if (newest == null || candidate.publishedAt.isAfter(newest.publishedAt)) {
      newest = candidate;
    }
  }

  if (newest == null) return null;
  if (newest.commit == build.commit) return null;
  if (!newest.publishedAt.isAfter(build.committedAt)) return null;
  return newest;
}

/// Finds, downloads, verifies and installs Yappa desktop updates published on
/// the project's GitHub Releases page.
class AppUpdateService {
  static const defaultRepository = 'CtrlAltForgot/Yappa';
  static const maxPackageBytes = 600 * 1024 * 1024;

  final String repository;
  final http.Client Function() _createClient;

  // The last release list and its ETag, so repeat checks can be answered by
  // GitHub with an empty "not modified" reply.
  String? _releasesEtag;
  Object? _cachedReleases;

  AppUpdateService({
    this.repository = defaultRepository,
    http.Client Function()? createClient,
  }) : _createClient = createClient ?? http.Client.new;

  // Everyday pretests are Linux-only, so the newest release with a Windows
  // package can sit well behind the newest release. Ask for a full page.
  Uri get _releasesUri => Uri.parse(
    'https://api.github.com/repos/$repository/releases?per_page=100',
  );

  static const Map<String, String> _headers = {
    'Accept': 'application/vnd.github+json',
    'User-Agent': 'Yappa-Updater',
  };

  /// Returns the release to offer, or null when there is nothing newer.
  Future<AppUpdateRelease?> check({
    required YappaBuildInfo build,
    required AppUpdatePlatform platform,
  }) async {
    final client = _createClient();
    try {
      final knownEtag = _releasesEtag;
      final knownReleases = _cachedReleases;
      final response = await client
          .get(
            _releasesUri,
            headers: {
              ..._headers,
              if (knownEtag != null && knownReleases != null)
                'If-None-Match': knownEtag,
            },
          )
          .timeout(const Duration(seconds: 20));
      final Object? releases;
      if (response.statusCode == 304 && knownReleases != null) {
        releases = knownReleases;
      } else if (response.statusCode == 200) {
        releases = jsonDecode(response.body);
        final etag = response.headers['etag'];
        if (etag != null && etag.isNotEmpty) {
          _releasesEtag = etag;
          _cachedReleases = releases;
        } else {
          _releasesEtag = null;
          _cachedReleases = null;
        }
      } else {
        throw AppUpdateException(
          'The update server answered with HTTP ${response.statusCode}.',
        );
      }
      return selectAppUpdate(
        releases: releases,
        platform: platform,
        build: build,
        repository: repository,
      );
    } on AppUpdateException {
      rethrow;
    } on TimeoutException {
      throw const AppUpdateException('The update check timed out.');
    } on FormatException {
      throw const AppUpdateException('The update list could not be read.');
    } on SocketException {
      throw const AppUpdateException('The update server is unreachable.');
    } on http.ClientException {
      throw const AppUpdateException('The update server is unreachable.');
    } finally {
      client.close();
    }
  }

  /// Downloads [release], checks its SHA-256, and unpacks it beside
  /// [installDirectory]. Nothing in the current installation is touched.
  Future<PreparedAppUpdate> prepare({
    required AppUpdateRelease release,
    required AppUpdatePlatform platform,
    Directory? installDirectory,
    void Function(double fraction)? onProgress,
  }) async {
    final install =
        installDirectory ?? File(Platform.resolvedExecutable).parent;
    final parent = install.parent;
    if (parent.path == install.path) {
      throw const AppUpdateException(
        'Yappa cannot update itself from this folder.',
      );
    }
    if (!await _isWritable(install) || !await _isWritable(parent)) {
      throw const AppUpdateException(
        'Yappa cannot write to the folder it is installed in.',
      );
    }

    final stagingRoot = Directory(
      _join(parent.path, '.yappa-update-${_randomToken()}'),
    );
    await stagingRoot.create();
    try {
      final client = _createClient();
      late final File package;
      try {
        final expected =
            release.packageSha256 ?? await _fetchChecksum(client, release);
        package = await _download(
          client: client,
          release: release,
          destination: File(_join(stagingRoot.path, 'package')),
          expectedSha256: expected,
          onProgress: onProgress,
        );
      } finally {
        client.close();
      }

      final extracted = Directory(_join(stagingRoot.path, 'extracted'));
      await extracted.create();
      await _extract(package: package, into: extracted, platform: platform);
      await package.delete();

      final stagedApp = await _locateApp(extracted, platform);
      final stagedBuild = await YappaBuildInfo.readFromDirectory(stagedApp);
      if (stagedBuild == null || stagedBuild.commit != release.commit) {
        throw const AppUpdateException(
          'The downloaded update does not match its release.',
        );
      }

      return PreparedAppUpdate(
        release: release,
        installDirectory: install,
        stagingRoot: stagingRoot,
        stagedApp: stagedApp,
      );
    } catch (_) {
      await discardStaging(stagingRoot);
      rethrow;
    }
  }

  /// Starts the helper that swaps [update] in once process [processId] has
  /// exited, and returns the helper process. The caller must exit promptly
  /// afterwards.
  Future<Process> startInstall({
    required PreparedAppUpdate update,
    required AppUpdatePlatform platform,
    int? processId,
    bool relaunch = true,
  }) async {
    final waitFor = processId ?? pid;
    final launchFlag = relaunch ? '1' : '0';
    switch (platform) {
      case AppUpdatePlatform.linuxX64:
        final script = File(_join(update.stagingRoot.path, 'apply-update.sh'));
        await script.writeAsString(linuxInstallScript);
        return Process.start(
          '/bin/bash',
          [
            script.path,
            '$waitFor',
            update.installDirectory.path,
            update.stagedApp.path,
            update.stagingRoot.path,
            launchFlag,
          ],
          workingDirectory: update.stagingRoot.parent.path,
          mode: ProcessStartMode.detached,
        );
      case AppUpdatePlatform.windowsX64:
        final script = File(_join(update.stagingRoot.path, 'apply-update.ps1'));
        await script.writeAsString(windowsInstallScript);
        // Windows PowerShell does not start without a console, which a
        // detached process lacks. An ordinary child gets a hidden console and
        // keeps running after Yappa exits.
        return Process.start(
          _windowsSystemTool(r'WindowsPowerShell\v1.0\powershell.exe'),
          [
            '-NoProfile',
            '-NonInteractive',
            '-InputFormat',
            'None',
            '-ExecutionPolicy',
            'Bypass',
            '-WindowStyle',
            'Hidden',
            '-File',
            script.path,
            '-ProcessId',
            '$waitFor',
            '-Install',
            update.installDirectory.path,
            '-Staged',
            update.stagedApp.path,
            '-StagingRoot',
            update.stagingRoot.path,
            '-Launch',
            launchFlag,
          ],
          workingDirectory: update.stagingRoot.parent.path,
          mode: ProcessStartMode.normal,
        );
    }
  }

  static Future<void> discardStaging(Directory stagingRoot) async {
    try {
      if (await stagingRoot.exists()) {
        await stagingRoot.delete(recursive: true);
      }
    } catch (_) {}
  }

  Future<String> _fetchChecksum(
    http.Client client,
    AppUpdateRelease release,
  ) async {
    final url = release.checksumUrl;
    if (url == null) {
      throw const AppUpdateException('This update has no published checksum.');
    }
    final response = await client
        .get(url, headers: const {'User-Agent': 'Yappa-Updater'})
        .timeout(const Duration(seconds: 30));
    if (response.statusCode != 200 || response.bodyBytes.length > 4096) {
      throw const AppUpdateException(
        'The update checksum could not be downloaded.',
      );
    }
    final match = _sha256Pattern.firstMatch(response.body);
    if (match == null) {
      throw const AppUpdateException('The update checksum is not valid.');
    }
    return match.group(0)!.toLowerCase();
  }

  Future<File> _download({
    required http.Client client,
    required AppUpdateRelease release,
    required File destination,
    required String expectedSha256,
    void Function(double fraction)? onProgress,
  }) async {
    final request = http.Request('GET', release.packageUrl)
      ..headers['User-Agent'] = 'Yappa-Updater';
    final response = await client
        .send(request)
        .timeout(const Duration(seconds: 30));
    if (response.statusCode != 200) {
      throw AppUpdateException(
        'The update download failed with HTTP ${response.statusCode}.',
      );
    }

    final digestSink = _DigestSink();
    final hasher = sha256.startChunkedConversion(digestSink);
    final output = destination.openWrite();
    var received = 0;
    try {
      await for (final chunk in response.stream.timeout(
        const Duration(seconds: 60),
      )) {
        received += chunk.length;
        if (received > maxPackageBytes || received > release.packageSize) {
          throw const AppUpdateException(
            'The update download is larger than its release says.',
          );
        }
        hasher.add(chunk);
        output.add(chunk);
        onProgress?.call(received / release.packageSize);
      }
      await output.flush();
    } on TimeoutException {
      throw const AppUpdateException('The update download stalled.');
    } finally {
      await output.close();
    }
    hasher.close();

    if (received != release.packageSize) {
      throw const AppUpdateException('The update download was incomplete.');
    }
    if (digestSink.value.toString() != expectedSha256.toLowerCase()) {
      throw const AppUpdateException(
        'The update failed its checksum and was discarded.',
      );
    }
    return destination;
  }

  Future<void> _extract({
    required File package,
    required Directory into,
    required AppUpdatePlatform platform,
  }) async {
    final ProcessResult result;
    switch (platform) {
      case AppUpdatePlatform.linuxX64:
        result = await Process.run('tar', [
          '-xzf',
          package.path,
          '-C',
          into.path,
        ]);
      case AppUpdatePlatform.windowsX64:
        // Windows ships bsdtar, which reads zip archives.
        result = await Process.run(_windowsSystemTool('tar.exe'), [
          '-xf',
          package.path,
          '-C',
          into.path,
        ]);
    }
    if (result.exitCode != 0) {
      throw const AppUpdateException('The update could not be unpacked.');
    }
  }

  Future<Directory> _locateApp(
    Directory extracted,
    AppUpdatePlatform platform,
  ) async {
    final executable = switch (platform) {
      AppUpdatePlatform.linuxX64 => 'Yappa',
      AppUpdatePlatform.windowsX64 => 'yappa.exe',
    };
    final candidates = <Directory>[extracted];
    await for (final entity in extracted.list(followLinks: false)) {
      if (entity is Directory) candidates.add(entity);
    }
    for (final candidate in candidates) {
      if (await File(_join(candidate.path, executable)).exists()) {
        return candidate;
      }
    }
    throw const AppUpdateException(
      'The downloaded update does not contain Yappa.',
    );
  }

  static Future<bool> _isWritable(Directory directory) async {
    final probe = File(
      _join(directory.path, '.yappa-write-test-${_randomToken()}'),
    );
    try {
      await probe.writeAsString('');
      await probe.delete();
      return true;
    } catch (_) {
      return false;
    }
  }

  static String _randomToken() {
    final random = Random.secure();
    return List.generate(
      8,
      (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
  }

  static String _windowsSystemTool(String relativePath) {
    final root = Platform.environment['SystemRoot'] ?? r'C:\Windows';
    return '$root\\System32\\$relativePath';
  }

  /// Waits for the running Yappa to exit, replaces the whole install folder
  /// with the staged one, and starts the new build. If the swap fails the
  /// previous folder is put back.
  static const String linuxInstallScript = r'''#!/usr/bin/env bash
set -u
app_pid="$1"
install="$2"
staged="$3"
staging_root="$4"
launch="$5"

exec >>"$staging_root/update.log" 2>&1

start_app() {
  if [ "$launch" = "1" ] && [ -x "$install/run-yappa.sh" ]; then
    (cd "$install" && setsid ./run-yappa.sh >/dev/null 2>&1 &)
  fi
}

for _ in $(seq 1 150); do
  kill -0 "$app_pid" 2>/dev/null || break
  sleep 0.2
done
if kill -0 "$app_pid" 2>/dev/null; then
  echo "Yappa did not exit; update not applied."
  exit 1
fi

backup="${install}.previous-$$"
if ! mv -- "$install" "$backup"; then
  echo "Could not move the current installation aside."
  start_app
  exit 1
fi
if ! mv -- "$staged" "$install"; then
  echo "Could not move the update into place; restoring."
  mv -- "$backup" "$install"
  start_app
  exit 1
fi

rm -rf -- "$backup"
start_app
cd /
rm -rf -- "$staging_root"
exit 0
''';

  static const String windowsInstallScript = r'''param(
  [int]$ProcessId,
  [string]$Install,
  [string]$Staged,
  [string]$StagingRoot,
  [string]$Launch
)

$ErrorActionPreference = 'Stop'
$log = Join-Path $StagingRoot 'update.log'

function Write-Log([string]$Message) {
  try { Add-Content -LiteralPath $log -Value $Message } catch {}
}

function Start-App {
  $exe = Join-Path $Install 'yappa.exe'
  if ($Launch -eq '1' -and (Test-Path -LiteralPath $exe)) {
    Start-Process -FilePath $exe -WorkingDirectory $Install
  }
}

function Test-AppRunning {
  $process = Get-Process -Id $ProcessId -ErrorAction SilentlyContinue
  if (-not $process) { return $false }
  try { return -not $process.HasExited } catch { return $true }
}

Write-Log "Waiting for process $ProcessId."
for ($i = 0; $i -lt 150; $i++) {
  if (-not (Test-AppRunning)) { break }
  Start-Sleep -Milliseconds 200
}
if (Test-AppRunning) {
  Write-Log 'Yappa did not exit; update not applied.'
  exit 1
}

$backup = "$Install.previous-$PID"
$moved = $false
for ($i = 0; $i -lt 20 -and -not $moved; $i++) {
  try {
    Move-Item -LiteralPath $Install -Destination $backup
    $moved = $true
  }
  catch {
    Start-Sleep -Milliseconds 500
  }
}
if (-not $moved) {
  Write-Log 'Could not move the current installation aside.'
  Start-App
  exit 1
}

try {
  Move-Item -LiteralPath $Staged -Destination $Install
}
catch {
  Write-Log 'Could not move the update into place; restoring.'
  try { Move-Item -LiteralPath $backup -Destination $Install } catch {}
  Start-App
  exit 1
}

try { Remove-Item -LiteralPath $backup -Recurse -Force } catch {}
Start-App
try {
  Set-Location -LiteralPath ([IO.Path]::GetTempPath())
  Remove-Item -LiteralPath $StagingRoot -Recurse -Force
}
catch {}
exit 0
''';
}

class _DigestSink implements Sink<Digest> {
  late Digest value;

  @override
  void add(Digest data) {
    value = data;
  }

  @override
  void close() {}
}
