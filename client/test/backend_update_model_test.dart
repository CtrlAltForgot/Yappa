import 'package:flutter_test/flutter_test.dart';
import 'package:yappa/models/backend_update_model.dart';

void main() {
  test('parses a server that is updating', () {
    final status = BackendUpdateStatus.fromJson({
      'helper': {
        'installed': true,
        'connected': true,
        'lastSeenAt': '2026-12-09T12:00:00.000Z',
      },
      'installed': {
        'tag': 'v0.1.0-dev.20261209.5',
        'commit': 'a' * 40,
        'installedAt': '2026-12-09T11:00:00.000Z',
      },
      'latest': {
        'tag': 'v0.1.0-dev.20261209.6',
        'commit': 'b' * 40,
        'publishedAt': '2026-12-09T10:00:00.000Z',
      },
      'updateAvailable': true,
      'autoUpdate': true,
      'pendingRequest': null,
      'progress': {
        'state': 'updating',
        'phase': 'Starting the updated backend',
        'requestMode': 'auto',
        'targetTag': 'v0.1.0-dev.20261209.6',
      },
    });
    expect(status.helperConnected, isTrue);
    expect(status.installed!.label, '0.1.0-dev.20261209.5');
    expect(status.latest!.label, '0.1.0-dev.20261209.6');
    expect(status.updateAvailable, isTrue);
    expect(status.autoUpdate, isTrue);
    expect(status.busy, isTrue);
    expect(status.progress!.automatic, isTrue);
    expect(status.progress!.state, BackendUpdateProgressState.updating);
  });

  test('parses a server without the host updater', () {
    final status = BackendUpdateStatus.fromJson({
      'helper': {'installed': false, 'connected': false},
      'installed': null,
      'latest': null,
      'latestError': 'GitHub could not be reached to check for updates.',
      'updateAvailable': false,
      'autoUpdate': false,
      'pendingRequest': {'requestId': 'x', 'mode': 'manual'},
      'progress': {'state': 'rolled_back', 'error': 'did not start'},
    });
    expect(status.helperInstalled, isFalse);
    expect(status.installed, isNull);
    expect(status.latest, isNull);
    expect(status.requestPending, isTrue);
    expect(status.busy, isTrue);
    expect(status.progress!.state, BackendUpdateProgressState.rolledBack);
    expect(
      BackendUpdateProgressState.parse('unknown'),
      BackendUpdateProgressState.idle,
    );
  });
}
