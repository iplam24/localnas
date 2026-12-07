import 'dart:async';

import 'package:flutter/foundation.dart';

import '../models/media_item.dart';
import 'api_client.dart';

class LiveCloudStore extends ChangeNotifier {
  LiveCloudStore._();

  static final LiveCloudStore instance = LiveCloudStore._();

  ServerStats? _stats;
  String? _statsError;

  final Set<int> _recordedUploadIds = <int>{};
  final List<int> _recordedOrder = <int>[];

  final StreamController<MediaItemModel> _uploadedController =
      StreamController<MediaItemModel>.broadcast();
  final StreamController<Set<int>> _deletedController =
      StreamController<Set<int>>.broadcast();

  ServerStats? get stats => _stats;
  String? get statsError => _statsError;
  Stream<MediaItemModel> get onMediaUploaded => _uploadedController.stream;
  Stream<Set<int>> get onMediaDeleted => _deletedController.stream;

  void setStats(ServerStats stats) {
    _stats = stats;
    _statsError = null;
    notifyListeners();
  }

  void setError(String? err) {
    _stats = null;
    _statsError = err;
    notifyListeners();
  }

  void recordUploadedMedia(MediaItemModel media) {
    if (_recordedUploadIds.contains(media.id)) {
      return;
    }
    _recordedUploadIds.add(media.id);
    _recordedOrder.add(media.id);
    if (_recordedOrder.length > 500) {
      final oldest = _recordedOrder.removeAt(0);
      _recordedUploadIds.remove(oldest);
    }

    final s = _stats;
    if (s != null) {
      final nextPhotos = s.totalPhotos + (media.isImage ? 1 : 0);
      final nextVideos = s.totalVideos + (media.isVideo ? 1 : 0);
      final nextFiles = s.totalFiles + (media.isFile ? 1 : 0);
      final nextTotalBytes = s.totalBytes + media.fileSize;
      final nextFreeBytes =
          (s.driveFreeBytes - media.fileSize).clamp(0, 1 << 62);

      _stats = s.copyWith(
        totalPhotos: nextPhotos,
        totalVideos: nextVideos,
        totalFiles: nextFiles,
        totalBytes: nextTotalBytes,
        driveFreeBytes: nextFreeBytes,
      );
    }

    _uploadedController.add(media);
    notifyListeners();
  }

  void recordBatchDelete(
    List<MediaItemModel> items, {
    required bool permanent,
  }) {
    if (items.isEmpty) return;

    final ids = items.map((e) => e.id).toSet();
    final s = _stats;
    if (s != null) {
      int rmPhotos = 0;
      int rmVideos = 0;
      int rmFiles = 0;
      int rmBytes = 0;
      int fromTrashCount = 0;
      int fromTrashBytes = 0;

      for (final item in items) {
        if (item.deletedAt != null) {
          fromTrashCount++;
          fromTrashBytes += item.fileSize;
        } else {
          if (item.isVideo) {
            rmVideos++;
          } else if (item.isFile) {
            rmFiles++;
          } else {
            rmPhotos++;
          }
          rmBytes += item.fileSize;
        }
      }

      if (permanent) {
        _stats = s.copyWith(
          totalPhotos: (s.totalPhotos - rmPhotos).clamp(0, 1 << 60),
          totalVideos: (s.totalVideos - rmVideos).clamp(0, 1 << 60),
          totalFiles: (s.totalFiles - rmFiles).clamp(0, 1 << 60),
          totalBytes: (s.totalBytes - rmBytes).clamp(0, 1 << 62),
          trashCount: (s.trashCount - fromTrashCount).clamp(0, 1 << 60),
          trashBytes: (s.trashBytes - fromTrashBytes).clamp(0, 1 << 62),
          driveFreeBytes: s.driveFreeBytes + rmBytes + fromTrashBytes,
        );
      } else {
        _stats = s.copyWith(
          totalPhotos: (s.totalPhotos - rmPhotos).clamp(0, 1 << 60),
          totalVideos: (s.totalVideos - rmVideos).clamp(0, 1 << 60),
          totalFiles: (s.totalFiles - rmFiles).clamp(0, 1 << 60),
          totalBytes: (s.totalBytes - rmBytes).clamp(0, 1 << 62),
          trashCount: s.trashCount + rmPhotos + rmVideos + rmFiles,
          trashBytes: s.trashBytes + rmBytes,
        );
      }
    }

    _deletedController.add(ids);
    notifyListeners();
  }

  void recordBatchRestore(List<MediaItemModel> items) {
    if (items.isEmpty) return;
    final s = _stats;
    if (s != null) {
      int addPhotos = 0;
      int addVideos = 0;
      int addFiles = 0;
      int addBytes = 0;

      for (final item in items) {
        if (item.isVideo) {
          addVideos++;
        } else if (item.isFile) {
          addFiles++;
        } else {
          addPhotos++;
        }
        addBytes += item.fileSize;
      }

      _stats = s.copyWith(
        totalPhotos: s.totalPhotos + addPhotos,
        totalVideos: s.totalVideos + addVideos,
        totalFiles: s.totalFiles + addFiles,
        totalBytes: s.totalBytes + addBytes,
        trashCount: (s.trashCount - items.length).clamp(0, 1 << 60),
        trashBytes: (s.trashBytes - addBytes).clamp(0, 1 << 62),
      );
      notifyListeners();
    }
  }

  void recordEmptyTrash(int deletedCount, int freedBytes) {
    final s = _stats;
    if (s != null) {
      final deltaFree = freedBytes > 0 ? freedBytes : s.trashBytes;
      _stats = s.copyWith(
        trashCount: 0,
        trashBytes: 0,
        driveFreeBytes: s.driveFreeBytes + deltaFree,
      );
      notifyListeners();
    }
  }
}
