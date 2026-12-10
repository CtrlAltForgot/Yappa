/// What this account may do on one server. The server decides; these flags
/// only choose which controls the app shows.
class ServerPermissions {
  /// Role key: `owner`, `admin` or `member`.
  final String role;
  final bool isOwner;
  final bool canManageServer;
  final bool canManageChannels;
  final bool canManageInvites;
  final bool canManageBranding;
  final bool canManageMedia;
  final bool canManageMembers;
  final bool canManageMessages;
  final bool canManageCalendar;
  final bool canManageDj;
  final bool canManageFiles;

  /// Disconnect a member from a call, and server mute or server deafen them.
  final bool canModerateVoice;

  /// Change other members' roles. Owner only.
  final bool canManageRoles;

  /// Install server updates. Owner only.
  final bool canManageUpdates;

  const ServerPermissions({
    this.role = 'member',
    this.isOwner = false,
    this.canManageServer = false,
    this.canManageChannels = false,
    this.canManageInvites = false,
    this.canManageBranding = false,
    this.canManageMedia = false,
    this.canManageMembers = false,
    this.canManageMessages = false,
    this.canManageCalendar = false,
    this.canManageDj = false,
    this.canManageFiles = false,
    this.canModerateVoice = false,
    this.canManageRoles = false,
    this.canManageUpdates = false,
  });

  bool get isAdmin => role == 'admin';

  bool get canOpenAdminPanel =>
      isOwner ||
      canManageServer ||
      canManageChannels ||
      canManageBranding ||
      canManageMedia ||
      canManageMembers ||
      canManageCalendar ||
      canManageDj ||
      canManageFiles;

  Map<String, dynamic> toJson() => {
    'role': role,
    'isOwner': isOwner,
    'canManageServer': canManageServer,
    'canManageChannels': canManageChannels,
    'canManageInvites': canManageInvites,
    'canManageBranding': canManageBranding,
    'canManageMedia': canManageMedia,
    'canManageMembers': canManageMembers,
    'canManageMessages': canManageMessages,
    'canManageCalendar': canManageCalendar,
    'canManageDj': canManageDj,
    'canManageFiles': canManageFiles,
    'canModerateVoice': canModerateVoice,
    'canManageRoles': canManageRoles,
    'canManageUpdates': canManageUpdates,
  };

  /// Servers from before roles send only the first six flags and mean "the
  /// owner" by all of them, so the newer flags fall back to [isOwner].
  factory ServerPermissions.fromJson(Map<String, dynamic> json) {
    final isOwner = json['isOwner'] as bool? ?? false;
    bool flag(String key) => json[key] as bool? ?? isOwner;
    return ServerPermissions(
      role: (json['role'] as String?) ?? (isOwner ? 'owner' : 'member'),
      isOwner: isOwner,
      canManageServer: json['canManageServer'] as bool? ?? false,
      canManageChannels: json['canManageChannels'] as bool? ?? false,
      canManageInvites: json['canManageInvites'] as bool? ?? false,
      canManageBranding: json['canManageBranding'] as bool? ?? false,
      canManageMedia: json['canManageMedia'] as bool? ?? false,
      canManageMembers: flag('canManageMembers'),
      canManageMessages: flag('canManageMessages'),
      canManageCalendar: flag('canManageCalendar'),
      canManageDj: flag('canManageDj'),
      canManageFiles: flag('canManageFiles'),
      // Only servers that have voice moderation send this.
      canModerateVoice: json['canModerateVoice'] as bool? ?? false,
      canManageRoles: flag('canManageRoles'),
      canManageUpdates: flag('canManageUpdates'),
    );
  }
}
