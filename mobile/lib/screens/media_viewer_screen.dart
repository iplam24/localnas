import 'dart:io';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:path_provider/path_provider.dart';
import 'package:photo_manager/photo_manager.dart';
import 'package:share_plus/share_plus.dart';
import 'package:video_player/video_player.dart';

import '../models/app_config.dart';
import '../models/media_item.dart';
import '../services/api_client.dart';
import '../services/live_cloud_store.dart';
import '../theme/app_theme.dart';
import '../widgets/folder_picker_sheet.dart';
import '../widgets/share_sheet.dart';
import '../widgets/zoomable_image.dart';

class MediaViewerScreen extends StatefulWidget {
  final AppConfig config;
  final List<MediaItemModel> items;
  final int initialIndex;
  final bool isTrashMode;

  const MediaViewerScreen({
    super.key,
    required this.config,
    required this.items,
    required this.initialIndex,
    this.isTrashMode = false,
  });

  @override
  State<MediaViewerScreen> createState() => _MediaViewerScreenState();
}

class _MediaViewerScreenState extends State<MediaViewerScreen> {
  late final PageController _pageCtrl;
  late final ApiClient _api;
  late List<MediaItemModel> _items;
  late int _currentIndex;
  bool _showOverlay = true;
  bool _busy = false;
  bool _changed = false;
  bool _isCurrentZoomed = false;
  double _dismissProgress = 0.0;

  @override
  void initState() {
    super.initState();
    _items = List.of(widget.items);
    _currentIndex = widget.initialIndex.clamp(0, _items.length - 1);
    _pageCtrl = PageController(initialPage: _currentIndex);
    _api = ApiClient(
      baseUrl: widget.config.serverUrl,
      token: widget.config.deviceToken,
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _precacheAround(_currentIndex);
    });
  }

  void _precacheAround(int index) {
    if (!mounted) return;
    for (final i in [index - 1, index + 1]) {
      if (i >= 0 && i < _items.length) {
        final item = _items[i];
        if (item.isImage) {
          precacheImage(
            CachedNetworkImageProvider(
              _api.fileUrl(item.id),
              headers: _api.authHeaders,
            ),
            context,
          );
        }
      }
    }
  }

  @override
  void dispose() {
    _pageCtrl.dispose();
    _api.close();
    super.dispose();
  }

  MediaItemModel get _current => _items[_currentIndex];

  Future<void> _toggleFavorite() async {
    final item = _current;
    final nextFav = !item.isFavorite;
    setState(() {
      _items[_currentIndex] = item.copyWith(isFavorite: nextFav);
      _changed = true;
    });
    final ok = await _api.setFavorite(item.id, nextFav);
    if (!ok && mounted) {
      setState(() => _items[_currentIndex] = item);
    }
  }

  Future<void> _saveToPhone() async {
    if (_busy) return;
    setState(() => _busy = true);
    File? tmp;
    bool keepTmp = false;
    try {
      final item = _current;
      tmp = await _api.downloadToTempFile(item.id, item.fileName);
      if (item.isFile) {
        String? savedPath;
        try {
          final dlDir = Directory('/storage/emulated/0/Download');
          if (await dlDir.exists()) {
            final dest = File('${dlDir.path}/${item.fileName}');
            await tmp.copy(dest.path);
            savedPath = dest.path;
          }
        } catch (_) {}
        if (savedPath == null) {
          final extDir = await getExternalStorageDirectory();
          if (extDir != null) {
            final dest = File('${extDir.path}/${item.fileName}');
            await tmp.copy(dest.path);
            savedPath = dest.path;
          }
        }
        if (savedPath != null && mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Đã lưu file tại: $savedPath')),
          );
        } else {
          keepTmp = true;
          await SharePlus.instance.share(
            ShareParams(files: [XFile(tmp.path)], text: item.fileName),
          );
        }
      } else if (item.isVideo) {
        await PhotoManager.editor.saveVideo(tmp, title: item.fileName);
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Đã lưu "${item.fileName}" vào máy.')),
          );
        }
      } else {
        await PhotoManager.editor.saveImageWithPath(
          tmp.path,
          title: item.fileName,
        );
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Đã lưu "${item.fileName}" vào máy.')),
          );
        }
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Lỗi tải về: $e')),
        );
      }
    } finally {
      if (!keepTmp && tmp != null && await tmp.exists()) {
        await tmp.delete();
      }
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _shareCurrent() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final item = _current;
      final tmp = await _api.downloadToTempFile(item.id, item.fileName);
      await SharePlus.instance.share(
        ShareParams(files: [XFile(tmp.path)], text: item.fileName),
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Lỗi chia sẻ: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _restoreCurrent() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final id = _current.id;
      final restoredItem = _current;
      await _api.batchRestore([id]);
      LiveCloudStore.instance.recordBatchRestore([restoredItem]);
      _changed = true;
      _removeCurrentFromList('Đã khôi phục khỏi thùng rác.');
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Lỗi khôi phục: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _deleteCurrent() async {
    final item = _current;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(widget.isTrashMode ? 'Xóa vĩnh viễn?' : 'Chuyển vào thùng rác?'),
        content: Text(
          widget.isTrashMode
              ? 'Xóa vĩnh viễn "${item.fileName}" khỏi ổ cứng PC? Hành động này không thể hoàn tác.'
              : 'Chuyển "${item.fileName}" vào Thùng rác trên ổ cứng PC?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Hủy'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppTheme.danger),
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(widget.isTrashMode ? 'Xóa hẳn' : 'Xóa'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    setState(() => _busy = true);
    try {
      await _api.deleteMedia(item.id, permanent: widget.isTrashMode);
      LiveCloudStore.instance
          .recordBatchDelete([item], permanent: widget.isTrashMode);
      _changed = true;
      _removeCurrentFromList(
        widget.isTrashMode ? 'Đã xóa vĩnh viễn.' : 'Đã chuyển vào thùng rác.',
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Lỗi xóa: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _removeCurrentFromList(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
    if (_items.length <= 1) {
      Navigator.of(context).pop(true);
      return;
    }
    setState(() {
      _items.removeAt(_currentIndex);
      if (_currentIndex >= _items.length) {
        _currentIndex = _items.length - 1;
      }
    });
  }

  void _showInfoSheet() {
    final item = _current;
    final dt = DateTime.tryParse(item.takenAt)?.toLocal();
    final dateStr = dt != null
        ? DateFormat('dd/MM/yyyy HH:mm:ss').format(dt)
        : item.takenAt;
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: AppTheme.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => Padding(
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Thông tin chi tiết',
                style: Theme.of(ctx).textTheme.titleMedium),
            const SizedBox(height: 12),
            _infoRow('Tên file', item.fileName),
            _infoRow('Ngày chụp', dateStr),
            _infoRow('Dung lượng', _formatBytes(item.fileSize)),
            if (item.width != null && item.height != null)
              _infoRow('Kích thước', '${item.width} × ${item.height}'),
            if (item.albumName != null && item.albumName!.isNotEmpty)
              _infoRow('Album', item.albumName!),
            if (item.deviceName != null && item.deviceName!.isNotEmpty)
              _infoRow('Thiết bị', item.deviceName!),
            _infoRow('Lưu trên PC', item.relativePath),
          ],
        ),
      ),
    );
  }

  Widget _infoRow(String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 100,
            child: Text(label, style: const TextStyle(color: Colors.grey)),
          ),
          Expanded(child: Text(value)),
        ],
      ),
    );
  }

  String _formatBytes(int bytes) {
    if (bytes <= 0) return '0 B';
    const units = ['B', 'KB', 'MB', 'GB'];
    var v = bytes.toDouble();
    int i = 0;
    while (v >= 1024 && i < units.length - 1) {
      v /= 1024;
      i++;
    }
    return '${v.toStringAsFixed(i >= 2 ? 2 : 0)} ${units[i]}';
  }

  @override
  Widget build(BuildContext context) {
    final bgAlpha = (1.0 - _dismissProgress * 0.78).clamp(0.15, 1.0);

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) Navigator.of(context).pop(_changed);
      },
      child: Scaffold(
        backgroundColor: Colors.black.withValues(alpha: bgAlpha),
        body: Stack(
          children: [
            PageView.builder(
              controller: _pageCtrl,
              physics: _isCurrentZoomed
                  ? const NeverScrollableScrollPhysics()
                  : const BouncingScrollPhysics(),
              itemCount: _items.length,
              onPageChanged: (i) {
                setState(() {
                  _currentIndex = i;
                  _isCurrentZoomed = false;
                  _dismissProgress = 0.0;
                });
                _precacheAround(i);
              },
              itemBuilder: (ctx, i) {
                final item = _items[i];
                if (item.isFile) {
                  return GestureDetector(
                    onTap: () => setState(() => _showOverlay = !_showOverlay),
                    child: Center(
                      child: Container(
                        margin: const EdgeInsets.all(28),
                        padding: const EdgeInsets.all(26),
                        decoration: BoxDecoration(
                          color: AppTheme.surface,
                          borderRadius: BorderRadius.circular(24),
                          border: Border.all(
                            color: Colors.white.withValues(alpha: 0.12),
                          ),
                        ),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 18, vertical: 10),
                              decoration: BoxDecoration(
                                gradient: AppTheme.brandGradient,
                                borderRadius: BorderRadius.circular(14),
                              ),
                              child: Text(
                                item.extensionLabel,
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 22,
                                  fontWeight: FontWeight.w900,
                                ),
                              ),
                            ),
                            const SizedBox(height: 16),
                            Text(
                              item.fileName,
                              textAlign: TextAlign.center,
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 17,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            const SizedBox(height: 6),
                            Text(
                              '${_formatBytes(item.fileSize)} • ${item.mimeType}',
                              textAlign: TextAlign.center,
                              style: const TextStyle(
                                  color: Colors.white60, fontSize: 13),
                            ),
                            const SizedBox(height: 18),
                            FilledButton.icon(
                              onPressed: _busy ? null : _saveToPhone,
                              icon: const Icon(Icons.download_rounded),
                              label: const Text('Lưu file về máy'),
                            ),
                          ],
                        ),
                      ),
                    ),
                  );
                }

                if (item.isVideo) {
                  return GestureDetector(
                    onTap: () => setState(() => _showOverlay = !_showOverlay),
                    child: _CloudVideoPlayer(
                      url: _api.fileUrl(item.id),
                      headers: _api.authHeaders,
                    ),
                  );
                }

                return ZoomableImageWidget(
                  onSingleTap: () => setState(() => _showOverlay = !_showOverlay),
                  onZoomChanged: (zoomed) {
                    if (i == _currentIndex && zoomed != _isCurrentZoomed) {
                      setState(() => _isCurrentZoomed = zoomed);
                    }
                  },
                  onDismiss: () => Navigator.of(context).pop(_changed),
                  onDismissProgress: (p) {
                    if (i == _currentIndex) {
                      setState(() => _dismissProgress = p);
                    }
                  },
                  child: Center(
                    child: CachedNetworkImage(
                      imageUrl: _api.fileUrl(item.id),
                      httpHeaders: _api.authHeaders,
                      fit: BoxFit.contain,
                      placeholder: (_, _) => item.thumbPath != null
                          ? CachedNetworkImage(
                              imageUrl: _api.thumbUrl(item.id),
                              httpHeaders: _api.authHeaders,
                              fit: BoxFit.contain,
                            )
                          : const CircularProgressIndicator(),
                      errorWidget: (_, _, _) => const Icon(
                        Icons.broken_image,
                        color: Colors.white54,
                        size: 48,
                      ),
                    ),
                  ),
                );
              },
            ),

            // Top bar
            if (_showOverlay && _dismissProgress < 0.15)
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                child: Container(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      colors: [
                        Colors.black.withValues(alpha: 0.78),
                        Colors.transparent,
                      ],
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                    ),
                  ),
                  child: SafeArea(
                    bottom: false,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 8, vertical: 6),
                      child: Row(
                        children: [
                          IconButton(
                            onPressed: () =>
                                Navigator.of(context).pop(_changed),
                            icon: const Icon(Icons.arrow_back,
                                color: Colors.white),
                          ),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  _current.fileName,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                Text(
                                  '${_currentIndex + 1} / ${_items.length} • ${_formatBytes(_current.fileSize)}',
                                  style: const TextStyle(
                                    color: Colors.white70,
                                    fontSize: 12,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          if (!widget.isTrashMode)
                            IconButton(
                              tooltip: 'Gửi file gốc qua App khác',
                              onPressed: _busy ? null : _shareCurrent,
                              icon: const Icon(Icons.ios_share_rounded,
                                  color: Colors.white),
                            ),
                          IconButton(
                            onPressed: _showInfoSheet,
                            icon: const Icon(Icons.info_outline,
                                color: Colors.white),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),

            // Bottom Glass Action Bar
            if (_showOverlay && _dismissProgress < 0.15)
              Positioned(
                left: 16,
                right: 16,
                bottom: 18,
                child: SafeArea(
                  top: false,
                  child: Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                    decoration: BoxDecoration(
                      color: AppTheme.surface.withValues(alpha: 0.9),
                      borderRadius: BorderRadius.circular(24),
                      border: Border.all(
                        color: Colors.white.withValues(alpha: 0.12),
                      ),
                    ),
                    child: _busy
                        ? const Padding(
                            padding: EdgeInsets.all(10),
                            child: Center(
                              child: SizedBox(
                                width: 22,
                                height: 22,
                                child:
                                    CircularProgressIndicator(strokeWidth: 2),
                              ),
                            ),
                          )
                        : Row(
                            mainAxisAlignment: MainAxisAlignment.spaceAround,
                            children: widget.isTrashMode
                                ? [
                                    _ActionBtn(
                                      icon: Icons.restore_from_trash,
                                      label: 'Khôi phục',
                                      color: AppTheme.cyan,
                                      onTap: _restoreCurrent,
                                    ),
                                    _ActionBtn(
                                      icon: Icons.delete_forever,
                                      label: 'Xóa vĩnh viễn',
                                      color: AppTheme.danger,
                                      onTap: _deleteCurrent,
                                    ),
                                  ]
                                : [
                                    _ActionBtn(
                                      icon: _current.isFavorite
                                          ? Icons.favorite
                                          : Icons.favorite_border,
                                      label: 'Thích',
                                      color: _current.isFavorite
                                          ? Colors.pinkAccent
                                          : Colors.white,
                                      onTap: _toggleFavorite,
                                    ),
                                    _ActionBtn(
                                      icon: Icons.link_rounded,
                                      label: 'Tạo link',
                                      color: AppTheme.cyan,
                                      onTap: () => showShareLinkSheet(
                                        context: context,
                                        config: widget.config,
                                        targetType: 'media',
                                        targetId: _current.id,
                                        defaultTitle: _current.fileName,
                                      ),
                                    ),
                                    _ActionBtn(
                                      icon: Icons.create_new_folder_outlined,
                                      label: 'Thư mục',
                                      color: Colors.white,
                                      onTap: () => showFolderPickerSheet(
                                        context: context,
                                        config: widget.config,
                                        mediaIds: [_current.id],
                                      ),
                                    ),
                                    _ActionBtn(
                                      icon: Icons.download_rounded,
                                      label: 'Lưu máy',
                                      color: Colors.white,
                                      onTap: _saveToPhone,
                                    ),
                                    _ActionBtn(
                                      icon: Icons.delete_outline,
                                      label: 'Xóa',
                                      color: AppTheme.danger,
                                      onTap: _deleteCurrent,
                                    ),
                                  ],
                          ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _ActionBtn extends StatelessWidget {
  final IconData icon;
  final String label;
  final Color color;
  final VoidCallback onTap;

  const _ActionBtn({
    required this.icon,
    required this.label,
    required this.color,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, color: color, size: 22),
            const SizedBox(height: 2),
            Text(label, style: TextStyle(color: color, fontSize: 11)),
          ],
        ),
      ),
    );
  }
}

class _CloudVideoPlayer extends StatefulWidget {
  final String url;
  final Map<String, String> headers;

  const _CloudVideoPlayer({required this.url, required this.headers});

  @override
  State<_CloudVideoPlayer> createState() => _CloudVideoPlayerState();
}

class _CloudVideoPlayerState extends State<_CloudVideoPlayer> {
  late VideoPlayerController _controller;
  bool _ready = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _controller = VideoPlayerController.networkUrl(
      Uri.parse(widget.url),
      httpHeaders: widget.headers,
    );
    _controller.initialize().then((_) {
      if (!mounted) return;
      setState(() => _ready = true);
      _controller.play();
    }).catchError((Object e) {
      if (mounted) setState(() => _error = e.toString());
    });
    _controller.addListener(() {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  String _fmt(Duration d) {
    final m = d.inMinutes.remainder(60).toString().padLeft(2, '0');
    final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  @override
  Widget build(BuildContext context) {
    if (_error != null) {
      return Center(
        child: Text('Không phát được video: $_error',
            style: const TextStyle(color: Colors.white70)),
      );
    }
    if (!_ready) {
      return const Center(child: CircularProgressIndicator());
    }
    final dur = _controller.value.duration;
    final pos = _controller.value.position;

    return Stack(
      alignment: Alignment.center,
      children: [
        AspectRatio(
          aspectRatio: _controller.value.aspectRatio == 0
              ? 16 / 9
              : _controller.value.aspectRatio,
          child: VideoPlayer(_controller),
        ),
        GestureDetector(
          onTap: () {
            _controller.value.isPlaying
                ? _controller.pause()
                : _controller.play();
          },
          child: Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: Colors.black.withValues(alpha: 0.45),
              shape: BoxShape.circle,
            ),
            child: Icon(
              _controller.value.isPlaying ? Icons.pause : Icons.play_arrow,
              color: Colors.white,
              size: 40,
            ),
          ),
        ),
        Positioned(
          left: 16,
          right: 16,
          bottom: 96,
          child: Row(
            children: [
              Text(_fmt(pos),
                  style: const TextStyle(color: Colors.white, fontSize: 12)),
              Expanded(
                child: Slider(
                  value: pos.inMilliseconds
                      .clamp(0, dur.inMilliseconds > 0 ? dur.inMilliseconds : 1)
                      .toDouble(),
                  max: (dur.inMilliseconds > 0 ? dur.inMilliseconds : 1)
                      .toDouble(),
                  onChanged: (v) =>
                      _controller.seekTo(Duration(milliseconds: v.round())),
                ),
              ),
              Text(_fmt(dur),
                  style: const TextStyle(color: Colors.white, fontSize: 12)),
            ],
          ),
        ),
      ],
    );
  }
}
