import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path_provider/path_provider.dart';

import '../models/drive_models.dart';
import '../models/media_item.dart';

class ServerStats {
  final bool storageOnline;
  final String vaultPath;
  final int driveTotalBytes;
  final int driveFreeBytes;
  final int totalPhotos;
  final int totalVideos;
  final int totalFiles;
  final int totalBytes;
  final int favoriteCount;
  final int trashCount;
  final int trashBytes;
  final int workingSetBytes;

  const ServerStats({
    required this.storageOnline,
    required this.vaultPath,
    required this.driveTotalBytes,
    required this.driveFreeBytes,
    required this.totalPhotos,
    required this.totalVideos,
    this.totalFiles = 0,
    this.totalBytes = 0,
    this.favoriteCount = 0,
    this.trashCount = 0,
    this.trashBytes = 0,
    this.workingSetBytes = 0,
  });

  ServerStats copyWith({
    bool? storageOnline,
    String? vaultPath,
    int? driveTotalBytes,
    int? driveFreeBytes,
    int? totalPhotos,
    int? totalVideos,
    int? totalFiles,
    int? totalBytes,
    int? favoriteCount,
    int? trashCount,
    int? trashBytes,
    int? workingSetBytes,
  }) {
    return ServerStats(
      storageOnline: storageOnline ?? this.storageOnline,
      vaultPath: vaultPath ?? this.vaultPath,
      driveTotalBytes: driveTotalBytes ?? this.driveTotalBytes,
      driveFreeBytes: driveFreeBytes ?? this.driveFreeBytes,
      totalPhotos: totalPhotos ?? this.totalPhotos,
      totalVideos: totalVideos ?? this.totalVideos,
      totalFiles: totalFiles ?? this.totalFiles,
      totalBytes: totalBytes ?? this.totalBytes,
      favoriteCount: favoriteCount ?? this.favoriteCount,
      trashCount: trashCount ?? this.trashCount,
      trashBytes: trashBytes ?? this.trashBytes,
      workingSetBytes: workingSetBytes ?? this.workingSetBytes,
    );
  }

  factory ServerStats.fromJson(Map<String, dynamic> json) {
    return ServerStats(
      storageOnline: (json['storageOnline'] as bool?) ?? false,
      vaultPath: (json['vaultPath'] as String?) ?? '',
      driveTotalBytes: (json['driveTotalBytes'] as num?)?.toInt() ?? 0,
      driveFreeBytes: (json['driveFreeBytes'] as num?)?.toInt() ?? 0,
      totalPhotos: (json['totalPhotos'] as num?)?.toInt() ?? 0,
      totalVideos: (json['totalVideos'] as num?)?.toInt() ?? 0,
      totalFiles: (json['totalFiles'] as num?)?.toInt() ?? 0,
      totalBytes: (json['totalBytes'] as num?)?.toInt() ?? 0,
      favoriteCount: (json['favoriteCount'] as num?)?.toInt() ?? 0,
      trashCount: (json['trashCount'] as num?)?.toInt() ?? 0,
      trashBytes: (json['trashBytes'] as num?)?.toInt() ?? 0,
      workingSetBytes: (json['workingSetBytes'] as num?)?.toInt() ?? 0,
    );
  }
}

class InitUploadResponse {
  final bool alreadyExists;
  final String? uploadId;
  final int offset;
  final int chunkSize;
  final int? existingMediaId;

  const InitUploadResponse({
    required this.alreadyExists,
    required this.uploadId,
    required this.offset,
    required this.chunkSize,
    this.existingMediaId,
  });
}

class ChunkConflictException implements Exception {
  final int expectedOffset;
  ChunkConflictException(this.expectedOffset);
}

class TunnelStatus {
  final bool running;
  final bool starting;
  final String? tunnelUrl;
  final String? customPublicUrl;
  final String? effectivePublicUrl;
  final bool shareOnly;
  final String? lastError;

  const TunnelStatus({
    required this.running,
    required this.starting,
    this.tunnelUrl,
    this.customPublicUrl,
    this.effectivePublicUrl,
    this.shareOnly = true,
    this.lastError,
  });

  bool get hasPublicUrl =>
      effectivePublicUrl != null && effectivePublicUrl!.isNotEmpty;

  factory TunnelStatus.fromJson(Map<String, dynamic> json) {
    return TunnelStatus(
      running: (json['running'] as bool?) ?? false,
      starting: (json['starting'] as bool?) ?? false,
      tunnelUrl: json['tunnelUrl'] as String?,
      customPublicUrl: json['customPublicUrl'] as String?,
      effectivePublicUrl: json['effectivePublicUrl'] as String?,
      shareOnly: (json['shareOnly'] as bool?) ?? true,
      lastError: json['lastError'] as String?,
    );
  }
}

class ApiClient {
  final String baseUrl;
  final String token;
  final HttpClient _http;

  ApiClient({required String baseUrl, required this.token})
      : baseUrl = baseUrl.trim().replaceAll(RegExp(r'/+$'), ''),
        _http = HttpClient() {
    _http.connectionTimeout = const Duration(seconds: 15);
    _http.idleTimeout = const Duration(seconds: 30);
  }

  void close() => _http.close(force: true);

  Map<String, String> get authHeaders => {'X-Api-Key': token};

  String thumbUrl(int id) => '$baseUrl/api/media/$id/thumb';
  String fileUrl(int id) => '$baseUrl/api/media/$id/file';

  Uri _uri(String path) => Uri.parse('$baseUrl$path');

  Future<Map<String, dynamic>> ping() async {
    final req = await _http.getUrl(_uri('/api/health'));
    final res = await req.close();
    final body = await utf8.decoder.bind(res).join();
    if (res.statusCode != 200) {
      throw HttpException('Health check thất bại (${res.statusCode})');
    }
    return jsonDecode(body) as Map<String, dynamic>;
  }

  Future<ServerStats> getStats() async {
    final req = await _http.getUrl(_uri('/api/stats'));
    req.headers.set('X-Api-Key', token);
    final res = await req.close();
    final body = await utf8.decoder.bind(res).join();
    if (res.statusCode == 503) {
      throw const HttpException('Ổ cứng lưu trữ trên PC đang offline (503).');
    }
    if (res.statusCode == 401) {
      throw const HttpException('Token không hợp lệ hoặc đã bị thu hồi (401).');
    }
    if (res.statusCode != 200) {
      throw HttpException('Lỗi máy chủ (${res.statusCode})');
    }
    return ServerStats.fromJson(jsonDecode(body) as Map<String, dynamic>);
  }

  Future<MediaPageResult> fetchMedia({
    String? cursor,
    String? type,
    String? album,
    String? search,
    bool favorite = false,
    bool trash = false,
    int limit = 60,
  }) async {
    final qp = <String, String>{'limit': '$limit'};
    if (cursor != null && cursor.isNotEmpty) qp['cursor'] = cursor;
    if (type != null && type.isNotEmpty) qp['type'] = type;
    if (album != null && album.isNotEmpty) qp['album'] = album;
    if (search != null && search.isNotEmpty) qp['search'] = search;
    if (favorite) qp['favorite'] = '1';
    if (trash) qp['trash'] = '1';

    final uri = Uri.parse('$baseUrl/api/media').replace(queryParameters: qp);
    final req = await _http.getUrl(uri);
    req.headers.set('X-Api-Key', token);
    final res = await req.close();
    final body = await utf8.decoder.bind(res).join();
    if (res.statusCode != 200) {
      throw HttpException('Lỗi tải thư viện (${res.statusCode})');
    }
    final map = jsonDecode(body) as Map<String, dynamic>;
    final list = (map['items'] as List<dynamic>? ?? [])
        .map((e) => MediaItemModel.fromJson(e as Map<String, dynamic>))
        .toList();
    return MediaPageResult(
      items: list,
      nextCursor: map['nextCursor'] as String?,
    );
  }

  Future<List<CloudAlbumCount>> fetchAlbums() async {
    final req = await _http.getUrl(_uri('/api/media/albums'));
    req.headers.set('X-Api-Key', token);
    final res = await req.close();
    final body = await utf8.decoder.bind(res).join();
    if (res.statusCode != 200) return const [];
    final map = jsonDecode(body) as Map<String, dynamic>;
    return (map['albums'] as List<dynamic>? ?? [])
        .map((e) {
          final m = e as Map<String, dynamic>;
          return CloudAlbumCount(
            name: (m['name'] as String?) ?? 'Khác',
            count: (m['count'] as num?)?.toInt() ?? 0,
          );
        })
        .toList();
  }

  Future<MemoriesResult> fetchMemories() async {
    final req = await _http.getUrl(_uri('/api/media/memories'));
    req.headers.set('X-Api-Key', token);
    final res = await req.close();
    final body = await utf8.decoder.bind(res).join();
    if (res.statusCode != 200) {
      return const MemoriesResult(kind: 'highlights', title: '', items: []);
    }
    final map = jsonDecode(body) as Map<String, dynamic>;
    final items = (map['items'] as List<dynamic>? ?? [])
        .map((e) => MediaItemModel.fromJson(e as Map<String, dynamic>))
        .toList();
    return MemoriesResult(
      kind: (map['kind'] as String?) ?? 'highlights',
      title: (map['title'] as String?) ?? 'Khoảnh khắc nổi bật',
      items: items,
    );
  }

  Future<bool> setFavorite(int id, bool isFavorite) async {
    final req = await _http.postUrl(_uri('/api/media/$id/favorite'));
    req.headers.set('X-Api-Key', token);
    req.headers.contentType = ContentType.json;
    req.write(jsonEncode({'isFavorite': isFavorite}));
    final res = await req.close();
    await res.drain<void>();
    return res.statusCode == 200;
  }

  Future<bool> deleteMedia(int id, {bool permanent = false}) async {
    final path = permanent ? '/api/media/$id?permanent=1' : '/api/media/$id';
    final req = await _http.deleteUrl(_uri(path));
    req.headers.set('X-Api-Key', token);
    final res = await req.close();
    await res.drain<void>();
    return res.statusCode == 200;
  }

  Future<int> batchDelete(List<int> ids, {bool permanent = false}) async {
    if (ids.isEmpty) return 0;
    final req = await _http.postUrl(_uri('/api/media/batch-delete'));
    req.headers.set('X-Api-Key', token);
    req.headers.contentType = ContentType.json;
    req.write(jsonEncode({'ids': ids, 'permanent': permanent}));
    final res = await req.close();
    final body = await utf8.decoder.bind(res).join();
    if (res.statusCode != 200) {
      throw HttpException('Batch delete lỗi (${res.statusCode})');
    }
    final map = jsonDecode(body) as Map<String, dynamic>;
    return (map['count'] as num?)?.toInt() ?? 0;
  }

  Future<int> batchRestore(List<int> ids) async {
    if (ids.isEmpty) return 0;
    final req = await _http.postUrl(_uri('/api/media/batch-restore'));
    req.headers.set('X-Api-Key', token);
    req.headers.contentType = ContentType.json;
    req.write(jsonEncode({'ids': ids}));
    final res = await req.close();
    final body = await utf8.decoder.bind(res).join();
    if (res.statusCode != 200) {
      throw HttpException('Batch restore lỗi (${res.statusCode})');
    }
    final map = jsonDecode(body) as Map<String, dynamic>;
    return (map['count'] as num?)?.toInt() ?? 0;
  }

  Future<int> emptyTrash() async {
    final req = await _http.postUrl(_uri('/api/media/trash/empty'));
    req.headers.set('X-Api-Key', token);
    final res = await req.close();
    final body = await utf8.decoder.bind(res).join();
    if (res.statusCode != 200) {
      throw HttpException('Dọn thùng rác lỗi (${res.statusCode})');
    }
    final map = jsonDecode(body) as Map<String, dynamic>;
    return (map['deletedCount'] as num?)?.toInt() ?? 0;
  }

  Future<File> downloadToTempFile(int id, String fileName) async {
    final dir = await getTemporaryDirectory();
    final safeName = fileName.replaceAll(RegExp(r'[^\w\-.]+'), '_');
    final outFile = File('${dir.path}/upanh_${id}_$safeName');
    final req = await _http.getUrl(_uri('/api/media/$id/file'));
    req.headers.set('X-Api-Key', token);
    final res = await req.close();
    if (res.statusCode != 200) {
      throw HttpException('Tải file thất bại (${res.statusCode})');
    }
    final sink = outFile.openWrite();
    await res.pipe(sink);
    return outFile;
  }

  Future<Directory> _ensureVideoCacheDir() async {
    final dir = await getTemporaryDirectory();
    final vdir = Directory('${dir.path}/upanh_vcache');
    if (!await vdir.exists()) {
      await vdir.create(recursive: true);
    }
    return vdir;
  }

  Future<File?> getCachedVideoIfReady(int id, String fileName) async {
    final vdir = await _ensureVideoCacheDir();
    final dot = fileName.lastIndexOf('.');
    final ext = (dot > 0 && dot < fileName.length - 1)
        ? fileName.substring(dot).toLowerCase()
        : '.mp4';
    final target = File('${vdir.path}/vid_$id$ext');
    if (await target.exists() && await target.length() > 0) {
      return target;
    }
    return null;
  }

  Future<File?> downloadToCacheFile(
    int id,
    String fileName, {
    void Function(double pct)? onProgress,
    bool Function()? isCancelled,
  }) async {
    final vdir = await _ensureVideoCacheDir();
    final dot = fileName.lastIndexOf('.');
    final ext = (dot > 0 && dot < fileName.length - 1)
        ? fileName.substring(dot).toLowerCase()
        : '.mp4';
    final target = File('${vdir.path}/vid_$id$ext');
    if (await target.exists() && await target.length() > 0) {
      onProgress?.call(1.0);
      return target;
    }

    // Enforce 150 MB LRU cap on cached video directory
    const maxCacheBytes = 150 * 1024 * 1024;
    try {
      final existing = vdir
          .listSync()
          .whereType<File>()
          .where((f) => !f.path.endsWith('.part'))
          .map((f) => (file: f, stat: f.statSync()))
          .toList()
        ..sort((a, b) => a.stat.modified.compareTo(b.stat.modified));
      int total = existing.fold<int>(0, (s, e) => s + e.stat.size);
      for (final entry in existing) {
        if (total <= maxCacheBytes) break;
        total -= entry.stat.size;
        try {
          entry.file.deleteSync();
        } catch (_) {}
      }
    } catch (_) {}

    final partFile = File('${target.path}.part');
    final req = await _http.getUrl(_uri('/api/media/$id/file'));
    req.headers.set('X-Api-Key', token);
    final res = await req.close();
    if (res.statusCode != 200) {
      throw HttpException('Tải đệm video thất bại (${res.statusCode})');
    }

    final expectedLen = res.contentLength;
    int received = 0;
    final sink = partFile.openWrite();
    try {
      await for (final chunk in res) {
        if (isCancelled?.call() == true) {
          await sink.close();
          if (await partFile.exists()) await partFile.delete();
          return null;
        }
        sink.add(chunk);
        received += chunk.length;
        if (expectedLen > 0) {
          onProgress?.call((received / expectedLen).clamp(0.0, 1.0));
        }
      }
      await sink.flush();
      await sink.close();
      if (await target.exists()) await target.delete();
      return await partFile.rename(target.path);
    } catch (_) {
      await sink.close();
      if (await partFile.exists()) await partFile.delete();
      rethrow;
    }
  }

  Future<Set<String>> checkHashes(List<String> hashes) async {
    final req = await _http.postUrl(_uri('/api/sync/check'));
    req.headers.set('X-Api-Key', token);
    req.headers.contentType = ContentType.json;
    req.write(jsonEncode({'hashes': hashes}));
    final res = await req.close();
    final body = await utf8.decoder.bind(res).join();
    if (res.statusCode != 200) {
      throw HttpException('Check hash lỗi (${res.statusCode}): $body');
    }
    final map = jsonDecode(body) as Map<String, dynamic>;
    final existing = (map['existing'] as List<dynamic>? ?? [])
        .map((e) => e.toString().toLowerCase())
        .toSet();
    return existing;
  }

  Future<InitUploadResponse> initUpload({
    required String sha256,
    required String fileName,
    required int fileSize,
    String? mimeType,
    String? takenAt,
    String? albumName,
    String? deviceName,
  }) async {
    final req = await _http.postUrl(_uri('/api/uploads/init'));
    req.headers.set('X-Api-Key', token);
    req.headers.contentType = ContentType.json;
    req.write(jsonEncode({
      'sha256': sha256,
      'fileName': fileName,
      'fileSize': fileSize,
      'mimeType': mimeType,
      'takenAt': takenAt,
      'albumName': albumName,
      'deviceName': deviceName,
    }));
    final res = await req.close();
    final body = await utf8.decoder.bind(res).join();
    if (res.statusCode != 200) {
      throw HttpException('Init upload lỗi (${res.statusCode}): $body');
    }
    final map = jsonDecode(body) as Map<String, dynamic>;
    return InitUploadResponse(
      alreadyExists: (map['alreadyExists'] as bool?) ?? false,
      uploadId: map['uploadId'] as String?,
      offset: (map['offset'] as num?)?.toInt() ?? 0,
      chunkSize: (map['chunkSize'] as num?)?.toInt() ?? (8 * 1024 * 1024),
      existingMediaId: (map['existingMediaId'] as num?)?.toInt(),
    );
  }

  Future<int> uploadChunk(String uploadId, int offset, Uint8List bytes) async {
    final req = await _http.patchUrl(_uri('/api/uploads/$uploadId'));
    req.headers.set('X-Api-Key', token);
    req.headers.set('Upload-Offset', offset.toString());
    req.headers.contentType = ContentType.binary;
    req.contentLength = bytes.length;
    req.add(bytes);
    final res = await req.close();
    final body = await utf8.decoder.bind(res).join();

    if (res.statusCode == 409) {
      final map = jsonDecode(body) as Map<String, dynamic>;
      final expected = (map['expectedOffset'] as num?)?.toInt() ?? 0;
      throw ChunkConflictException(expected);
    }
    if (res.statusCode != 200) {
      throw HttpException('Upload chunk lỗi (${res.statusCode}): $body');
    }
    final map = jsonDecode(body) as Map<String, dynamic>;
    return (map['offset'] as num?)?.toInt() ?? (offset + bytes.length);
  }

  Future<MediaItemModel?> completeUpload(
    String uploadId, {
    Uint8List? thumbBytes,
  }) async {
    final req = await _http.postUrl(_uri('/api/uploads/$uploadId/complete'));
    req.headers.set('X-Api-Key', token);
    if (thumbBytes != null && thumbBytes.isNotEmpty) {
      req.headers.contentType = ContentType('image', 'jpeg');
      req.contentLength = thumbBytes.length;
      req.add(thumbBytes);
    } else {
      req.contentLength = 0;
    }
    final res = await req.close();
    final body = await utf8.decoder.bind(res).join();
    if (res.statusCode != 200) {
      throw HttpException('Complete upload lỗi (${res.statusCode}): $body');
    }
    try {
      final decoded = jsonDecode(body);
      if (decoded is Map<String, dynamic> &&
          decoded['media'] is Map<String, dynamic>) {
        return MediaItemModel.fromJson(decoded['media'] as Map<String, dynamic>);
      }
    } catch (_) {}
    return null;
  }

  // ========== Drive Folders ==========

  Future<CloudFolderView> fetchFolderView({int? folderId}) async {
    final path = folderId == null ? '/api/folders' : '/api/folders/$folderId';
    final req = await _http.getUrl(_uri(path));
    req.headers.set('X-Api-Key', token);
    final res = await req.close();
    final body = await utf8.decoder.bind(res).join();
    if (res.statusCode != 200) {
      throw HttpException('Lỗi tải thư mục (${res.statusCode})');
    }
    final map = jsonDecode(body) as Map<String, dynamic>;
    final folderJson = map['folder'] as Map<String, dynamic>?;
    final breadcrumbs = (map['breadcrumbs'] as List<dynamic>? ?? [])
        .map((e) => CloudBreadcrumb.fromJson(e as Map<String, dynamic>))
        .toList();
    final folders = (map['folders'] as List<dynamic>? ?? [])
        .map((e) => CloudFolderModel.fromJson(e as Map<String, dynamic>))
        .toList();
    final items = (map['items'] as List<dynamic>? ?? [])
        .map((e) => MediaItemModel.fromJson(e as Map<String, dynamic>))
        .toList();
    return CloudFolderView(
      folder: folderJson != null ? CloudFolderModel.fromJson(folderJson) : null,
      breadcrumbs: breadcrumbs,
      folders: folders,
      items: items,
    );
  }

  Future<List<CloudFolderModel>> fetchFlatFolders() async {
    final req = await _http.getUrl(_uri('/api/folders?flat=1'));
    req.headers.set('X-Api-Key', token);
    final res = await req.close();
    final body = await utf8.decoder.bind(res).join();
    if (res.statusCode != 200) {
      throw HttpException('Lỗi tải danh sách thư mục (${res.statusCode})');
    }
    final map = jsonDecode(body) as Map<String, dynamic>;
    return (map['folders'] as List<dynamic>? ?? [])
        .map((e) => CloudFolderModel.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  Future<CloudFolderModel> createFolder({
    required String name,
    int? parentId,
    String color = '#4f46e5',
  }) async {
    final req = await _http.postUrl(_uri('/api/folders'));
    req.headers.set('X-Api-Key', token);
    req.headers.contentType = ContentType.json;
    req.write(jsonEncode({
      'name': name,
      'parentId': parentId,
      'color': color,
    }));
    final res = await req.close();
    final body = await utf8.decoder.bind(res).join();
    if (res.statusCode != 200) {
      final err = _extractError(body) ?? 'Tạo thư mục lỗi (${res.statusCode})';
      throw HttpException(err);
    }
    final map = jsonDecode(body) as Map<String, dynamic>;
    return CloudFolderModel.fromJson(map['folder'] as Map<String, dynamic>);
  }

  Future<CloudFolderModel> updateFolder(
    int id, {
    String? name,
    String? color,
  }) async {
    final req = await _http.patchUrl(_uri('/api/folders/$id'));
    req.headers.set('X-Api-Key', token);
    req.headers.contentType = ContentType.json;
    req.write(jsonEncode({
      'name': ?name,
      'color': ?color,
    }));
    final res = await req.close();
    final body = await utf8.decoder.bind(res).join();
    if (res.statusCode != 200) {
      final err = _extractError(body) ?? 'Sửa thư mục lỗi (${res.statusCode})';
      throw HttpException(err);
    }
    final map = jsonDecode(body) as Map<String, dynamic>;
    return CloudFolderModel.fromJson(map['folder'] as Map<String, dynamic>);
  }

  Future<void> deleteFolder(int id) async {
    final req = await _http.deleteUrl(_uri('/api/folders/$id'));
    req.headers.set('X-Api-Key', token);
    final res = await req.close();
    await res.drain<void>();
    if (res.statusCode != 200) {
      throw HttpException('Xóa thư mục lỗi (${res.statusCode})');
    }
  }

  Future<int> addItemsToFolder(int folderId, List<int> mediaIds) async {
    if (mediaIds.isEmpty) return 0;
    final req = await _http.postUrl(_uri('/api/folders/$folderId/items'));
    req.headers.set('X-Api-Key', token);
    req.headers.contentType = ContentType.json;
    req.write(jsonEncode({'mediaIds': mediaIds}));
    final res = await req.close();
    final body = await utf8.decoder.bind(res).join();
    if (res.statusCode != 200) {
      throw HttpException('Thêm vào thư mục lỗi (${res.statusCode})');
    }
    final map = jsonDecode(body) as Map<String, dynamic>;
    return (map['added'] as num?)?.toInt() ?? 0;
  }

  Future<int> removeItemsFromFolder(int folderId, List<int> mediaIds) async {
    if (mediaIds.isEmpty) return 0;
    final req =
        await _http.postUrl(_uri('/api/folders/$folderId/items/remove'));
    req.headers.set('X-Api-Key', token);
    req.headers.contentType = ContentType.json;
    req.write(jsonEncode({'mediaIds': mediaIds}));
    final res = await req.close();
    final body = await utf8.decoder.bind(res).join();
    if (res.statusCode != 200) {
      throw HttpException('Gỡ khỏi thư mục lỗi (${res.statusCode})');
    }
    final map = jsonDecode(body) as Map<String, dynamic>;
    return (map['removed'] as num?)?.toInt() ?? 0;
  }

  // ========== Public Shares ==========

  Future<List<ShareLinkModel>> fetchShares() async {
    final req = await _http.getUrl(_uri('/api/shares'));
    req.headers.set('X-Api-Key', token);
    final res = await req.close();
    final body = await utf8.decoder.bind(res).join();
    if (res.statusCode != 200) {
      throw HttpException('Lỗi tải danh sách chia sẻ (${res.statusCode})');
    }
    final map = jsonDecode(body) as Map<String, dynamic>;
    return (map['shares'] as List<dynamic>? ?? [])
        .map((e) => ShareLinkModel.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  Future<ShareLinkModel> createShare({
    required String targetType,
    int? targetId,
    List<int>? mediaIds,
    String? title,
    String? description,
    String? password,
    double? expiresInHours,
    bool allowDownload = true,
  }) async {
    final req = await _http.postUrl(_uri('/api/shares'));
    req.headers.set('X-Api-Key', token);
    req.headers.contentType = ContentType.json;
    req.write(jsonEncode({
      'targetType': targetType,
      'targetId': targetId,
      'mediaIds': mediaIds,
      'title': title,
      'description': description,
      'password': password,
      'expiresInHours': expiresInHours,
      'allowDownload': allowDownload,
    }));
    final res = await req.close();
    final body = await utf8.decoder.bind(res).join();
    if (res.statusCode != 200) {
      final err = _extractError(body) ?? 'Tạo chia sẻ lỗi (${res.statusCode})';
      throw HttpException(err);
    }
    final map = jsonDecode(body) as Map<String, dynamic>;
    return ShareLinkModel.fromJson(map['share'] as Map<String, dynamic>);
  }

  Future<ShareLinkModel> updateShare(
    int id, {
    String? title,
    String? description,
    String? password,
    bool clearPassword = false,
    bool? allowDownload,
    bool? isActive,
    double? expiresInHours,
    bool clearExpiry = false,
  }) async {
    final req = await _http.patchUrl(_uri('/api/shares/$id'));
    req.headers.set('X-Api-Key', token);
    req.headers.contentType = ContentType.json;
    req.write(jsonEncode({
      'title': ?title,
      'description': ?description,
      'password': ?password,
      'clearPassword': clearPassword,
      'allowDownload': ?allowDownload,
      'isActive': ?isActive,
      'expiresInHours': ?expiresInHours,
      'clearExpiry': clearExpiry,
    }));
    final res = await req.close();
    final body = await utf8.decoder.bind(res).join();
    if (res.statusCode != 200) {
      final err = _extractError(body) ?? 'Cập nhật chia sẻ lỗi (${res.statusCode})';
      throw HttpException(err);
    }
    final map = jsonDecode(body) as Map<String, dynamic>;
    return ShareLinkModel.fromJson(map['share'] as Map<String, dynamic>);
  }

  Future<void> deleteShare(int id) async {
    final req = await _http.deleteUrl(_uri('/api/shares/$id'));
    req.headers.set('X-Api-Key', token);
    final res = await req.close();
    await res.drain<void>();
    if (res.statusCode != 200) {
      throw HttpException('Xóa chia sẻ lỗi (${res.statusCode})');
    }
  }

  Future<Uint8List?> fetchShareQrBytes(int shareId, String fullUrl) async {
    final uri = Uri.parse('$baseUrl/api/shares/$shareId/qr')
        .replace(queryParameters: {'url': fullUrl});
    final req = await _http.getUrl(uri);
    req.headers.set('X-Api-Key', token);
    final res = await req.close();
    final body = await utf8.decoder.bind(res).join();
    if (res.statusCode != 200) return null;
    final map = jsonDecode(body) as Map<String, dynamic>;
    final dataUri = map['qrDataUri'] as String?;
    if (dataUri == null) return null;
    const prefix = 'data:image/png;base64,';
    final b64 = dataUri.startsWith(prefix)
        ? dataUri.substring(prefix.length)
        : dataUri;
    return base64Decode(b64);
  }

  // ========== Public Tunnel Controls ==========

  Future<TunnelStatus> getTunnelStatus() async {
    final req = await _http.getUrl(_uri('/api/tunnel/status'));
    req.headers.set('X-Api-Key', token);
    final res = await req.close();
    final body = await utf8.decoder.bind(res).join();
    if (res.statusCode != 200) {
      throw HttpException('Lỗi kiểm tra Public Tunnel (${res.statusCode})');
    }
    return TunnelStatus.fromJson(jsonDecode(body) as Map<String, dynamic>);
  }

  Future<TunnelStatus> startPublicTunnel() async {
    final req = await _http.postUrl(_uri('/api/tunnel/start'));
    req.headers.set('X-Api-Key', token);
    req.contentLength = 0;
    final res = await req.close();
    final body = await utf8.decoder.bind(res).join();
    if (res.statusCode != 200) {
      final err = _extractError(body) ?? 'Không mở được Public Tunnel (${res.statusCode})';
      throw HttpException(err);
    }
    return TunnelStatus.fromJson(jsonDecode(body) as Map<String, dynamic>);
  }

  Future<TunnelStatus> stopPublicTunnel() async {
    final req = await _http.postUrl(_uri('/api/tunnel/stop'));
    req.headers.set('X-Api-Key', token);
    req.contentLength = 0;
    final res = await req.close();
    final body = await utf8.decoder.bind(res).join();
    if (res.statusCode != 200) {
      throw HttpException('Không tắt được Public Tunnel (${res.statusCode})');
    }
    return TunnelStatus.fromJson(jsonDecode(body) as Map<String, dynamic>);
  }

  String? _extractError(String body) {
    try {
      final map = jsonDecode(body);
      if (map is Map<String, dynamic>) {
        return map['error'] as String?;
      }
    } catch (_) {}
    return null;
  }
}
