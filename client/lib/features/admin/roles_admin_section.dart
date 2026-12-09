import 'package:flutter/material.dart';

import '../../app/theme.dart';
import '../settings/settings_shell.dart';

/// Server Admin > Roles. This page is the reserved place for roles and
/// permissions; until that work lands it only says what is coming.
class RolesAdminSection extends StatelessWidget {
  const RolesAdminSection({super.key});

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.only(bottom: 8),
      children: [
        SettingsCard(
          title: 'Roles are on the way',
          subtitle:
              'Soon you will be able to make someone an Admin here and '
              'choose what each role is allowed to do.',
          child: Row(
            children: [
              Icon(
                Icons.construction_rounded,
                size: 16,
                color: NewChatColors.warning,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'There is nothing to set up on this page yet.',
                  style: TextStyle(color: NewChatColors.textMuted),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
