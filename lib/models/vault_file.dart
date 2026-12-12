class VaultFile {
  final int? id;
  final String originalName;
  final String encryptedFileName;
  final int size;
  final bool isVideo;
  final DateTime createdAt;
  final bool isSyncedToCloud;
  final bool isDeleted;
  final DateTime? deletedAt;

  VaultFile({
    this.id,
    required this.originalName,
    required this.encryptedFileName,
    required this.size,
    required this.isVideo,
    required this.createdAt,
    this.isSyncedToCloud = false,
    this.isDeleted = false,
    this.deletedAt,
  });

  VaultFile copyWith({
    int? id,
    String? originalName,
    String? encryptedFileName,
    int? size,
    bool? isVideo,
    DateTime? createdAt,
    bool? isSyncedToCloud,
    bool? isDeleted,
    DateTime? deletedAt,
  }) {
    return VaultFile(
      id: id ?? this.id,
      originalName: originalName ?? this.originalName,
      encryptedFileName: encryptedFileName ?? this.encryptedFileName,
      size: size ?? this.size,
      isVideo: isVideo ?? this.isVideo,
      createdAt: createdAt ?? this.createdAt,
      isSyncedToCloud: isSyncedToCloud ?? this.isSyncedToCloud,
      isDeleted: isDeleted ?? this.isDeleted,
      deletedAt: deletedAt ?? this.deletedAt,
    );
  }

  Map<String, dynamic> toMap() {
    return {
      'id': id,
      'originalName': originalName,
      'encryptedFileName': encryptedFileName,
      'size': size,
      'isVideo': isVideo ? 1 : 0,
      'createdAt': createdAt.toIso8601String(),
      'isSyncedToCloud': isSyncedToCloud ? 1 : 0,
      'isDeleted': isDeleted ? 1 : 0,
      'deletedAt': deletedAt?.toIso8601String(),
    };
  }

  factory VaultFile.fromMap(Map<String, dynamic> map) {
    return VaultFile(
      id: map['id'] as int?,
      originalName: map['originalName'] as String,
      encryptedFileName: map['encryptedFileName'] as String,
      size: map['size'] as int,
      isVideo: map['isVideo'] == 1,
      createdAt: DateTime.parse(map['createdAt'] as String),
      isSyncedToCloud: map['isSyncedToCloud'] == 1,
      isDeleted: map['isDeleted'] == 1,
      deletedAt: map['deletedAt'] != null ? DateTime.parse(map['deletedAt'] as String) : null,
    );
  }
}
