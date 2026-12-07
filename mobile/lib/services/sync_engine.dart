import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:photo_manager/photo_manager.dart';

import '../models/app_config.dart';
import '../models/media_item.dart';
import 'api_client.dart';
import 'config_store.dart';
import 'live_cloud_store.dart';

class SyncProgress {
  final bool isRunning;
  final int totalFiles;
  final int completedFiles;
  final int skippedFiles;
  final int failedFiles;
  final String currentFileName;
  final double currentFileProgress;
  final double speedBytesPerSec;
  final String statusText;

  const SyncProgress({
    this.isRunning = false,
    this.totalFiles = 0,
    this.completedFiles = 0,
    this.skippedFiles = 0,
    this.failedFiles = 0,
    this.currentFileName = '',
    this.currentFileProgress = 0,
    this.speedBytesPerSec = 0,
    this.statusText = 'Sẵn sàng',
  });
}

class SyncSummary {
  final int uploaded;
  final int skipped;
  final int failed;
  final String message;

  const SyncSummary({
    required this.uploaded,
    required this.skipped,
    required this.failed,
    required this.message,
  });
}

class _PendingAsset {
  final AssetEntity entity;
  final String albumName;
  final String modKey;

  const _PendingAsset({
    required this.entity,
    required this.albumName,
    required this.modKey,
  });
}

class _CandidateAsset {
  final AssetEntity entity;
  final String albumName;
  final File file;
  final int fileSize;
  final String sha256;
  final String modifiedKey;

  _CandidateAsset({
    required this.entity,
    required this.albumName,
    required this.file,
    required this.fileSize,
    required this.sha256,
    required this.modifiedKey,
  });
}

class SyncEngine {
  static const int _notifId = 9001;
  static const String _channelId = 'upanh_sync_channel';
  static const String _channelName = 'Đồng bộ UpAnh';
  static const int _batchSize = 20;
  static const int _hashConcurrency = 4;

  final ConfigStore _store;
  final FlutterLocalNotificationsPlugin _notifications =
      FlutterLocalNotificationsPlugin();
  bool _notifInitialized = false;
  bool _cancelRequested = false;

  SyncEngine({ConfigStore? store}) : _store = store ?? ConfigStore();

  void requestCancel() {
    _cancelRequested = true;
  }

  Future<void> _ensureNotifications() async {
    if (_notifInitialized) return;
    try {
      await _notifications.initialize(
        settings: const InitializationSettings(
          android: AndroidInitializationSettings('@mipmap/ic_launcher'),
        ),
      );
      _notifInitialized = true;
    } catch (_) {
      // Ignore in environments without notification support
    }
  }

  Future<void> _showProgressNotif(String title, String body,
      {int? progress, int? maxProgress, bool ongoing = true}) async {
    await _ensureNotifications();
    try {
      await _notifications.show(
        id: _notifId,
        title: title,
        body: body,
        notificationDetails: NotificationDetails(
          android: AndroidNotificationDetails(
            _channelId,
            _channelName,
            channelDescription: 'Hiển thị tiến trình đồng bộ ảnh và video',
            importance: Importance.low,
            priority: Priority.low,
            onlyAlertOnce: true,
            ongoing: ongoing,
            showProgress: maxProgress != null && maxProgress > 0,
            maxProgress: maxProgress ?? 0,
            progress: progress ?? 0,
          ),
        ),
      );
    } catch (_) {
      // Ignore notification failure
    }
  }

  Future<SyncSummary> runSync({
    AppConfig? overrideConfig,
    bool backgroundMode = false,
    void Function(SyncProgress progress)? onProgress,
    void Function(MediaItemModel media)? onItemUploaded,
  }) async {
    _cancelRequested = false;
    final config = overrideConfig ?? await _store.loadConfig();

    void emit(SyncProgress p) {
      onProgress?.call(p);
    }

    if (!config.isConfigured) {
      const msg = 'Chưa cấu hình URL server hoặc Token.';
      emit(const SyncProgress(isRunning: false, statusText: msg));
      return const SyncSummary(uploaded: 0, skipped: 0, failed: 0, message: msg);
    }

    emit(const SyncProgress(
        isRunning: true, statusText: 'Đang kiểm tra kết nối server...'));

    final api = ApiClient(baseUrl: config.serverUrl, token: config.deviceToken);
    final syncedCache = await _store.loadSyncedCache();
    final hashCache = await _store.loadHashCache();
    bool syncedDirty = false;
    bool hashDirty = false;

    int uploaded = 0;
    int skipped = 0;
    int failed = 0;
    int discoveredPending = 0;
    DateTime lastFileProgressEmit = DateTime.fromMillisecondsSinceEpoch(0);

    Future<void> flushCaches() async {
      if (hashDirty) {
        await _store.saveHashCache(hashCache);
        hashDirty = false;
      }
      if (syncedDirty) {
        await _store.saveSyncedCache(syncedCache);
        syncedDirty = false;
      }
    }

    Future<void> processBatch(List<_PendingAsset> batch) async {
      if (batch.isEmpty || _cancelRequested) return;

      emit(SyncProgress(
        isRunning: true,
        totalFiles: discoveredPending,
        completedFiles: uploaded,
        skippedFiles: skipped,
        failedFiles: failed,
        statusText: 'Đang kiểm tra nhanh ${batch.length} file mới...',
      ));

      final candidates = <_CandidateAsset>[];
      final needHash = <_PendingAsset>[];

      for (final p in batch) {
        if (_cancelRequested) break;
        final cachedHashEntry = hashCache[p.entity.id];
        if (cachedHashEntry != null &&
            cachedHashEntry.startsWith('${p.modKey}|')) {
          final parts = cachedHashEntry.split('|');
          if (parts.length >= 3 && parts[2].length == 64) {
            final file = await p.entity.file ?? await p.entity.originFile;
            final size = int.tryParse(parts[1]) ?? 0;
            if (file != null && size > 0) {
              candidates.add(_CandidateAsset(
                entity: p.entity,
                albumName: p.albumName,
                file: file,
                fileSize: size,
                sha256: parts[2],
                modifiedKey: cachedHashEntry,
              ));
              continue;
            }
          }
        }
        needHash.add(p);
      }

      // Hash remaining uncached files in parallel off the UI isolate
      for (int i = 0; i < needHash.length && !_cancelRequested; i += _hashConcurrency) {
        final slice = needHash.sublist(
          i,
          i + _hashConcurrency > needHash.length
              ? needHash.length
              : i + _hashConcurrency,
        );
        final hashed = await Future.wait(slice.map((p) async {
          try {
            final file = await p.entity.file ?? await p.entity.originFile;
            if (file == null || !await file.exists()) return null;
            final size = await file.length();
            if (size <= 0) return null;
            final hash = await computeFileSha256(file);
            final key = '${p.modKey}|$size|$hash';
            hashCache[p.entity.id] = key;
            hashDirty = true;
            return _CandidateAsset(
              entity: p.entity,
              albumName: p.albumName,
              file: file,
              fileSize: size,
              sha256: hash,
              modifiedKey: key,
            );
          } catch (_) {
            return null;
          }
        }));
        for (final item in hashed) {
          if (item != null) candidates.add(item);
        }
      }

      if (candidates.isEmpty || _cancelRequested) {
        await flushCaches();
        return;
      }

      // Single fast server check for this batch
      final existingHashes =
          await api.checkHashes(candidates.map((c) => c.sha256).toList());

      final toUpload = <_CandidateAsset>[];
      for (final c in candidates) {
        if (existingHashes.contains(c.sha256)) {
          syncedCache[c.entity.id] = c.modifiedKey;
          syncedDirty = true;
          skipped++;
        } else {
          toUpload.add(c);
        }
      }

      for (final item in toUpload) {
        if (_cancelRequested) break;
        final name = item.entity.title ?? item.file.uri.pathSegments.last;

        await _showProgressNotif(
          'UpAnh đang đồng bộ ($uploaded đã lên)',
          name,
          progress: uploaded,
          maxProgress: discoveredPending > 0 ? discoveredPending : 1,
        );

        try {
          final uploadedMedia = await _uploadSingle(
            api: api,
            item: item,
            fileName: name,
            deviceName: config.deviceName,
            onFileProgress: (pct, speed) {
              final now = DateTime.now();
              if (pct < 1.0 &&
                  now.difference(lastFileProgressEmit) <
                      const Duration(milliseconds: 180)) {
                return;
              }
              lastFileProgressEmit = now;
              emit(SyncProgress(
                isRunning: true,
                totalFiles: discoveredPending,
                completedFiles: uploaded,
                skippedFiles: skipped,
                failedFiles: failed,
                currentFileName: name,
                currentFileProgress: pct,
                speedBytesPerSec: speed,
                statusText: 'Đang tải lên: $name',
              ));
            },
          );
          syncedCache[item.entity.id] = item.modifiedKey;
          syncedDirty = true;
          uploaded++;
          if (uploadedMedia != null) {
            LiveCloudStore.instance.recordUploadedMedia(uploadedMedia);
            onItemUploaded?.call(uploadedMedia);
          }
          emit(SyncProgress(
            isRunning: true,
            totalFiles: discoveredPending,
            completedFiles: uploaded,
            skippedFiles: skipped,
            failedFiles: failed,
            currentFileName: name,
            currentFileProgress: 1.0,
            statusText: 'Đã đẩy xong: $name',
          ));
        } catch (e) {
          failed++;
          await _store.appendLog('${_shortNow()} • Lỗi $name: $e');
        }
      }

      await flushCaches();
    }

    try {
      final stats = await api.getStats();
      LiveCloudStore.instance.setStats(stats);
      if (!stats.storageOnline) {
        const msg = 'Ổ cứng trên PC đang offline.';
        emit(const SyncProgress(isRunning: false, statusText: msg));
        return const SyncSummary(uploaded: 0, skipped: 0, failed: 0, message: msg);
      }

      final perm = await PhotoManager.requestPermissionExtend();
      if (!perm.hasAccess) {
        const msg = 'Chưa được cấp quyền đọc Ảnh & Video.';
        emit(const SyncProgress(isRunning: false, statusText: msg));
        return const SyncSummary(uploaded: 0, skipped: 0, failed: 0, message: msg);
      }

      emit(const SyncProgress(
          isRunning: true, statusText: 'Đang quét nhanh thư viện trên máy...'));

      final allAlbums = await PhotoManager.getAssetPathList(
        type: RequestType.common,
        hasAll: true,
      );

      List<AssetPathEntity> targetAlbums;
      if (config.selectedAlbumIds.isNotEmpty) {
        final selectedSet = config.selectedAlbumIds.toSet();
        targetAlbums =
            allAlbums.where((a) => selectedSet.contains(a.id)).toList();
      } else {
        final cameraAlbums = allAlbums
            .where((a) => !a.isAll && a.name.toLowerCase() == 'camera')
            .toList();
        if (cameraAlbums.isNotEmpty) {
          targetAlbums = cameraAlbums;
        } else {
          targetAlbums = allAlbums.where((a) => a.isAll).take(1).toList();
          if (targetAlbums.isEmpty) {
            targetAlbums = allAlbums.take(1).toList();
          }
        }
      }

      final seenAssetIds = <String>{};
      final batchBuffer = <_PendingAsset>[];

      for (final album in targetAlbums) {
        if (_cancelRequested) break;
        final totalCount = await album.assetCountAsync;
        const pageSize = 200;
        for (int page = 0; page * pageSize < totalCount; page++) {
          if (_cancelRequested) break;
          final assets =
              await album.getAssetListPaged(page: page, size: pageSize);
          if (assets.isEmpty) break;

          for (final asset in assets) {
            if (_cancelRequested) break;
            if (!seenAssetIds.add(asset.id)) continue;

            final modKey =
                '${asset.modifiedDateSecond ?? asset.modifiedDateTime.millisecondsSinceEpoch ~/ 1000}';
            final synced = syncedCache[asset.id];
            if (synced != null && synced.startsWith('$modKey|')) {
              skipped++;
              continue;
            }

            discoveredPending++;
            if (discoveredPending % 15 == 1) {
              emit(SyncProgress(
                isRunning: true,
                totalFiles: discoveredPending,
                completedFiles: uploaded,
                skippedFiles: skipped,
                failedFiles: failed,
                statusText:
                    'Đang quét: $discoveredPending mới, $skipped đã đồng bộ...',
              ));
            }
            batchBuffer.add(_PendingAsset(
              entity: asset,
              albumName: album.isAll ? 'Camera' : album.name,
              modKey: modKey,
            ));

            if (batchBuffer.length >= _batchSize) {
              final currentBatch = List<_PendingAsset>.from(batchBuffer);
              batchBuffer.clear();
              await processBatch(currentBatch);
            }
          }
        }
      }

      if (batchBuffer.isNotEmpty && !_cancelRequested) {
        await processBatch(List<_PendingAsset>.from(batchBuffer));
      }

      await _store.saveLastSyncAt(DateTime.now());
      final summaryMsg = _cancelRequested
          ? 'Đã dừng: lên $uploaded, bỏ qua $skipped, lỗi $failed.'
          : uploaded == 0 && failed == 0
              ? 'Tất cả đã đồng bộ ($skipped file đã có).'
              : 'Hoàn tất: lên $uploaded, bỏ qua $skipped, lỗi $failed.';
      await _store.appendLog('${_shortNow()} • $summaryMsg');

      if (uploaded > 0 || failed > 0) {
        await _showProgressNotif(
          'UpAnh đồng bộ xong',
          summaryMsg,
          ongoing: false,
        );
      }

      emit(SyncProgress(
        isRunning: false,
        totalFiles: discoveredPending,
        completedFiles: uploaded,
        skippedFiles: skipped,
        failedFiles: failed,
        currentFileProgress: 1,
        statusText: summaryMsg,
      ));

      return SyncSummary(
        uploaded: uploaded,
        skipped: skipped,
        failed: failed,
        message: summaryMsg,
      );
    } catch (e) {
      final msg = 'Lỗi đồng bộ: $e';
      if (!backgroundMode) {
        await _store.appendLog('${_shortNow()} • $msg');
      }
      emit(SyncProgress(isRunning: false, statusText: msg));
      return SyncSummary(uploaded: 0, skipped: 0, failed: 1, message: msg);
    } finally {
      await flushCaches();
      api.close();
    }
  }

  Future<MediaItemModel?> _uploadSingle({
    required ApiClient api,
    required _CandidateAsset item,
    required String fileName,
    required String deviceName,
    required void Function(double pct, double speedBytesPerSec) onFileProgress,
  }) async {
    final init = await api.initUpload(
      sha256: item.sha256,
      fileName: fileName,
      fileSize: item.fileSize,
      mimeType: await item.entity.mimeTypeAsync,
      takenAt: item.entity.createDateTime.toUtc().toIso8601String(),
      albumName: item.albumName,
      deviceName: deviceName,
    );

    if (init.alreadyExists || init.uploadId == null) {
      onFileProgress(1.0, 0);
      return null;
    }

    final uploadId = init.uploadId!;
    int offset = init.offset;
    final chunkSize = init.chunkSize;
    final raf = await item.file.open(mode: FileMode.read);

    try {
      final sw = Stopwatch()..start();
      int sessionBytes = 0;

      while (offset < item.fileSize) {
        if (_cancelRequested) {
          throw Exception('Cancelled');
        }
        await raf.setPosition(offset);
        final toRead = (item.fileSize - offset) < chunkSize
            ? (item.fileSize - offset)
            : chunkSize;
        final chunk = await raf.read(toRead);
        if (chunk.isEmpty) break;

        try {
          offset = await api.uploadChunk(uploadId, offset, chunk);
          sessionBytes += chunk.length;
          final elapsedSec = sw.elapsedMilliseconds / 1000.0;
          final speed = elapsedSec > 0 ? sessionBytes / elapsedSec : 0.0;
          onFileProgress(offset / item.fileSize, speed);
        } on ChunkConflictException catch (conflict) {
          offset = conflict.expectedOffset;
        }
      }
    } finally {
      await raf.close();
    }

    Uint8List? videoThumb;
    if (item.entity.type == AssetType.video) {
      try {
        videoThumb = await item.entity.thumbnailDataWithSize(
          const ThumbnailSize(400, 400),
          quality: 75,
        );
      } catch (_) {
        videoThumb = null;
      }
    }

    final completed = await api.completeUpload(uploadId, thumbBytes: videoThumb);
    onFileProgress(1.0, 0);
    return completed;
  }

  Future<String> computeFileSha256(File file) {
    final path = file.path;
    return Isolate.run(() => _computeSha256FileSync(path));
  }

  Future<bool> uploadArbitraryFile({
    required File file,
    required String fileName,
    required AppConfig config,
    String albumName = 'Files',
    void Function(double pct, double speedBytesPerSec)? onProgress,
    void Function(int mediaId)? onCompletedMediaId,
  }) async {
    if (!config.isConfigured || !await file.exists()) return false;
    final fileSize = await file.length();
    if (fileSize <= 0) return false;

    final hash = await computeFileSha256(file);
    final stat = await file.stat();
    final api = ApiClient(baseUrl: config.serverUrl, token: config.deviceToken);
    try {
      final init = await api.initUpload(
        sha256: hash,
        fileName: fileName,
        fileSize: fileSize,
        takenAt: stat.modified.toUtc().toIso8601String(),
        albumName: albumName,
        deviceName: config.deviceName,
      );
      if (init.alreadyExists || init.uploadId == null) {
        if (init.existingMediaId != null) {
          onCompletedMediaId?.call(init.existingMediaId!);
        }
        onProgress?.call(1.0, 0);
        return true;
      }

      final uploadId = init.uploadId!;
      int offset = init.offset;
      final chunkSize = init.chunkSize;
      final raf = await file.open(mode: FileMode.read);

      try {
        final sw = Stopwatch()..start();
        int sentBytes = 0;
        while (offset < fileSize) {
          await raf.setPosition(offset);
          final toRead = (fileSize - offset) < chunkSize
              ? (fileSize - offset)
              : chunkSize;
          final chunk = await raf.read(toRead);
          if (chunk.isEmpty) break;
          try {
            offset = await api.uploadChunk(uploadId, offset, chunk);
            sentBytes += chunk.length;
            final sec = sw.elapsedMilliseconds / 1000.0;
            onProgress?.call(offset / fileSize, sec > 0 ? sentBytes / sec : 0);
          } on ChunkConflictException catch (c) {
            offset = c.expectedOffset;
          }
        }
      } finally {
        await raf.close();
      }

      final completed = await api.completeUpload(uploadId);
      if (completed != null) {
        LiveCloudStore.instance.recordUploadedMedia(completed);
        onCompletedMediaId?.call(completed.id);
      }
      onProgress?.call(1.0, 0);
      return true;
    } finally {
      api.close();
    }
  }

  Future<bool> uploadSingleAsset({
    required AssetEntity entity,
    required AppConfig config,
    String albumName = 'Camera',
  }) async {
    if (!config.isConfigured) return false;
    final file = await entity.file ?? await entity.originFile;
    if (file == null || !await file.exists()) return false;
    final size = await file.length();
    if (size <= 0) return false;

    final modKey =
        '${entity.modifiedDateSecond ?? entity.modifiedDateTime.millisecondsSinceEpoch ~/ 1000}';
    final hash = await computeFileSha256(file);
    final name = entity.title ?? file.uri.pathSegments.last;

    final api = ApiClient(baseUrl: config.serverUrl, token: config.deviceToken);
    try {
      final uploadedMedia = await _uploadSingle(
        api: api,
        item: _CandidateAsset(
          entity: entity,
          albumName: albumName,
          file: file,
          fileSize: size,
          sha256: hash,
          modifiedKey: '$modKey|$size|$hash',
        ),
        fileName: name,
        deviceName: config.deviceName,
        onFileProgress: (_, _) {},
      );
      if (uploadedMedia != null) {
        LiveCloudStore.instance.recordUploadedMedia(uploadedMedia);
      }
      final cache = await _store.loadSyncedCache();
      cache[entity.id] = '$modKey|$size|$hash';
      await _store.saveSyncedCache(cache);
      return true;
    } finally {
      api.close();
    }
  }

  String _shortNow() {
    final n = DateTime.now();
    String two(int v) => v.toString().padLeft(2, '0');
    return '${two(n.day)}/${two(n.month)} ${two(n.hour)}:${two(n.minute)}';
  }
}

String _computeSha256FileSync(String path) {
  final output = _DigestSink();
  final input = sha256.startChunkedConversion(output);
  final raf = File(path).openSync(mode: FileMode.read);
  try {
    final buffer = Uint8List(256 * 1024);
    while (true) {
      final read = raf.readIntoSync(buffer);
      if (read <= 0) break;
      input.add(read == buffer.length ? buffer : buffer.sublist(0, read));
    }
  } finally {
    raf.closeSync();
  }
  input.close();
  return output.value.toString().toLowerCase();
}

class _DigestSink implements Sink<Digest> {
  late Digest value;

  @override
  void add(Digest data) {
    value = data;
  }

  @override
  void close() {}
}
