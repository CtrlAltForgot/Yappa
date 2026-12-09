/// An active ban on a server.
class ServerBan {
  final String id;
  final String name;
  final String? reason;
  final DateTime? createdAt;

  const ServerBan({
    required this.id,
    required this.name,
    required this.reason,
    required this.createdAt,
  });

  factory ServerBan.fromJson(Map<String, dynamic> json) {
    String? text(Object? value) {
      final cleaned = (value ?? '').toString().trim();
      return cleaned.isEmpty ? null : cleaned;
    }

    return ServerBan(
      id: (json['id'] ?? '').toString(),
      name:
          text(json['displayName']) ??
          text(json['username']) ??
          text(json['usernameSnapshot']) ??
          'Unknown account',
      reason: text(json['reason']),
      createdAt: DateTime.tryParse((json['createdAt'] ?? '').toString()),
    );
  }
}
