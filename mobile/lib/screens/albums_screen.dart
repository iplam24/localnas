import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:photo_manager/photo_manager.dart';

import '../models/app_config.dart';
import '../services/config_store.dart';
import '../theme/app_theme.dart';

class _AlbumItem {
  final AssetPathEntity entity;
  final int count;
  final Uint8List? preview;

  _AlbumItem({required this.entity, required this.count, this.preview});
}

class AlbumsScreen extends StatefulWidget {
  final AppConfig config;
  final ValueChanged<AppConfig> onConfigUpdated;

  const AlbumsScreen({
    super.key,
    required this.config,
    required this.onConfigUpdated,
  });

  @override
  State<AlbumsScreen> createState() => _AlbumsScreenState();
}

class _AlbumsScreenState extends State<AlbumsScreen> {
  final ConfigStore _store = ConfigStore();
  bool _loading = true;
  String? _error;
  List<_AlbumItem> _albums = [];
  late Set<String> _selectedIds;

  @override
  void initState() {
    super.initState();
    _selectedIds = widget.config.selectedAlbumIds.toSet();
    _loadAlbums();
  }

  @override
  void didUpdateWidget(covariant AlbumsScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.config.selectedAlbumIds != widget.config.selectedAlbumIds) {
      _selectedIds = widget.config.selectedAlbumIds.toSet();
    }
  }

  Future<void> _loadAlbums() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final perm = await PhotoManager.requestPermissionExtend();
      if (!perm.hasAccess) {
        setState(() {
          _loading = false;
          _error = 'Ứng dụng chưa có quyền truy cập Ảnh & Video.';
        });
        return;
      }

      final paths = await PhotoManager.getAssetPathList(
        type: RequestType.common,
        hasAll: false,
      );
      final items = <_AlbumItem>[];
      for (final p in paths) {
        final count = await p.assetCountAsync;
        if (count == 0) continue;
        Uint8List? thumb;
        final recent = await p.getAssetListRange(start: 0, end: 1);
        if (recent.isNotEmpty) {
          thumb = await recent.first.thumbnailDataWithSize(
            const ThumbnailSize(280, 280),
            quality: 75,
          );
        }
        items.add(_AlbumItem(entity: p, count: count, preview: thumb));
      }
      setState(() {
        _albums = items;
        _loading = false;
      });
    } catch (e) {
      setState(() {
        _loading = false;
        _error = 'Lỗi tải album: $e';
      });
    }
  }

  Future<void> _toggleAlbum(String id) async {
    setState(() {
      if (_selectedIds.contains(id)) {
        _selectedIds.remove(id);
      } else {
        _selectedIds.add(id);
      }
    });
    final updated =
        widget.config.copyWith(selectedAlbumIds: _selectedIds.toList());
    await _store.saveConfig(updated);
    widget.onConfigUpdated(updated);
  }

  Future<void> _selectCameraOnly() async {
    final camera = _albums
        .where((e) => e.entity.name.toLowerCase() == 'camera')
        .map((e) => e.entity.id)
        .toSet();
    setState(() => _selectedIds = camera);
    final updated =
        widget.config.copyWith(selectedAlbumIds: _selectedIds.toList());
    await _store.saveConfig(updated);
    widget.onConfigUpdated(updated);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Album sao lưu',
            style: TextStyle(fontWeight: FontWeight.w700)),
        actions: [
          TextButton(
            onPressed: _selectCameraOnly,
            child: const Text('Chỉ Camera'),
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(_error!, textAlign: TextAlign.center),
                        const SizedBox(height: 12),
                        FilledButton(
                          onPressed: _loadAlbums,
                          child: const Text('Cấp quyền & Thử lại'),
                        ),
                      ],
                    ),
                  ),
                )
              : Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
                      child: Row(
                        children: [
                          Icon(Icons.info_outline,
                              size: 16, color: AppTheme.cyan),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              _selectedIds.isEmpty
                                  ? 'Chưa tích chọn album nào (mặc định sẽ sao lưu album Camera).'
                                  : 'Đang chọn ${_selectedIds.length} album để tự động đẩy lên PC.',
                              style: const TextStyle(
                                  fontSize: 12, color: Colors.white70),
                            ),
                          ),
                        ],
                      ),
                    ),
                    Expanded(
                      child: RefreshIndicator(
                        onRefresh: _loadAlbums,
                        child: GridView.builder(
                          padding: const EdgeInsets.fromLTRB(14, 0, 14, 24),
                          gridDelegate:
                              const SliverGridDelegateWithFixedCrossAxisCount(
                            crossAxisCount: 2,
                            mainAxisSpacing: 12,
                            crossAxisSpacing: 12,
                            childAspectRatio: 0.92,
                          ),
                          itemCount: _albums.length,
                          itemBuilder: (ctx, i) {
                            final item = _albums[i];
                            final selected =
                                _selectedIds.contains(item.entity.id);
                            return GestureDetector(
                              onTap: () => _toggleAlbum(item.entity.id),
                              child: Container(
                                decoration: BoxDecoration(
                                  color: AppTheme.surface,
                                  borderRadius: BorderRadius.circular(18),
                                  border: Border.all(
                                    color: selected
                                        ? AppTheme.cyan
                                        : Colors.white.withValues(alpha: 0.08),
                                    width: selected ? 2.5 : 1,
                                  ),
                                ),
                                clipBehavior: Clip.antiAlias,
                                child: Stack(
                                  fit: StackFit.expand,
                                  children: [
                                    if (item.preview != null)
                                      Image.memory(
                                        item.preview!,
                                        fit: BoxFit.cover,
                                      )
                                    else
                                      Container(
                                        color: AppTheme.surface2,
                                        child: const Icon(
                                            Icons.photo_library_outlined,
                                            size: 40),
                                      ),
                                    Positioned(
                                      left: 0,
                                      right: 0,
                                      bottom: 0,
                                      child: Container(
                                        padding: const EdgeInsets.fromLTRB(
                                            12, 24, 12, 10),
                                        decoration: BoxDecoration(
                                          gradient: LinearGradient(
                                            colors: [
                                              Colors.transparent,
                                              Colors.black
                                                  .withValues(alpha: 0.85),
                                            ],
                                            begin: Alignment.topCenter,
                                            end: Alignment.bottomCenter,
                                          ),
                                        ),
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            Text(
                                              item.entity.name,
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: const TextStyle(
                                                color: Colors.white,
                                                fontWeight: FontWeight.w700,
                                              ),
                                            ),
                                            Text(
                                              '${item.count} mục',
                                              style: const TextStyle(
                                                color: Colors.white70,
                                                fontSize: 12,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                    Positioned(
                                      top: 10,
                                      right: 10,
                                      child: Container(
                                        padding: const EdgeInsets.all(2),
                                        decoration: BoxDecoration(
                                          color: Colors.black
                                              .withValues(alpha: 0.55),
                                          shape: BoxShape.circle,
                                        ),
                                        child: Icon(
                                          selected
                                              ? Icons.check_circle
                                              : Icons.radio_button_unchecked,
                                          color: selected
                                              ? AppTheme.cyan
                                              : Colors.white70,
                                          size: 22,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            );
                          },
                        ),
                      ),
                    ),
                  ],
                ),
    );
  }
}
