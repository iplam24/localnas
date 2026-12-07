class MediaItemModel {
  final int id;
  final String sha256;
  final String fileName;
  final String relativePath;
  final String? thumbPath;
  final String mimeType;
  final String mediaType;
  final int fileSize;
  final int? width;
  final int? height;
  final String takenAt;
  final String uploadedAt;
  final String? albumName;
  final String? deviceName;
  final bool isFavorite;
  final String? deletedAt;

  const MediaItemModel({
    required this.id,
    required this.sha256,
    required this.fileName,
    required this.relativePath,
    this.thumbPath,
    required this.mimeType,
    required this.mediaType,
    required this.fileSize,
    this.width,
    this.height,
    required this.takenAt,
    required this.uploadedAt,
    this.albumName,
    this.deviceName,
    this.isFavorite = false,
    this.deletedAt,
  });

  bool get isImage => !isVideo && !isFile;
  bool get isVideo => mediaType == 'video';
  bool get isFile => mediaType == 'file';

  String get extensionLabel {
    final idx = fileName.lastIndexOf('.');
    if (idx <= 0 || idx >= fileName.length - 1) return 'FILE';
    final ext = fileName.substring(idx + 1).toUpperCase();
    return ext.length > 6 ? ext.substring(0, 6) : ext;
  }

  MediaItemModel copyWith({bool? isFavorite, String? deletedAt}) {
    return MediaItemModel(
      id: id,
      sha256: sha256,
      fileName: fileName,
      relativePath: relativePath,
      thumbPath: thumbPath,
      mimeType: mimeType,
      mediaType: mediaType,
      fileSize: fileSize,
      width: width,
      height: height,
      takenAt: takenAt,
      uploadedAt: uploadedAt,
      albumName: albumName,
      deviceName: deviceName,
      isFavorite: isFavorite ?? this.isFavorite,
      deletedAt: deletedAt ?? this.deletedAt,
    );
  }

  factory MediaItemModel.fromJson(Map<String, dynamic> json) {
    return MediaItemModel(
      id: (json['id'] as num).toInt(),
      sha256: (json['sha256'] as String?) ?? '',
      fileName: (json['fileName'] as String?) ?? 'media',
      relativePath: (json['relativePath'] as String?) ?? '',
      thumbPath: json['thumbPath'] as String?,
      mimeType: (json['mimeType'] as String?) ?? 'application/octet-stream',
      mediaType: (json['mediaType'] as String?) ?? 'image',
      fileSize: (json['fileSize'] as num?)?.toInt() ?? 0,
      width: (json['width'] as num?)?.toInt(),
      height: (json['height'] as num?)?.toInt(),
      takenAt: (json['takenAt'] as String?) ?? '',
      uploadedAt: (json['uploadedAt'] as String?) ?? '',
      albumName: json['albumName'] as String?,
      deviceName: json['deviceName'] as String?,
      isFavorite: (json['isFavorite'] as bool?) ?? false,
      deletedAt: json['deletedAt'] as String?,
    );
  }
}

class MediaPageResult {
  final List<MediaItemModel> items;
  final String? nextCursor;

  const MediaPageResult({required this.items, this.nextCursor});
}

class MemoriesResult {
  final String kind;
  final String title;
  final List<MediaItemModel> items;

  const MemoriesResult({
    required this.kind,
    required this.title,
    required this.items,
  });
}

class CloudAlbumCount {
  final String name;
  final int count;

  const CloudAlbumCount({required this.name, required this.count});
}
