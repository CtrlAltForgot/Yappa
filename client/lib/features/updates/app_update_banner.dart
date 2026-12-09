import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../app/theme.dart';
import 'app_update_controller.dart';

/// A single-row strip offering a one-click update. Takes no space when there
/// is nothing to offer.
class AppUpdateBanner extends StatelessWidget {
  final AppUpdateController controller;

  const AppUpdateBanner({super.key, required this.controller});

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final stage = controller.stage;
        if (stage == AppUpdateStage.hidden) {
          return const SizedBox.shrink();
        }
        final release = controller.release;
        final failed = stage == AppUpdateStage.failed;
        final busy =
            stage == AppUpdateStage.downloading ||
            stage == AppUpdateStage.installing;

        final String message = switch (stage) {
          AppUpdateStage.available => 'A new version of Yappa is ready.',
          AppUpdateStage.downloading =>
            'Downloading update… ${(controller.progress * 100).round()}%',
          AppUpdateStage.installing => 'Installing update. Yappa will restart.',
          AppUpdateStage.failed =>
            controller.error ?? 'The update could not be installed.',
          AppUpdateStage.hidden => '',
        };

        return Material(
          color: NewChatColors.panelAlt,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 20,
                  vertical: 8,
                ),
                child: Row(
                  children: [
                    Icon(
                      failed
                          ? Icons.error_outline_rounded
                          : Icons.system_update_alt_rounded,
                      size: 20,
                      color: failed
                          ? NewChatColors.warning
                          : NewChatColors.success,
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        message,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontWeight: FontWeight.w700),
                      ),
                    ),
                    if (failed && release != null) ...[
                      const SizedBox(width: 12),
                      TextButton(
                        onPressed: () => launchUrl(
                          release.pageUrl,
                          mode: LaunchMode.externalApplication,
                        ),
                        child: const Text('Download page'),
                      ),
                    ],
                    if (!busy) ...[
                      const SizedBox(width: 4),
                      TextButton(
                        onPressed: controller.dismiss,
                        child: const Text('Later'),
                      ),
                      const SizedBox(width: 8),
                      FilledButton(
                        onPressed: controller.installNow,
                        child: Text(failed ? 'Try again' : 'Update now'),
                      ),
                    ],
                  ],
                ),
              ),
              if (busy)
                LinearProgressIndicator(
                  minHeight: 2,
                  value: stage == AppUpdateStage.downloading
                      ? controller.progress
                      : null,
                ),
              Container(height: 1, color: NewChatColors.outline),
            ],
          ),
        );
      },
    );
  }
}
