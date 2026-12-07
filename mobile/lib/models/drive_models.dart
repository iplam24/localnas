import 'media_item.dart';

class CloudFolderModel {
  final int id;
  final String name;
  final int? parentId;
  final String color;
  final String createdAt;
  final String updatedAt;
  final int itemCount;
  final int subfolderCount;
  final List<int> previewMediaIds;
  final String? activeShareToken;

  const CloudFolderModel({
    required this.id,
    required this.name,
    this.parentId,
    required this.color,
    required this.createdAt,
    required this.updatedAt,
    required this.itemCount,
    required this.subfolderCount,
    required this.previewMediaIds,
    this.activeShareToken,
  });

  factory CloudFolderModel.fromJson(Map<String, dynamic> json) {
    final previews = (json['previewMediaIds'] as List<dynamic>? ?? [])
        .map((e) => (e as num).toInt())
        .toList();
    return CloudFolderModel(
      id: (json['id'] as num).toInt(),
      name: (json['name'] as String?) ?? 'Thư mục',
      parentId: (json['parentId'] as num?)?.toInt(),
      color: (json['color'] as String?) ?? '#4f46e5',
      createdAt: (json['createdAt'] as String?) ?? '',
      updatedAt: (json['updatedAt'] as String?) ?? '',
      itemCount: (json['itemCount'] as num?)?.toInt() ?? 0,
      subfolderCount: (json['subfolderCount'] as num?)?.toInt() ?? 0,
      previewMediaIds: previews,
      activeShareToken: json['activeShareToken'] as String?,
    );
  }
}

class CloudBreadcrumb {
  final int? id;
  final String name;

  const CloudBreadcrumb({this.id, required this.name});

  factory CloudBreadcrumb.fromJson(Map<String, dynamic> json) {
    return CloudBreadcrumb(
      id: (json['id'] as num?)?.toInt(),
      name: (json['name'] as String?) ?? 'Kho của tôi',
    );
  }
}

class CloudFolderView {
  final CloudFolderModel? folder;
  final List<CloudBreadcrumb> breadcrumbs;
  final List<CloudFolderModel> folders;
  final List<MediaItemModel> items;

  const CloudFolderView({
    this.folder,
    required this.breadcrumbs,
    required this.folders,
    required this.items,
  });
}

class ShareLinkModel {
  final int id;
  final String token;
  final String targetType;
  final int? targetId;
  final String title;
  final String? description;
  final bool hasPassword;
  final bool allowDownload;
  final String? expiresAt;
  final bool isActive;
  final int viewCount;
  final int downloadCount;
  final String createdAt;
  final int itemCount;
  final String targetName;

  const ShareLinkModel({
    required this.id,
    required this.token,
    required this.targetType,
    this.targetId,
    required this.title,
    this.description,
    required this.hasPassword,
    required this.allowDownload,
    this.expiresAt,
    required this.isActive,
    required this.viewCount,
    required this.downloadCount,
    required this.createdAt,
    required this.itemCount,
    required this.targetName,
  });

  bool get isExpired {
    if (expiresAt == null || expiresAt!.isEmpty) return false;
    final dt = DateTime.tryParse(expiresAt!);
    if (dt == null) return false;
    return !dt.isAfter(DateTime.now().toUtc());
  }

  factory ShareLinkModel.fromJson(Map<String, dynamic> json) {
    return ShareLinkModel(
      id: (json['id'] as num).toInt(),
      token: (json['token'] as String?) ?? '',
      targetType: (json['targetType'] as String?) ?? 'media',
      targetId: (json['targetId'] as num?)?.toInt(),
      title: (json['title'] as String?) ?? '',
      description: json['description'] as String?,
      hasPassword: (json['hasPassword'] as bool?) ?? false,
      allowDownload: (json['allowDownload'] as bool?) ?? true,
      expiresAt: json['expiresAt'] as String?,
      isActive: (json['isActive'] as bool?) ?? true,
      viewCount: (json['viewCount'] as num?)?.toInt() ?? 0,
      downloadCount: (json['downloadCount'] as num?)?.toInt() ?? 0,
      createdAt: (json['createdAt'] as String?) ?? '',
      itemCount: (json['itemCount'] as num?)?.toInt() ?? 0,
      targetName: (json['targetName'] as String?) ?? '',
    );
  }
}
