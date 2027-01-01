class VaultFolder {
  final int? id;
  final String name;
  final int? parentId;
  final DateTime createdAt;
  final bool isDeleted;
  final DateTime? deletedAt;

  VaultFolder({
    this.id,
    required this.name,
    this.parentId,
    required this.createdAt,
    this.isDeleted = false, this.deletedAt,
  });

  VaultFolder copyWith({
    int? id,
    String? name,
    int? parentId,
    DateTime? createdAt,
    bool? isDeleted,
  }) {
    return VaultFolder(
      id: id ?? this.id,
      name: name ?? this.name,
      parentId: parentId ?? this.parentId,
      createdAt: createdAt ?? this.createdAt,
      isDeleted: isDeleted ?? this.isDeleted, deletedAt: deletedAt,
    );
  }

  Map<String, dynamic> toMap() {
    return {
      'id': id,
      'name': name,
      'parentId': parentId,
      'createdAt': createdAt.toIso8601String(),
      'isDeleted': isDeleted ? 1 : 0,
    };
  }

  factory VaultFolder.fromMap(Map<String, dynamic> map) {
    return VaultFolder(
      id: map['id'] as int?,
      name: map['name'] as String,
      parentId: map['parentId'] as int?,
      createdAt: DateTime.parse(map['createdAt'] as String),
      isDeleted: map['isDeleted'] == 1, deletedAt: DateTime.tryParse(map['deletedAt']?.toString() ?? ''),
    );
  }
}
