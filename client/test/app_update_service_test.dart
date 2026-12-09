import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:yappa/data/app_update_service.dart';
import 'package:yappa/features/updates/app_update_controller.dart';

const _oldCommit = '1111111111111111111111111111111111111111';
const _newCommit = '2222222222222222222222222222222222222222';
const _otherCommit = '3333333333333333333333333333333333333333';
const _downloadBase =
    'https://github.com/CtrlAltForgot/Yappa/releases/download';

final _runningBuild = YappaBuildInfo(
  version: '0.1.0-dev',
  commit: _oldCommit,
  committedAt: DateTime.utc(2026, 12, 1),
);

String _path(String first, String second) =>
    '$first${Platform.pathSeparator}$second';

Map<String, Object?> _release({
  required String tag,
  required String commit,
  required String publishedAt,
  bool draft = false,
  bool linux = true,
  bool windows = true,
  bool checksums = true,
  String? digest,
  String? downloadBase,
}) {
  final base = downloadBase ?? _downloadBase;
  Map<String, Object?> asset(String name) => {
    'name': name,
    'state': 'uploaded',
    'size': 1234,
    'digest': digest,
    'browser_download_url': '$base/$tag/$name',
  };
  const linuxName = 'Yappa-0.1.0-dev-linux-x64.tar.gz';
  const windowsName = 'Yappa-0.1.0-dev-windows-x64.zip';
  return {
    'tag_name': tag,
    'draft': draft,
    'prerelease': true,
    'target_commitish': commit,
    'published_at': publishedAt,
    'html_url': 'https://github.com/CtrlAltForgot/Yappa/releases/tag/$tag',
    'body': 'Exact source commit: `$commit`',
    'assets': [
      if (linux) asset(linuxName),
      if (linux && checksums) asset('$linuxName.sha256'),
      if (windows) asset(windowsName),
      if (windows && checksums) asset('$windowsName.sha256'),
    ],
  };
}

class _FakeUpdateService extends AppUpdateService {
  AppUpdateRelease? next;
  int checks = 0;
  int prepares = 0;

  @override
  Future<PreparedAppUpdate> prepare({
    required AppUpdateRelease release,
    required AppUpdatePlatform platform,
    Directory? installDirectory,
    void Function(double fraction)? onProgress,
  }) async {
    prepares += 1;
    throw const AppUpdateException('test: download refused');
  }

  @override
  Future<AppUpdateRelease?> check({
    required YappaBuildInfo build,
    required AppUpdatePlatform platform,
  }) async {
    checks += 1;
    return next;
  }
}

Future<bool> _eventually(
  Future<bool> Function() condition, {
  Duration timeout = const Duration(seconds: 60),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(deadline)) {
    if (await condition()) return true;
    await Future<void>.delayed(const Duration(milliseconds: 250));
  }
  return condition();
}

void main() {
  group('YappaBuildInfo', () {
    test('parses a packaged build identity', () {
      final info = YappaBuildInfo.tryParse(
        '{"version":"0.1.0-dev","commit":"$_newCommit",'
        '"committedAt":"2026-12-09T04:44:08Z"}',
      );
      expect(info, isNotNull);
      expect(info!.commit, _newCommit);
      expect(info.committedAt, DateTime.utc(2026, 12, 9, 4, 44, 8));
    });

    test('rejects missing or malformed identities', () {
      expect(YappaBuildInfo.tryParse('not json'), isNull);
      expect(YappaBuildInfo.tryParse('[]'), isNull);
      expect(
        YappaBuildInfo.tryParse(
          '{"commit":"abc","committedAt":"2026-12-09T04:44:08Z"}',
        ),
        isNull,
      );
      expect(YappaBuildInfo.tryParse('{"commit":"$_newCommit"}'), isNull);
    });
  });

  group('selectAppUpdate', () {
    test('offers the newest published release for the platform', () {
      final releases = [
        _release(
          tag: 'v0.1.0-dev.20261208',
          commit: _newCommit,
          publishedAt: '2026-12-09T05:00:00Z',
        ),
        _release(
          tag: 'v0.1.0-dev.20260802.3',
          commit: _otherCommit,
          publishedAt: '2026-08-03T03:46:17Z',
        ),
        {'tag_name': 'chat_editing', 'published_at': '2026-03-24T03:04:07Z'},
      ];

      final linux = selectAppUpdate(
        releases: releases,
        platform: AppUpdatePlatform.linuxX64,
        build: _runningBuild,
      );
      expect(linux, isNotNull);
      expect(linux!.tag, 'v0.1.0-dev.20261208');
      expect(linux.commit, _newCommit);
      expect(linux.packageName, 'Yappa-0.1.0-dev-linux-x64.tar.gz');
      expect(linux.packageSha256, isNull);
      expect(
        linux.checksumUrl.toString(),
        '$_downloadBase/v0.1.0-dev.20261208/'
        'Yappa-0.1.0-dev-linux-x64.tar.gz.sha256',
      );

      final windows = selectAppUpdate(
        releases: releases,
        platform: AppUpdatePlatform.windowsX64,
        build: _runningBuild,
      );
      expect(windows!.packageName, 'Yappa-0.1.0-dev-windows-x64.zip');
    });

    test('Windows skips Linux-only releases and keeps its newest build', () {
      final releases = [
        _release(
          tag: 'v0.1.0-dev.20261209.20',
          commit: _otherCommit,
          publishedAt: '2026-12-09T21:00:00Z',
          windows: false,
        ),
        _release(
          tag: 'v0.1.0-dev.20261208',
          commit: _newCommit,
          publishedAt: '2026-12-09T05:00:00Z',
        ),
      ];

      final linux = selectAppUpdate(
        releases: releases,
        platform: AppUpdatePlatform.linuxX64,
        build: _runningBuild,
      );
      expect(linux!.tag, 'v0.1.0-dev.20261209.20');

      final windows = selectAppUpdate(
        releases: releases,
        platform: AppUpdatePlatform.windowsX64,
        build: _runningBuild,
      );
      expect(windows!.tag, 'v0.1.0-dev.20261208');

      // A Windows client already on the newest Windows build is offered
      // nothing, however many Linux-only releases follow it.
      final upToDate = selectAppUpdate(
        releases: releases,
        platform: AppUpdatePlatform.windowsX64,
        build: YappaBuildInfo(
          version: '0.1.0-dev',
          commit: _newCommit,
          committedAt: DateTime.utc(2026, 12, 9, 4),
        ),
      );
      expect(upToDate, isNull);
    });

    test('offers nothing when already on the newest release', () {
      final update = selectAppUpdate(
        releases: [
          _release(
            tag: 'v0.1.0-dev.20261208',
            commit: _oldCommit,
            publishedAt: '2026-12-09T05:00:00Z',
          ),
        ],
        platform: AppUpdatePlatform.linuxX64,
        build: _runningBuild,
      );
      expect(update, isNull);
    });

    test('never offers a release older than the running build', () {
      final update = selectAppUpdate(
        releases: [
          _release(
            tag: 'v0.1.0-dev.20260802.3',
            commit: _otherCommit,
            publishedAt: '2026-08-03T03:46:17Z',
          ),
        ],
        platform: AppUpdatePlatform.linuxX64,
        build: _runningBuild,
      );
      expect(update, isNull);
    });

    test('ignores drafts, foreign download hosts and unverifiable assets', () {
      AppUpdateRelease? select(Map<String, Object?> release) => selectAppUpdate(
        releases: [release],
        platform: AppUpdatePlatform.linuxX64,
        build: _runningBuild,
      );

      expect(
        select(
          _release(
            tag: 'v0.1.0-dev.20261208',
            commit: _newCommit,
            publishedAt: '2026-12-09T05:00:00Z',
            draft: true,
          ),
        ),
        isNull,
      );
      expect(
        select(
          _release(
            tag: 'v0.1.0-dev.20261208',
            commit: _newCommit,
            publishedAt: '2026-12-09T05:00:00Z',
            downloadBase: 'https://example.com/CtrlAltForgot/Yappa',
          ),
        ),
        isNull,
      );
      expect(
        select(
          _release(
            tag: 'v0.1.0-dev.20261208',
            commit: _newCommit,
            publishedAt: '2026-12-09T05:00:00Z',
            checksums: false,
          ),
        ),
        isNull,
      );
      expect(
        select(
          _release(
            tag: 'v0.1.0-dev.20261208',
            commit: _newCommit,
            publishedAt: '2026-12-09T05:00:00Z',
            linux: false,
          ),
        ),
        isNull,
      );
      expect(
        selectAppUpdate(
          releases: 'unexpected',
          platform: AppUpdatePlatform.linuxX64,
          build: _runningBuild,
        ),
        isNull,
      );
    });

    test('uses the asset digest when GitHub supplies one', () {
      final hash = 'a' * 64;
      final update = selectAppUpdate(
        releases: [
          _release(
            tag: 'v0.1.0-dev.20261208',
            commit: _newCommit,
            publishedAt: '2026-12-09T05:00:00Z',
            checksums: false,
            digest: 'sha256:$hash',
          ),
        ],
        platform: AppUpdatePlatform.linuxX64,
        build: _runningBuild,
      );
      expect(update!.packageSha256, hash);
      expect(update.checksumUrl, isNull);
    });
  });

  group('AppUpdateController', () {
    AppUpdateRelease offered() => AppUpdateRelease(
      tag: 'v0.1.0-dev.20261208',
      commit: _newCommit,
      publishedAt: DateTime.utc(2026, 12, 9, 5),
      packageName: 'Yappa-0.1.0-dev-linux-x64.tar.gz',
      packageUrl: Uri.parse('$_downloadBase/v0.1.0-dev.20261208/pkg'),
      packageSize: 10,
      packageSha256: 'a' * 64,
      checksumUrl: null,
      pageUrl: Uri.parse(
        'https://github.com/CtrlAltForgot/Yappa/releases/tag/v0.1.0-dev.20261208',
      ),
    );

    test('stays inactive for development builds', () async {
      final service = _FakeUpdateService()..next = offered();
      final controller = AppUpdateController(
        service: service,
        readBuild: () async => null,
        platform: AppUpdatePlatform.linuxX64,
      );
      addTearDown(controller.dispose);

      await controller.start();

      expect(service.checks, 0);
      expect(controller.stage, AppUpdateStage.hidden);
    });

    test('offers a newer release and can be dismissed', () async {
      final service = _FakeUpdateService()..next = offered();
      final controller = AppUpdateController(
        service: service,
        readBuild: () async => _runningBuild,
        platform: AppUpdatePlatform.linuxX64,
      );
      addTearDown(controller.dispose);

      await controller.start();
      expect(controller.stage, AppUpdateStage.available);
      expect(controller.release!.tag, 'v0.1.0-dev.20261208');

      controller.dismiss();
      expect(controller.stage, AppUpdateStage.hidden);

      await controller.checkNow();
      expect(controller.stage, AppUpdateStage.hidden);
    });

    test('returning to the window does not re-check within the gap', () async {
      final service = _FakeUpdateService();
      final controller = AppUpdateController(
        service: service,
        readBuild: () async => _runningBuild,
        platform: AppUpdatePlatform.linuxX64,
      );
      addTearDown(controller.dispose);

      await controller.start();
      expect(service.checks, 1);

      service.next = offered();
      await controller.checkIfDue();
      expect(service.checks, 1);
      expect(controller.stage, AppUpdateStage.hidden);

      await controller.checkNow();
      expect(service.checks, 2);
      expect(controller.stage, AppUpdateStage.available);
    });

    test('installs on its own when automatic updates are on', () async {
      final service = _FakeUpdateService()..next = offered();
      final controller = AppUpdateController(
        service: service,
        readBuild: () async => _runningBuild,
        platform: AppUpdatePlatform.linuxX64,
        loadAutoInstall: () async => true,
        saveAutoInstall: (_) async {},
      );
      addTearDown(controller.dispose);

      await controller.start();
      expect(controller.autoInstall, isTrue);
      expect(service.prepares, 1);
      // The fake download fails, which must not loop on later checks.
      expect(controller.stage, AppUpdateStage.failed);
      await controller.checkNow();
      expect(service.prepares, 1);
    });

    test('automatic updates wait while the person is busy', () async {
      var busy = true;
      final service = _FakeUpdateService()..next = offered();
      final controller = AppUpdateController(
        service: service,
        readBuild: () async => _runningBuild,
        platform: AppUpdatePlatform.linuxX64,
        isBusy: () => busy,
        loadAutoInstall: () async => true,
        saveAutoInstall: (_) async {},
      );
      addTearDown(controller.dispose);

      await controller.start();
      expect(service.prepares, 0);
      expect(controller.stage, AppUpdateStage.available);

      busy = false;
      await controller.checkNow();
      expect(service.prepares, 1);
    });

    testWidgets('checks on a timer and installs after a call ends, without '
        'the window being focused', (tester) async {
      var busy = true;
      final service = _FakeUpdateService();
      final controller = AppUpdateController(
        service: service,
        readBuild: () async => _runningBuild,
        platform: AppUpdatePlatform.linuxX64,
        isBusy: () => busy,
        loadAutoInstall: () async => true,
        saveAutoInstall: (_) async {},
        exitApp: () async {},
      );
      await controller.start();
      expect(service.checks, 1);
      expect(controller.stage, AppUpdateStage.hidden);

      // A release appears while Yappa sits in the background: the periodic
      // check finds it with no lifecycle event.
      service.next = offered();
      await tester.pump(AppUpdateController.checkInterval);
      expect(service.checks, 2);
      expect(controller.stage, AppUpdateStage.available);
      expect(service.prepares, 0);

      // The call ends; the install follows without another release check.
      busy = false;
      await tester.pump(AppUpdateController.busyRetryInterval);
      expect(service.checks, 2);
      expect(service.prepares, 1);

      // The periodic timer must be gone before the test binding checks.
      controller.dispose();
    });

    test('turning automatic updates on saves it and installs', () async {
      final saved = <bool>[];
      final service = _FakeUpdateService()..next = offered();
      final controller = AppUpdateController(
        service: service,
        readBuild: () async => _runningBuild,
        platform: AppUpdatePlatform.linuxX64,
        loadAutoInstall: () async => false,
        saveAutoInstall: (value) async => saved.add(value),
      );
      addTearDown(controller.dispose);

      await controller.start();
      expect(controller.stage, AppUpdateStage.available);
      expect(service.prepares, 0);

      await controller.setAutoInstall(true);
      await Future<void>.delayed(Duration.zero);
      expect(saved, [true]);
      expect(service.prepares, 1);
    });

    test('checking from settings re-offers a dismissed release', () async {
      final service = _FakeUpdateService()..next = offered();
      final controller = AppUpdateController(
        service: service,
        readBuild: () async => _runningBuild,
        platform: AppUpdatePlatform.linuxX64,
        loadAutoInstall: () async => false,
      );
      addTearDown(controller.dispose);

      await controller.start();
      controller.dismiss();
      await controller.checkNow();
      expect(controller.stage, AppUpdateStage.hidden);

      await controller.checkNowFromSettings();
      expect(controller.stage, AppUpdateStage.available);
    });

    test('withdraws the offer when the release disappears', () async {
      final service = _FakeUpdateService()..next = offered();
      final controller = AppUpdateController(
        service: service,
        readBuild: () async => _runningBuild,
        platform: AppUpdatePlatform.linuxX64,
      );
      addTearDown(controller.dispose);

      await controller.start();
      expect(controller.stage, AppUpdateStage.available);

      service.next = null;
      await controller.checkNow();
      expect(controller.stage, AppUpdateStage.hidden);
    });
  });

  group('AppUpdateService.check', () {
    test('reuses the last answer when GitHub says nothing changed', () async {
      final seen = <String?>[];
      final body = jsonEncode([
        _release(
          tag: 'v0.1.0-dev.20261208',
          commit: _newCommit,
          publishedAt: '2026-12-09T05:00:00Z',
        ),
      ]);
      final service = AppUpdateService(
        createClient: () => MockClient((request) async {
          seen.add(request.headers['If-None-Match']);
          if (request.headers['If-None-Match'] == '"v1"') {
            return http.Response('', 304);
          }
          return http.Response(body, 200, headers: {'etag': '"v1"'});
        }),
      );

      final first = await service.check(
        build: _runningBuild,
        platform: AppUpdatePlatform.linuxX64,
      );
      final second = await service.check(
        build: _runningBuild,
        platform: AppUpdatePlatform.linuxX64,
      );

      expect(seen, [null, '"v1"']);
      expect(first!.tag, 'v0.1.0-dev.20261208');
      expect(second!.tag, 'v0.1.0-dev.20261208');
    });

    test('reports an unreachable or failing update server', () async {
      final service = AppUpdateService(
        createClient: () =>
            MockClient((request) async => http.Response('nope', 503)),
      );
      await expectLater(
        service.check(
          build: _runningBuild,
          platform: AppUpdatePlatform.linuxX64,
        ),
        throwsA(isA<AppUpdateException>()),
      );
    });
  });

  group('download and install', () {
    final platform = AppUpdatePlatform.current ?? AppUpdatePlatform.linuxX64;
    final Object skip = AppUpdatePlatform.current == null
        ? 'The updater supports Linux and Windows only.'
        : false;

    late Directory workspace;
    late Directory install;
    late List<int> packageBytes;
    late String packageHash;

    String systemTool(String name) {
      final root = Platform.environment['SystemRoot'] ?? r'C:\Windows';
      return '$root\\System32\\$name';
    }

    Future<void> buildPackage({String commit = _newCommit}) async {
      final source = Directory(_path(workspace.path, 'package-source'));
      final ProcessResult result;
      final File archive;
      if (platform == AppUpdatePlatform.windowsX64) {
        await source.create(recursive: true);
        await File(_path(source.path, 'yappa.exe')).writeAsString('new app');
        await File(_path(source.path, 'marker.txt')).writeAsString('new');
        await File(_path(source.path, YappaBuildInfo.fileName)).writeAsString(
          '{"version":"0.1.0-dev","commit":"$commit",'
          '"committedAt":"2026-12-09T04:44:08Z"}',
        );
        archive = File(_path(workspace.path, 'package.zip'));
        result = await Process.run(systemTool('tar.exe'), [
          '-a',
          '-cf',
          archive.path,
          '-C',
          source.path,
          '.',
        ]);
      } else {
        const folder = 'Yappa-0.1.0-dev-linux-x64';
        final app = Directory(_path(source.path, folder));
        await app.create(recursive: true);
        await File(_path(app.path, 'Yappa')).writeAsString('new app');
        await File(
          _path(app.path, 'run-yappa.sh'),
        ).writeAsString('#!/bin/sh\n');
        await File(_path(app.path, 'marker.txt')).writeAsString('new');
        await File(_path(app.path, YappaBuildInfo.fileName)).writeAsString(
          '{"version":"0.1.0-dev","commit":"$commit",'
          '"committedAt":"2026-12-09T04:44:08Z"}',
        );
        archive = File(_path(workspace.path, 'package.tar.gz'));
        result = await Process.run('tar', [
          '-czf',
          archive.path,
          '-C',
          source.path,
          folder,
        ]);
      }
      expect(result.exitCode, 0, reason: '${result.stderr}');
      packageBytes = await archive.readAsBytes();
      packageHash = sha256.convert(packageBytes).toString();
    }

    AppUpdateRelease release({String? hash, bool viaChecksumAsset = false}) {
      final name = 'Yappa-0.1.0-dev${platform.packageSuffix}';
      return AppUpdateRelease(
        tag: 'v0.1.0-dev.20261208',
        commit: _newCommit,
        publishedAt: DateTime.utc(2026, 12, 9, 5),
        packageName: name,
        packageUrl: Uri.parse('$_downloadBase/v0.1.0-dev.20261208/$name'),
        packageSize: packageBytes.length,
        packageSha256: viaChecksumAsset ? null : (hash ?? packageHash),
        checksumUrl: viaChecksumAsset
            ? Uri.parse('$_downloadBase/v0.1.0-dev.20261208/$name.sha256')
            : null,
        pageUrl: Uri.parse(
          'https://github.com/CtrlAltForgot/Yappa/releases/tag/v0.1.0-dev.20261208',
        ),
      );
    }

    AppUpdateService service() => AppUpdateService(
      createClient: () => MockClient((request) async {
        if (request.url.path.endsWith('.sha256')) {
          return http.Response('$packageHash  package\n', 200);
        }
        return http.Response.bytes(packageBytes, 200);
      }),
    );

    Future<List<String>> leftovers() async {
      final names = <String>[];
      await for (final entity in workspace.list()) {
        final name = entity.uri.pathSegments
            .where((segment) => segment.isNotEmpty)
            .last;
        if (name.startsWith('.yappa-update-') || name.contains('.previous-')) {
          names.add(name);
        }
      }
      return names;
    }

    setUp(() async {
      workspace = await Directory.systemTemp.createTemp('yappa-update-test-');
      install = Directory(_path(workspace.path, 'Yappa install'));
      await install.create();
      await File(_path(install.path, 'old.txt')).writeAsString('old');
    });

    tearDown(() async {
      try {
        await workspace.delete(recursive: true);
      } catch (_) {}
    });

    test('rejects a package that fails its checksum', () async {
      await buildPackage();
      await expectLater(
        service().prepare(
          release: release(hash: 'b' * 64),
          platform: platform,
          installDirectory: install,
        ),
        throwsA(isA<AppUpdateException>()),
      );
      expect(await leftovers(), isEmpty);
      expect(await File(_path(install.path, 'old.txt')).exists(), isTrue);
    }, skip: skip);

    test('rejects a package built from a different commit', () async {
      await buildPackage(commit: _otherCommit);
      await expectLater(
        service().prepare(
          release: release(),
          platform: platform,
          installDirectory: install,
        ),
        throwsA(isA<AppUpdateException>()),
      );
      expect(await leftovers(), isEmpty);
    }, skip: skip);

    test(
      'stages a verified package and swaps it in after the app exits',
      () async {
        await buildPackage();
        final progress = <double>[];
        final updates = service();
        final prepared = await updates.prepare(
          release: release(viaChecksumAsset: true),
          platform: platform,
          installDirectory: install,
          onProgress: progress.add,
        );

        expect(progress, isNotEmpty);
        expect(progress.last, 1.0);
        expect(
          await File(_path(prepared.stagedApp.path, 'marker.txt')).exists(),
          isTrue,
        );
        // Nothing in the running installation changes until the swap.
        expect(await File(_path(install.path, 'old.txt')).exists(), isTrue);
        expect(await File(_path(install.path, 'marker.txt')).exists(), isFalse);

        final running = platform == AppUpdatePlatform.windowsX64
            ? await Process.start(systemTool('PING.EXE'), [
                '-n',
                '3',
                '127.0.0.1',
              ])
            : await Process.start('sleep', ['2']);

        final helper = await updates.startInstall(
          update: prepared,
          platform: platform,
          processId: running.pid,
          relaunch: false,
        );
        Future<String>? helperOutput;
        if (platform == AppUpdatePlatform.windowsX64) {
          final stdoutText = helper.stdout.transform(utf8.decoder).join();
          final stderrText = helper.stderr.transform(utf8.decoder).join();
          helperOutput = () async {
            final code = await helper.exitCode;
            return 'exit=$code stdout=${await stdoutText} '
                'stderr=${await stderrText}';
          }();
        }

        final swapped = await _eventually(() async {
          return await File(_path(install.path, 'marker.txt')).exists() &&
              !await File(_path(install.path, 'old.txt')).exists() &&
              (await leftovers()).isEmpty;
        });
        var helperLog = '';
        if (!swapped) {
          final log = File(_path(prepared.stagingRoot.path, 'update.log'));
          helperLog = await log.exists()
              ? await log.readAsString()
              : '(the install helper wrote no log)';
        }
        expect(
          swapped,
          isTrue,
          reason:
              'install=${install.listSync()} leftovers=${await leftovers()} '
              'helper log: $helperLog '
              'helper: ${helperOutput == null ? '' : await helperOutput.timeout(const Duration(seconds: 20), onTimeout: () => 'still running')}',
        );
        final installed = await YappaBuildInfo.readFromDirectory(install);
        expect(installed!.commit, _newCommit);
        expect(
          utf8.decode(
            await File(_path(install.path, 'marker.txt')).readAsBytes(),
          ),
          'new',
        );
      },
      skip: skip,
      timeout: const Timeout(Duration(minutes: 3)),
    );
  });
}
