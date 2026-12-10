class ChatServer {
  final String id;
  final String name;
  final String shortName;
  final String tagline;
  final String description;
  final String address;
  final String publicAddress;
  final String lanAddress;
  final int? lanTlsPort;
  final String identityPublicKey;
  final String accentColor;
  final String? iconUrl;
  final String? bannerUrl;

  /// Id of the bundled font (see `YappaFonts`) this server shows its name
  /// in. Empty when the server chose none; null when not known, for example
  /// on a server record that carried no branding.
  final String? brandFont;

  /// Shortest display name this server accepts. Servers older than schema 14
  /// do not send it and keep the fixed 2 character rule.
  final int displayNameMinLength;
  final int displayNameMaxLength;

  const ChatServer({
    required this.id,
    required this.name,
    required this.shortName,
    required this.tagline,
    required this.description,
    required this.address,
    this.publicAddress = '',
    this.lanAddress = '',
    this.lanTlsPort,
    this.identityPublicKey = '',
    this.accentColor = '#8b0c14',
    this.iconUrl,
    this.bannerUrl,
    this.brandFont,
    this.displayNameMinLength = 2,
    this.displayNameMaxLength = 32,
  });

  /// Whether [name] (already trimmed) fits this server's display name rule.
  /// Counted in characters, so one emoji is one character, as the backend does.
  bool acceptsDisplayName(String name) {
    final length = name.runes.length;
    return length >= displayNameMinLength && length <= displayNameMaxLength;
  }

  /// "1 to 32 characters", or "1 character" when both limits are the same.
  String get displayNameLengthLabel {
    if (displayNameMinLength == displayNameMaxLength) {
      return displayNameMaxLength == 1
          ? '1 character'
          : '$displayNameMaxLength characters';
    }
    return '$displayNameMinLength to $displayNameMaxLength characters';
  }

  String get joinAddress {
    return publicAddress.trim().isNotEmpty ? publicAddress : address;
  }

  ChatServer copyWith({
    String? id,
    String? name,
    String? shortName,
    String? tagline,
    String? description,
    String? address,
    String? publicAddress,
    String? lanAddress,
    int? lanTlsPort,
    String? identityPublicKey,
    String? accentColor,
    String? iconUrl,
    String? bannerUrl,
    String? brandFont,
    int? displayNameMinLength,
    int? displayNameMaxLength,
  }) {
    return ChatServer(
      id: id ?? this.id,
      name: name ?? this.name,
      shortName: shortName ?? this.shortName,
      tagline: tagline ?? this.tagline,
      description: description ?? this.description,
      address: address ?? this.address,
      publicAddress: publicAddress ?? this.publicAddress,
      lanAddress: lanAddress ?? this.lanAddress,
      lanTlsPort: lanTlsPort ?? this.lanTlsPort,
      identityPublicKey: identityPublicKey ?? this.identityPublicKey,
      accentColor: accentColor ?? this.accentColor,
      iconUrl: iconUrl ?? this.iconUrl,
      bannerUrl: bannerUrl ?? this.bannerUrl,
      brandFont: brandFont ?? this.brandFont,
      displayNameMinLength: displayNameMinLength ?? this.displayNameMinLength,
      displayNameMaxLength: displayNameMaxLength ?? this.displayNameMaxLength,
    );
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'shortName': shortName,
    'tagline': tagline,
    'description': description,
    'address': address,
    'publicAddress': publicAddress,
    'lanAddress': lanAddress,
    'lanTlsPort': lanTlsPort,
    'identityPublicKey': identityPublicKey,
    'accentColor': accentColor,
    'iconUrl': iconUrl,
    'bannerUrl': bannerUrl,
    'brandFont': brandFont,
    'displayNameMinLength': displayNameMinLength,
    'displayNameMaxLength': displayNameMaxLength,
  };

  factory ChatServer.fromJson(Map<String, dynamic> json) {
    final branding = json['branding'];
    String accentColor = '#8b0c14';
    String? iconUrl;
    String? bannerUrl;

    if (branding is Map && branding['accentColor'] is String) {
      accentColor = branding['accentColor'] as String;
    } else if (json['accentColor'] is String) {
      accentColor = json['accentColor'] as String;
    }

    if (branding is Map && branding['iconUrl'] is String) {
      iconUrl = branding['iconUrl'] as String;
    } else if (json['iconUrl'] is String) {
      iconUrl = json['iconUrl'] as String;
    }

    if (branding is Map && branding['bannerUrl'] is String) {
      bannerUrl = branding['bannerUrl'] as String;
    } else if (json['bannerUrl'] is String) {
      bannerUrl = json['bannerUrl'] as String;
    }

    // A server that sends branding but no font has none (or predates fonts).
    String? brandFont;
    if (branding is Map) {
      final font = branding['font'];
      brandFont = font is String ? font.trim().toLowerCase() : '';
    } else if (json['brandFont'] is String) {
      brandFont = json['brandFont'] as String;
    }

    final description =
        (json['description'] as String?) ?? (json['tagline'] as String?) ?? '';

    final int maxLength =
        ((json['displayNameMaxLength'] as num?)?.toInt() ?? 32).clamp(1, 256);
    final int minLength = ((json['displayNameMinLength'] as num?)?.toInt() ?? 2)
        .clamp(1, maxLength);

    return ChatServer(
      id: json['id'] as String,
      name: json['name'] as String,
      shortName: (json['shortName'] as String?) ?? 'NC',
      tagline: (json['tagline'] as String?) ?? description,
      description: description,
      address: (json['address'] as String?) ?? '',
      publicAddress: (json['publicAddress'] as String?) ?? '',
      lanAddress: (json['lanAddress'] as String?) ?? '',
      lanTlsPort: (json['lanTlsPort'] as num?)?.toInt(),
      identityPublicKey: (json['identityPublicKey'] as String?) ?? '',
      accentColor: accentColor,
      iconUrl: iconUrl,
      bannerUrl: bannerUrl,
      brandFont: brandFont,
      displayNameMinLength: minLength,
      displayNameMaxLength: maxLength,
    );
  }
}
