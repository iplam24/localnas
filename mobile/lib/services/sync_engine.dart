import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:photo_manager/photo_manager.dart';

import '../models/app_config.dart';
import 'api_client.dart';
import 'config_store.dart';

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

    emit(const SyncProgress(isRunning: true, statusText: 'Đang kiểm tra kết nối server...'));

    final api = ApiClient(baseUrl: config.serverUrl, token: config.deviceToken);
    try {
      final stats = await api.getStats();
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

      emit(const SyncProgress(isRunning: true, statusText: 'Đang quét thư viện trên máy...'));

      final allAlbums = await PhotoManager.getAssetPathList(
        type: RequestType.common,
        hasAll: true,
      );

      List<AssetPathEntity> targetAlbums;
      if (config.selectedAlbumIds.isNotEmpty) {
        final selectedSet = config.selectedAlbumIds.toSet();
        targetAlbums = allAlbums.where((a) => selectedSet.contains(a.id)).toList();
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

      final cache = await _store.loadSyncedCache();
      final pendingCheck = <_CandidateAsset>[];
      final seenAssetIds = <String>{};
      int skipped = 0;

      for (final album in targetAlbums) {
        if (_cancelRequested) break;
        final totalCount = await album.assetCountAsync;
        const pageSize = 100;
        for (int page = 0; page * pageSize < totalCount; page++) {
          if (_cancelRequested) break;
          final assets = await album.getAssetListPaged(page: page, size: pageSize);
          if (assets.isEmpty) break;

          for (final asset in assets) {
            if (_cancelRequested) break;
            if (!seenAssetIds.add(asset.id)) continue;

            final modKey =
                '${asset.modifiedDateSecond ?? asset.modifiedDateTime.millisecondsSinceEpoch ~/ 1000}';
            final cached = cache[asset.id];
            if (cached != null && cached.startsWith('$modKey|')) {
              skipped++;
              continue;
            }

            final file = await asset.originFile ?? await asset.file;
            if (file == null || !await file.exists()) {
              continue;
            }
            final size = await file.length();
            if (size <= 0) continue;

            emit(SyncProgress(
              isRunning: true,
              skippedFiles: skipped,
              currentFileName: asset.title ?? file.uri.pathSegments.last,
              statusText: 'Đang kiểm tra mã băm file mới...',
            ));

            final hash = await _computeSha256(file);
            pendingCheck.add(_CandidateAsset(
              entity: asset,
              albumName: album.isAll ? 'Camera' : album.name,
              file: file,
              fileSize: size,
              sha256: hash,
              modifiedKey: '$modKey|$size|$hash',
            ));
          }
        }
      }

      if (_cancelRequested) {
        const msg = 'Đã dừng đồng bộ theo yêu cầu.';
        emit(SyncProgress(isRunning: false, skippedFiles: skipped, statusText: msg));
        return SyncSummary(uploaded: 0, skipped: skipped, failed: 0, message: msg);
      }

      if (pendingCheck.isEmpty) {
        await _store.saveLastSyncAt(DateTime.now());
        final msg = 'Tất cả đã đồng bộ ($skipped file đã có).';
        await _store.appendLog('${_shortNow()} • $msg');
        emit(SyncProgress(isRunning: false, skippedFiles: skipped, statusText: msg));
        return SyncSummary(uploaded: 0, skipped: skipped, failed: 0, message: msg);
      }

      // Batch check against server
      final existingHashes = <String>{};
      for (int i = 0; i < pendingCheck.length; i += 50) {
        final batch = pendingCheck
            .sublist(i, i + 50 > pendingCheck.length ? pendingCheck.length : i + 50)
            .map((e) => e.sha256)
            .toList();
        existingHashes.addAll(await api.checkHashes(batch));
      }

      final toUpload = <_CandidateAsset>[];
      bool cacheDirty = false;
      for (final item in pendingCheck) {
        if (existingHashes.contains(item.sha256)) {
          cache[item.entity.id] = item.modifiedKey;
          cacheDirty = true;
          skipped++;
        } else {
          toUpload.add(item);
        }
      }
      if (cacheDirty) {
        await _store.saveSyncedCache(cache);
      }

      if (toUpload.isEmpty) {
        await _store.saveLastSyncAt(DateTime.now());
        final msg = 'Không có file mới cần tải lên ($skipped đã trùng khớp).';
        await _store.appendLog('${_shortNow()} • $msg');
        emit(SyncProgress(isRunning: false, skippedFiles: skipped, statusText: msg));
        return SyncSummary(uploaded: 0, skipped: skipped, failed: 0, message: msg);
      }

      int uploaded = 0;
      int failed = 0;

      for (int i = 0; i < toUpload.length; i++) {
        if (_cancelRequested) break;
        final item = toUpload[i];
        final name = item.entity.title ?? item.file.uri.pathSegments.last;

        await _showProgressNotif(
          'UpAnh đang đồng bộ (${i + 1}/${toUpload.length})',
          name,
          progress: i,
          maxProgress: toUpload.length,
        );

        try {
          await _uploadSingle(
            api: api,
            item: item,
            fileName: name,
            deviceName: config.deviceName,
            onFileProgress: (pct, speed) {
              emit(SyncProgress(
                isRunning: true,
                totalFiles: toUpload.length,
                completedFiles: uploaded,
                skippedFiles: skipped,
                failedFiles: failed,
                currentFileName: name,
                currentFileProgress: pct,
                speedBytesPerSec: speed,
                statusText: 'Đang tải lên ${i + 1}/${toUpload.length}: $name',
              ));
            },
          );
          cache[item.entity.id] = item.modifiedKey;
          await _store.saveSyncedCache(cache);
          uploaded++;
        } catch (e) {
          failed++;
          await _store.appendLog('${_shortNow()} • Lỗi $name: $e');
        }
      }

      await _store.saveLastSyncAt(DateTime.now());
      final summaryMsg = _cancelRequested
          ? 'Đã dừng: lên $uploaded, bỏ qua $skipped, lỗi $failed.'
          : 'Hoàn tất: lên $uploaded, bỏ qua $skipped, lỗi $failed.';
      await _store.appendLog('${_shortNow()} • $summaryMsg');

      await _showProgressNotif(
        'UpAnh đồng bộ xong',
        summaryMsg,
        ongoing: false,
      );

      emit(SyncProgress(
        isRunning: false,
        totalFiles: toUpload.length,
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
      api.close();
    }
  }

  Future<void> _uploadSingle({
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
      return;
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

    await api.completeUpload(uploadId, thumbBytes: videoThumb);
    onFileProgress(1.0, 0);
  }

  Future<String> computeFileSha256(File file) => _computeSha256(file);

  Future<bool> uploadArbitraryFile({
    required File file,
    required String fileName,
    required AppConfig config,
    String albumName = 'Files',
    void Function(double pct, double speedBytesPerSec)? onProgress,
  }) async {
    if (!config.isConfigured || !await file.exists()) return false;
    final fileSize = await file.length();
    if (fileSize <= 0) return false;

    final hash = await _computeSha256(file);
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

      await api.completeUpload(uploadId);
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
    final file = await entity.originFile ?? await entity.file;
    if (file == null || !await file.exists()) return false;
    final size = await file.length();
    if (size <= 0) return false;

    final modKey =
        '${entity.modifiedDateSecond ?? entity.modifiedDateTime.millisecondsSinceEpoch ~/ 1000}';
    final hash = await _computeSha256(file);
    final name = entity.title ?? file.uri.pathSegments.last;

    final api = ApiClient(baseUrl: config.serverUrl, token: config.deviceToken);
    try {
      await _uploadSingle(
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
      final cache = await _store.loadSyncedCache();
      cache[entity.id] = '$modKey|$size|$hash';
      await _store.saveSyncedCache(cache);
      return true;
    } finally {
      api.close();
    }
  }

  Future<String> _computeSha256(File file) async {
    final output = _DigestSink();
    final input = sha256.startChunkedConversion(output);
    final stream = file.openRead();
    await for (final chunk in stream) {
      input.add(chunk);
    }
    input.close();
    return output.value.toString().toLowerCase();
  }

  String _shortNow() {
    final n = DateTime.now();
    String two(int v) => v.toString().padLeft(2, '0');
    return '${two(n.day)}/${two(n.month)} ${two(n.hour)}:${two(n.minute)}';
  }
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
