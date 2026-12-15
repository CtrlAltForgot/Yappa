import 'package:flutter/material.dart';

import '../../app/theme.dart';
import 'slash_commands.dart';

/// The helper shown above the message box while a slash command is typed:
/// the command's shape on top, and the choices for the piece being typed.
class SlashCommandPanel extends StatelessWidget {
  final SlashAssist assist;
  final int selectedIndex;
  final ValueChanged<int> onHover;
  final ValueChanged<SlashSuggestion> onAccept;

  const SlashCommandPanel({
    super.key,
    required this.assist,
    required this.selectedIndex,
    required this.onHover,
    required this.onAccept,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      key: const ValueKey('slash-command-panel'),
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(6),
      decoration: BoxDecoration(
        color: NewChatColors.panel,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: NewChatColors.outline),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (assist.syntax.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(10, 6, 10, 6),
              child: Wrap(
                spacing: 8,
                children: [
                  for (final part in assist.syntax)
                    AnimatedDefaultTextStyle(
                      duration: const Duration(milliseconds: 140),
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w800,
                        color: part.active
                            ? NewChatColors.accentGlow
                            : NewChatColors.textMuted,
                      ),
                      child: Text(part.text),
                    ),
                ],
              ),
            ),
          for (var index = 0; index < assist.suggestions.length; index += 1)
            _SuggestionRow(
              suggestion: assist.suggestions[index],
              selected: index == selectedIndex,
              onHover: () => onHover(index),
              onTap: () => onAccept(assist.suggestions[index]),
            ),
        ],
      ),
    );
  }
}

class _SuggestionRow extends StatelessWidget {
  final SlashSuggestion suggestion;
  final bool selected;
  final VoidCallback onHover;
  final VoidCallback onTap;

  const _SuggestionRow({
    required this.suggestion,
    required this.selected,
    required this.onHover,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => onHover(),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: AnimatedContainer(
          key: ValueKey('slash-suggestion-${suggestion.label}'),
          duration: const Duration(milliseconds: 110),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          decoration: BoxDecoration(
            color: selected ? NewChatColors.surfaceSoft : Colors.transparent,
            borderRadius: BorderRadius.circular(12),
          ),
          child: Row(
            children: [
              if (suggestion.leading != null) ...[
                Text(
                  suggestion.leading!,
                  style: yappaEmojiTextStyle(20, height: 1),
                ),
                const SizedBox(width: 10),
              ],
              Text(
                suggestion.label,
                style: const TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  suggestion.detail,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: NewChatColors.textMuted,
                  ),
                ),
              ),
              if (selected)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 7,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(color: NewChatColors.outline),
                  ),
                  child: Text(
                    'Tab',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w800,
                      color: NewChatColors.textMuted,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
