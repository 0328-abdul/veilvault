enum VaultFileCategory { image, video, document, audio, other }

class VaultFile {
  final int? id;
  final String originalName;
  final String encryptedFileName;
  final int size;
  final bool isVideo;
  final bool favorite;
  final DateTime createdAt;
  final bool isSyncedToCloud;
  final bool isDeleted;
  final DateTime? deletedAt;
  final int? folderId;

  VaultFile({
    this.id,
    required this.originalName,
    required this.encryptedFileName,
    required this.size,
    required this.isVideo,
    required this.createdAt,
    this.favorite = false,
    this.isSyncedToCloud = false,
    this.isDeleted = false,
    this.deletedAt,
    this.folderId,
  });

  VaultFileCategory get category => categoryFor(originalName, isVideo);

  static VaultFileCategory categoryFor(String originalName, bool isVideo) {
    final parts = originalName.split('.');
    if (parts.length < 2) return isVideo ? VaultFileCategory.video : VaultFileCategory.other;
    final ext = parts.last.toLowerCase();

    if (['jpg', 'jpeg', 'png', 'gif', 'webp', 'bmp', 'heic', 'svg'].contains(ext)) {
      return VaultFileCategory.image;
    } else if (['mp4', 'mov', 'avi', 'mkv', 'flv', 'wmv', '3gp', 'webm'].contains(ext) || isVideo) {
      return VaultFileCategory.video;
    } else if (['pdf', 'doc', 'docx', 'xls', 'xlsx', 'ppt', 'pptx', 'txt', 'csv', 'rtf', 'pages', 'numbers', 'json'].contains(ext)) {
      return VaultFileCategory.document;
    } else if (['mp3', 'm4a', 'wav', 'aac', 'ogg', 'flac', 'amr'].contains(ext)) {
      return VaultFileCategory.audio;
    } else {
      return VaultFileCategory.other;
    }
  }

  VaultFile copyWith({
    int? id,
    String? originalName,
    String? encryptedFileName,
    int? size,
    bool? favorite,
    bool? isVideo,
    DateTime? createdAt,
    bool? isSyncedToCloud,
    bool? isDeleted,
    DateTime? deletedAt,
    int? folderId,
  }) {
    return VaultFile(
      id: id ?? this.id,
      originalName: originalName ?? this.originalName,
      encryptedFileName: encryptedFileName ?? this.encryptedFileName,
      size: size ?? this.size,
      favorite: favorite ?? this.favorite,
      isVideo: isVideo ?? this.isVideo,
      createdAt: createdAt ?? this.createdAt,
      isSyncedToCloud: isSyncedToCloud ?? this.isSyncedToCloud,
      isDeleted: isDeleted ?? this.isDeleted,
      deletedAt: deletedAt ?? this.deletedAt,
      folderId: folderId ?? this.folderId,
    );
  }

  Map<String, dynamic> toMap() {
    return {
      'id': id,
      'originalName': originalName,
      'encryptedFileName': encryptedFileName,
      'size': size,
      'favorite': favorite ? 1 : 0,
      'isVideo': isVideo ? 1 : 0,
      'createdAt': createdAt.toIso8601String(),
      'isSyncedToCloud': isSyncedToCloud ? 1 : 0,
      'isDeleted': isDeleted ? 1 : 0,
      'deletedAt': deletedAt?.toIso8601String(),
      'folderId': folderId,
    };
  }

  factory VaultFile.fromMap(Map<String, dynamic> map) {
    return VaultFile(
      id: map['id'] as int?,
      originalName: map['originalName'] as String,
      encryptedFileName: map['encryptedFileName'] as String,
      size: map['size'] as int,
      favorite: map['favorite'] == 1,
      isVideo: map['isVideo'] == 1,
      createdAt: DateTime.parse(map['createdAt'] as String),
      isSyncedToCloud: map['isSyncedToCloud'] == 1,
      isDeleted: map['isDeleted'] == 1,
      deletedAt: map['deletedAt'] != null ? DateTime.parse(map['deletedAt'] as String) : null,
      folderId: map['folderId'] as int?,
    );
  }
}
