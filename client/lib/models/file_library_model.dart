/// What this account may know about and do with a server's shared files.
class ServerFileLibrary {
  final bool enabled;
  final bool canManage;
  final bool canView;
  final bool canUpload;
  final List<String> viewRoles;
  final List<String> uploadRoles;
  final List<String> availableRoles;
  final int usedBytes;
  final int maxTotalBytes;
  final int maxFileBytes;
  final int fileCount;

  const ServerFileLibrary({
    required this.enabled,
    required this.canManage,
    required this.canView,
    required this.canUpload,
    this.viewRoles = const <String>[],
    this.uploadRoles = const <String>[],
    this.availableRoles = const <String>[],
    this.usedBytes = 0,
    this.maxTotalBytes = 0,
    this.maxFileBytes = 0,
    this.fileCount = 0,
  });

  /// Shared files that are off, hidden from this account, or not supported
  /// by the server.
  static const unavailable = ServerFileLibrary(
    enabled: false,
    canManage: false,
    canView: false,
    canUpload: false,
  );

  int get freeBytes =>
      maxTotalBytes > usedBytes ? maxTotalBytes - usedBytes : 0;

  factory ServerFileLibrary.fromJson(Map<String, dynamic> json) {
    List<String> roles(Object? value) => value is List
        ? value.map((role) => role.toString()).toList(growable: false)
        : const <String>[];
    int number(Object? value) => value is num ? value.toInt() : 0;
    return ServerFileLibrary(
      enabled: json['enabled'] == true,
      canManage: json['canManage'] == true,
      canView: json['canView'] == true,
      canUpload: json['canUpload'] == true,
      viewRoles: roles(json['viewRoles']),
      uploadRoles: roles(json['uploadRoles']),
      availableRoles: roles(json['availableRoles']),
      usedBytes: number(json['usedBytes']),
      maxTotalBytes: number(json['maxTotalBytes']),
      maxFileBytes: number(json['maxFileBytes']),
      fileCount: number(json['fileCount']),
    );
  }
}

class SharedFilePerson {
  final String id;
  final String displayName;

  const SharedFilePerson({required this.id, required this.displayName});

  static SharedFilePerson? tryParse(Object? value) {
    if (value is! Map) return null;
    final json = Map<String, dynamic>.from(value);
    final id = (json['id'] ?? '').toString();
    if (id.isEmpty) return null;
    final name = (json['displayName'] ?? json['username'] ?? '').toString();
    return SharedFilePerson(id: id, displayName: name);
  }
}

class SharedFolder {
  final String id;
  final String? parentId;
  final String name;
  final SharedFilePerson? createdBy;
  final DateTime? createdAt;
  final bool canChange;

  const SharedFolder({
    required this.id,
    required this.parentId,
    required this.name,
    this.createdBy,
    this.createdAt,
    this.canChange = false,
  });

  factory SharedFolder.fromJson(Map<String, dynamic> json) => SharedFolder(
    id: json['id'].toString(),
    parentId: json['parentId']?.toString(),
    name: (json['name'] ?? '').toString(),
    createdBy: SharedFilePerson.tryParse(json['createdBy']),
    createdAt: DateTime.tryParse((json['createdAt'] ?? '').toString()),
    canChange: json['canChange'] == true,
  );
}

class SharedFile {
  final String id;
  final String? folderId;
  final String name;
  final int sizeBytes;
  final String mimeType;
  final String sha256;
  final SharedFilePerson? uploadedBy;
  final DateTime? createdAt;
  final bool canChange;

  const SharedFile({
    required this.id,
    required this.folderId,
    required this.name,
    required this.sizeBytes,
    this.mimeType = 'application/octet-stream',
    this.sha256 = '',
    this.uploadedBy,
    this.createdAt,
    this.canChange = false,
  });

  factory SharedFile.fromJson(Map<String, dynamic> json) => SharedFile(
    id: json['id'].toString(),
    folderId: json['folderId']?.toString(),
    name: (json['name'] ?? '').toString(),
    sizeBytes: json['sizeBytes'] is num
        ? (json['sizeBytes'] as num).toInt()
        : 0,
    mimeType: (json['mimeType'] ?? 'application/octet-stream').toString(),
    sha256: (json['sha256'] ?? '').toString(),
    uploadedBy: SharedFilePerson.tryParse(json['uploadedBy']),
    createdAt: DateTime.tryParse((json['createdAt'] ?? '').toString()),
    canChange: json['canChange'] == true,
  );
}

/// One step of the path from the top of the file area to a folder.
class SharedFolderCrumb {
  final String id;
  final String name;

  const SharedFolderCrumb({required this.id, required this.name});
}

/// The contents of one folder. [folderId] is null for the top level.
class SharedFolderListing {
  final String? folderId;
  final List<SharedFolderCrumb> trail;
  final List<SharedFolder> folders;
  final List<SharedFile> files;

  const SharedFolderListing({
    required this.folderId,
    required this.trail,
    required this.folders,
    required this.files,
  });

  factory SharedFolderListing.fromJson(Map<String, dynamic> json) {
    List<Map<String, dynamic>> maps(Object? value) => value is List
        ? value
              .whereType<Map>()
              .map((item) => Map<String, dynamic>.from(item))
              .toList(growable: false)
        : const [];
    return SharedFolderListing(
      folderId: json['folderId']?.toString(),
      trail: [
        for (final crumb in maps(json['trail']))
          SharedFolderCrumb(
            id: crumb['id'].toString(),
            name: (crumb['name'] ?? '').toString(),
          ),
      ],
      folders: maps(json['folders']).map(SharedFolder.fromJson).toList(),
      files: maps(json['files']).map(SharedFile.fromJson).toList(),
    );
  }
}

/// A short human size such as "1.4 MB".
String formatSharedFileBytes(int bytes) {
  const units = ['B', 'KB', 'MB', 'GB', 'TB'];
  var value = bytes.toDouble();
  var unit = 0;
  while (value >= 1024 && unit < units.length - 1) {
    value /= 1024;
    unit += 1;
  }
  if (unit == 0) return '$bytes B';
  return '${value.toStringAsFixed(value >= 100 ? 0 : 1)} ${units[unit]}';
}

/// The unit a storage limit is typed in.
enum SizeUnit {
  mb('MB', 1024 * 1024),
  gb('GB', 1024 * 1024 * 1024);

  final String label;
  final int bytes;

  const SizeUnit(this.label, this.bytes);

  /// GB for a whole number of gigabytes (at least one), otherwise MB.
  static SizeUnit forBytes(int bytes) =>
      bytes >= gb.bytes && bytes % gb.bytes == 0 ? gb : mb;

  /// [value] in this unit, with up to two decimals and no trailing zeros.
  String format(int value) {
    final text = (value / bytes).toStringAsFixed(2);
    return text.contains('.') ? text.replaceFirst(RegExp(r'\.?0+$'), '') : text;
  }

  /// Bytes for [value] typed in this unit.
  int toBytes(double value) => (value * bytes).round();
}
