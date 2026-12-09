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
