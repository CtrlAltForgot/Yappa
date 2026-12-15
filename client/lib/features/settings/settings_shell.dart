import 'package:flutter/material.dart';

import '../../app/theme.dart';

/// One page in a settings sidebar.
class SettingsNavEntry {
  final String id;
  final String label;
  final String hint;
  final IconData icon;
  final String description;
  final bool badge;

  /// Optional sidebar heading. A heading is drawn above the first page of
  /// each run of pages that share a group.
  final String? group;

  const SettingsNavEntry({
    required this.id,
    required this.label,
    required this.hint,
    required this.icon,
    required this.description,
    this.badge = false,
    this.group,
  });
}

/// The shared frame for App Settings and User Settings: a sidebar of pages
/// with one-line hints, a header naming the open page, and its content.
class SettingsShell extends StatelessWidget {
  final String title;
  final IconData icon;
  final List<SettingsNavEntry> pages;
  final String selectedId;
  final ValueChanged<String> onSelect;
  final VoidCallback onClose;
  final Widget body;

  /// Optional line under the title in the sidebar, such as a server name.
  final String? subtitle;

  /// Optional widget at the right of the page header, left of Close.
  final Widget? headerTrailing;

  const SettingsShell({
    super.key,
    required this.title,
    required this.icon,
    required this.pages,
    required this.selectedId,
    required this.onSelect,
    required this.onClose,
    required this.body,
    this.subtitle,
    this.headerTrailing,
  });

  Widget _sidebarItem(SettingsNavEntry page, String selectedId) {
    return _SettingsSidebarItem(
      key: ValueKey('settings-nav-${page.id}'),
      label: page.label,
      hint: page.hint,
      icon: page.icon,
      selected: page.id == selectedId,
      badge: page.badge,
      onTap: () => onSelect(page.id),
    );
  }

  @override
  Widget build(BuildContext context) {
    final selected = pages.firstWhere(
      (page) => page.id == selectedId,
      orElse: () => pages.first,
    );

    return Dialog(
      insetPadding: const EdgeInsets.all(24),
      backgroundColor: Colors.transparent,
      child: Container(
        width: 1100,
        height: 720,
        decoration: BoxDecoration(
          color: NewChatColors.panel,
          borderRadius: BorderRadius.circular(26),
          border: Border.all(color: NewChatColors.outline),
          boxShadow: const [
            BoxShadow(
              color: Color(0x66000000),
              blurRadius: 40,
              offset: Offset(0, 18),
            ),
          ],
        ),
        clipBehavior: Clip.antiAlias,
        child: Row(
          children: [
            Container(
              width: 244,
              decoration: BoxDecoration(
                color: NewChatColors.panelAlt,
                border: Border(right: BorderSide(color: NewChatColors.outline)),
              ),
              padding: const EdgeInsets.fromLTRB(14, 22, 14, 18),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    child: Row(
                      children: [
                        Icon(icon, size: 20, color: NewChatColors.accentGlow),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: 17,
                                  fontWeight: FontWeight.w900,
                                ),
                              ),
                              if (subtitle != null)
                                Text(
                                  subtitle!,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: NewChatColors.textMuted,
                                    fontSize: 12,
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 20),
                  Expanded(
                    child: ListView(
                      padding: EdgeInsets.zero,
                      children: [
                        for (var i = 0; i < pages.length; i++) ...[
                          if (pages[i].group != null &&
                              (i == 0 || pages[i - 1].group != pages[i].group))
                            Padding(
                              padding: EdgeInsets.fromLTRB(
                                10,
                                i == 0 ? 0 : 14,
                                10,
                                8,
                              ),
                              child: Text(
                                pages[i].group!.toUpperCase(),
                                style: TextStyle(
                                  color: NewChatColors.textMuted,
                                  fontSize: 11,
                                  fontWeight: FontWeight.w800,
                                  letterSpacing: 0.9,
                                ),
                              ),
                            ),
                          _sidebarItem(pages[i], selected.id),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
            ),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(30, 22, 18, 22),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                selected.label,
                                style: const TextStyle(
                                  fontSize: 24,
                                  fontWeight: FontWeight.w900,
                                  letterSpacing: -0.3,
                                ),
                              ),
                              const SizedBox(height: 4),
                              Text(
                                selected.description,
                                style: TextStyle(
                                  color: NewChatColors.textMuted,
                                  height: 1.35,
                                ),
                              ),
                            ],
                          ),
                        ),
                        if (headerTrailing != null) ...[
                          const SizedBox(width: 12),
                          headerTrailing!,
                        ],
                        IconButton(
                          tooltip: 'Close (Esc)',
                          onPressed: onClose,
                          icon: const Icon(Icons.close_rounded),
                        ),
                      ],
                    ),
                    const SizedBox(height: 18),
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.only(right: 12),
                        child: KeyedSubtree(
                          key: ValueKey('settings-page-${selected.id}'),
                          child: body,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// A small muted label above a field.
class SettingsFieldLabel extends StatelessWidget {
  final String text;

  const SettingsFieldLabel(this.text, {super.key});

  @override
  Widget build(BuildContext context) {
    return Text(
      text,
      style: TextStyle(
        color: NewChatColors.textMuted,
        fontSize: 12,
        fontWeight: FontWeight.w800,
        letterSpacing: 0.3,
      ),
    );
  }
}

class _SettingsSidebarItem extends StatelessWidget {
  final String label;
  final String hint;
  final IconData icon;
  final bool selected;
  final bool badge;
  final VoidCallback onTap;

  const _SettingsSidebarItem({
    super.key,
    required this.label,
    required this.hint,
    required this.icon,
    required this.selected,
    required this.onTap,
    this.badge = false,
  });

  @override
  Widget build(BuildContext context) {
    final background = selected ? NewChatColors.surface : Colors.transparent;
    final borderColor = selected ? NewChatColors.outline : Colors.transparent;
    final foreground = selected
        ? NewChatColors.foreground
        : NewChatColors.textMuted;

    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap,
          mouseCursor: SystemMouseCursors.click,
          borderRadius: BorderRadius.circular(14),
          hoverColor: const Color(0x0FFFFFFF),
          child: Ink(
            padding: const EdgeInsets.fromLTRB(10, 9, 10, 9),
            decoration: BoxDecoration(
              color: background,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: borderColor),
            ),
            child: Row(
              children: [
                Container(
                  width: 32,
                  height: 32,
                  decoration: BoxDecoration(
                    color: selected
                        ? NewChatColors.accent.withValues(alpha: 0.55)
                        : NewChatColors.surface,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  alignment: Alignment.center,
                  child: Icon(
                    icon,
                    size: 18,
                    color: selected
                        ? NewChatColors.foreground
                        : NewChatColors.textMuted,
                  ),
                ),
                const SizedBox(width: 11),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: foreground,
                          fontSize: 14,
                          fontWeight: selected
                              ? FontWeight.w800
                              : FontWeight.w700,
                        ),
                      ),
                      Text(
                        hint,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: NewChatColors.textMuted,
                          fontSize: 11.5,
                          height: 1.3,
                        ),
                      ),
                    ],
                  ),
                ),
                if (badge)
                  Container(
                    width: 9,
                    height: 9,
                    decoration: BoxDecoration(
                      color: NewChatColors.success,
                      shape: BoxShape.circle,
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// A titled group of settings.
class SettingsCard extends StatelessWidget {
  final String title;
  final String subtitle;
  final Widget child;
  final bool expandChild;
  final Widget? headerTrailing;

  const SettingsCard({
    super.key,
    required this.title,
    this.subtitle = '',
    required this.child,
    this.expandChild = false,
    this.headerTrailing,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: NewChatColors.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: BorderSide(color: NewChatColors.outline),
      ),
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    title,
                    style: const TextStyle(
                      fontWeight: FontWeight.w800,
                      fontSize: 15,
                    ),
                  ),
                ),
                if (headerTrailing != null) ...[
                  const SizedBox(width: 12),
                  headerTrailing!,
                ],
              ],
            ),
            if (subtitle.isNotEmpty) ...[
              const SizedBox(height: 6),
              Text(
                subtitle,
                style: TextStyle(color: NewChatColors.textMuted, height: 1.35),
              ),
              const SizedBox(height: 14),
            ] else
              const SizedBox(height: 12),
            if (expandChild) Expanded(child: child) else child,
          ],
        ),
      ),
    );
  }
}
