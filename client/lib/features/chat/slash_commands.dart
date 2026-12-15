import '../../models/member_model.dart';

/// How much of a channel `/clear` removes.
enum ClearScope { count, today, week, all }

/// A parsed `/clear` command.
class ClearCommand {
  static const int maxCount = 1000;

  final ClearScope scope;

  /// How many of the newest messages to remove, for [ClearScope.count].
  final int? count;

  /// Only this member's messages, when given.
  final Member? member;

  const ClearCommand({required this.scope, this.count, this.member});

  /// The request body for the server, with times worked out from [now] on
  /// this computer's clock.
  Map<String, dynamic> toRequest(DateTime now) {
    final body = <String, dynamic>{};
    switch (scope) {
      case ClearScope.count:
        body['count'] = count;
      case ClearScope.today:
        body['since'] = DateTime(
          now.year,
          now.month,
          now.day,
        ).toUtc().toIso8601String();
      case ClearScope.week:
        body['since'] = now
            .subtract(const Duration(days: 7))
            .toUtc()
            .toIso8601String();
      case ClearScope.all:
        body['all'] = true;
    }
    final target = member;
    if (target != null) body['userId'] = target.id;
    return body;
  }

  /// A plain question for the confirmation dialog.
  String confirmationFor(String channelName) {
    final target = member;
    final whose = target == null ? '' : ' from ${target.name}';
    final what = switch (scope) {
      ClearScope.count =>
        count == 1 ? 'the newest message' : 'the newest $count messages',
      ClearScope.today => 'every message sent today',
      ClearScope.week => 'every message from the last 7 days',
      ClearScope.all => 'every message',
    };
    return 'Delete $what$whose in $channelName?';
  }
}

sealed class SlashCommandResult {
  const SlashCommandResult();
}

/// Ordinary text that should be sent as a message.
class SlashNotACommand extends SlashCommandResult {
  const SlashNotACommand();
}

class SlashClear extends SlashCommandResult {
  final ClearCommand command;

  const SlashClear(this.command);
}

/// A recognised command that was written incorrectly.
class SlashCommandError extends SlashCommandResult {
  final String message;

  const SlashCommandError(this.message);
}

const String clearCommandUsage =
    'Use /clear 50, /clear today, /clear week or /clear all. '
    'Add @name to clear one person\'s messages.';

/// Reads [text] as a slash command. Anything that is not a known command is
/// reported as [SlashNotACommand] so it can be sent as a normal message.
SlashCommandResult parseSlashCommand(String text, List<Member> members) {
  final tokens = text
      .trim()
      .split(RegExp(r'\s+'))
      .where((token) => token.isNotEmpty)
      .toList();
  if (tokens.isEmpty || tokens.first.toLowerCase() != '/clear') {
    return const SlashNotACommand();
  }

  ClearScope? scope;
  int? count;
  Member? member;
  for (final token in tokens.skip(1)) {
    if (token.startsWith('@')) {
      if (member != null) {
        return const SlashCommandError('Name one person at a time.');
      }
      final wanted = token.substring(1).toLowerCase();
      if (wanted.isEmpty) return const SlashCommandError(clearCommandUsage);
      final byUsername = members.where(
        (candidate) => candidate.username.toLowerCase() == wanted,
      );
      final byName = members.where(
        (candidate) => candidate.name.toLowerCase() == wanted,
      );
      if (byUsername.isNotEmpty) {
        member = byUsername.first;
      } else if (byName.length == 1) {
        member = byName.first;
      } else if (byName.length > 1) {
        return SlashCommandError(
          'More than one member is called ${token.substring(1)}. '
          'Use their username.',
        );
      } else {
        return SlashCommandError('No member is called ${token.substring(1)}.');
      }
      continue;
    }

    if (scope != null) return const SlashCommandError(clearCommandUsage);
    switch (token.toLowerCase()) {
      case 'today':
        scope = ClearScope.today;
      case 'week':
        scope = ClearScope.week;
      case 'all':
        scope = ClearScope.all;
      default:
        final parsed = int.tryParse(token);
        if (parsed == null) return const SlashCommandError(clearCommandUsage);
        if (parsed < 1 || parsed > ClearCommand.maxCount) {
          return const SlashCommandError(
            'Clear between 1 and ${ClearCommand.maxCount} messages at a time.',
          );
        }
        scope = ClearScope.count;
        count = parsed;
    }
  }

  if (scope == null) return const SlashCommandError(clearCommandUsage);
  return SlashClear(ClearCommand(scope: scope, count: count, member: member));
}

// ---------------------------------------------------------------------------
// The command helper shown above the message box while a command is typed.

/// One choice in the command helper.
class SlashSuggestion {
  /// What is shown in bold, such as `/clear`, `today` or `@lexi`.
  final String label;

  /// A few plain words on what it means.
  final String detail;

  /// The whole message box text after this choice is taken.
  final String completion;

  /// Where the cursor goes after this choice; the end of [completion] when
  /// null.
  final int? cursor;

  /// An emoji shown before the label, for emoji suggestions.
  final String? leading;

  const SlashSuggestion({
    required this.label,
    required this.detail,
    required this.completion,
    this.cursor,
    this.leading,
  });
}

/// One piece of a command's shape, such as `amount` in `/clear amount @name`.
class SlashSyntaxPart {
  final String text;

  /// The piece being typed right now.
  final bool active;

  const SlashSyntaxPart(this.text, {this.active = false});
}

/// What the command helper shows for the text typed so far.
class SlashAssist {
  /// The command's shape. Empty while the command itself is being chosen.
  final List<SlashSyntaxPart> syntax;

  final List<SlashSuggestion> suggestions;

  /// Whether Enter should take the highlighted choice instead of sending,
  /// because what is typed so far is not finished.
  final bool acceptOnEnter;

  const SlashAssist({
    required this.syntax,
    required this.suggestions,
    required this.acceptOnEnter,
  });
}

const int _maxMemberSuggestions = 6;

/// Works out the command helper for [text]. Returns null when [text] is not
/// the start of a command this account can use, so nothing is shown.
SlashAssist? slashAssistFor(
  String text, {
  required List<Member> members,
  required bool canClear,
}) {
  if (!canClear) return null;
  if (!text.startsWith('/') || text.contains('\n')) return null;

  final firstSpace = text.indexOf(' ');
  if (firstSpace < 0) {
    // Still typing the command's own name.
    if (!'/clear'.startsWith(text.toLowerCase())) return null;
    return const SlashAssist(
      syntax: [],
      suggestions: [
        SlashSuggestion(
          label: '/clear',
          detail: 'Delete messages in this feed',
          completion: '/clear ',
        ),
      ],
      acceptOnEnter: true,
    );
  }

  if (text.substring(0, firstSpace).toLowerCase() != '/clear') return null;

  final endsWithSpace = text.endsWith(' ');
  final words = text
      .substring(firstSpace)
      .split(' ')
      .where((word) => word.isNotEmpty)
      .toList();
  final partial = endsWithSpace || words.isEmpty ? '' : words.removeLast();
  final amountDone = words.any((word) => !word.startsWith('@'));
  final memberDone = words.any((word) => word.startsWith('@'));
  final finished = ['/clear', ...words].join(' ');

  final typingMember =
      !memberDone &&
      (partial.startsWith('@') || (amountDone && partial.isEmpty));
  final typingAmount = !amountDone && !partial.startsWith('@');

  final suggestions = <SlashSuggestion>[];
  if (typingAmount) {
    final lowered = partial.toLowerCase();
    // After the amount comes the optional @name, so leave room for it.
    final tail = memberDone ? '' : ' ';
    final number = int.tryParse(partial);
    if (partial.isEmpty) {
      suggestions.add(
        SlashSuggestion(
          label: '50',
          detail: 'The newest 50 messages, or any number',
          completion: '$finished 50$tail',
        ),
      );
    } else if (number != null) {
      final allowed = number >= 1 && number <= ClearCommand.maxCount;
      suggestions.add(
        SlashSuggestion(
          label: partial,
          detail: !allowed
              ? 'Between 1 and ${ClearCommand.maxCount} at a time'
              : number == 1
              ? 'The newest message'
              : 'The newest $number messages',
          completion: '$finished $partial$tail',
        ),
      );
    }
    const ranges = [
      ('today', 'Everything sent today'),
      ('week', 'The last 7 days'),
      ('all', 'Every message in this feed'),
    ];
    for (final (word, detail) in ranges) {
      if (!word.startsWith(lowered)) continue;
      suggestions.add(
        SlashSuggestion(
          label: word,
          detail: detail,
          completion: '$finished $word$tail',
        ),
      );
    }
  } else if (typingMember) {
    final wanted = partial.isEmpty ? '' : partial.substring(1).toLowerCase();
    // With the amount already given the command is complete after the name.
    final tail = amountDone ? '' : ' ';
    for (final member in members) {
      if (suggestions.length >= _maxMemberSuggestions) break;
      final username = member.username.toLowerCase();
      if (username.isEmpty || username.contains(' ')) continue;
      if (!username.startsWith(wanted) &&
          !member.name.toLowerCase().startsWith(wanted)) {
        continue;
      }
      suggestions.add(
        SlashSuggestion(
          label: '@${member.username}',
          detail: member.name.toLowerCase() == username
              ? 'Only their messages'
              : 'Only messages from ${member.name}',
          completion: '$finished @${member.username}$tail',
        ),
      );
    }
  }

  final loweredPartial = partial.toLowerCase();
  final alreadyComplete = suggestions.any(
    (suggestion) => suggestion.label.toLowerCase() == loweredPartial,
  );

  return SlashAssist(
    syntax: [
      const SlashSyntaxPart('/clear'),
      SlashSyntaxPart('amount', active: typingAmount),
      SlashSyntaxPart('@name', active: typingMember),
    ],
    suggestions: suggestions,
    // The amount is required, so Enter fills it in rather than sending a
    // command that cannot run. The @name is optional, so Enter only takes a
    // name once one has been started.
    acceptOnEnter:
        suggestions.isNotEmpty &&
        !alreadyComplete &&
        (partial.isNotEmpty || typingAmount),
  );
}
