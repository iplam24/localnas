import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:photo_manager/photo_manager.dart';

import '../models/app_config.dart';
import '../services/config_store.dart';
import '../theme/app_theme.dart';

class _AlbumMetaCache {
  final int count;
  final Uint8List? preview;

  const _AlbumMetaCache({required this.count, this.preview});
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
  List<AssetPathEntity> _albums = [];
  final Map<String, _AlbumMetaCache> _metaCache = {};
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
      _metaCache.clear();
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

      // Return album entities immediately; each grid tile lazily loads its own count & preview thumbnail!
      final paths = await PhotoManager.getAssetPathList(
        type: RequestType.common,
        hasAll: false,
      );
      if (mounted) {
        setState(() {
          _albums = paths;
          _loading = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _loading = false;
          _error = 'Lỗi tải album: $e';
        });
      }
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
        .where((e) => e.name.toLowerCase() == 'camera')
        .map((e) => e.id)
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
                            final path = _albums[i];
                            final selected = _selectedIds.contains(path.id);
                            return _AlbumGridTile(
                              key: ValueKey(path.id),
                              entity: path,
                              selected: selected,
                              cached: _metaCache[path.id],
                              onLoaded: (meta) => _metaCache[path.id] = meta,
                              onTap: () => _toggleAlbum(path.id),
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

class _AlbumGridTile extends StatefulWidget {
  final AssetPathEntity entity;
  final bool selected;
  final _AlbumMetaCache? cached;
  final ValueChanged<_AlbumMetaCache> onLoaded;
  final VoidCallback onTap;

  const _AlbumGridTile({
    super.key,
    required this.entity,
    required this.selected,
    required this.cached,
    required this.onLoaded,
    required this.onTap,
  });

  @override
  State<_AlbumGridTile> createState() => _AlbumGridTileState();
}

class _AlbumGridTileState extends State<_AlbumGridTile> {
  _AlbumMetaCache? _meta;

  @override
  void initState() {
    super.initState();
    _meta = widget.cached;
    if (_meta == null) {
      _loadMeta();
    }
  }

  Future<void> _loadMeta() async {
    try {
      final count = await widget.entity.assetCountAsync;
      Uint8List? thumb;
      if (count > 0) {
        final recent = await widget.entity.getAssetListRange(start: 0, end: 1);
        if (recent.isNotEmpty) {
          thumb = await recent.first.thumbnailDataWithSize(
            const ThumbnailSize.square(220),
            quality: 70,
          );
        }
      }
      final res = _AlbumMetaCache(count: count, preview: thumb);
      widget.onLoaded(res);
      if (mounted) {
        setState(() => _meta = res);
      }
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    final preview = _meta?.preview;
    final count = _meta?.count;

    return GestureDetector(
      onTap: widget.onTap,
      child: Container(
        decoration: BoxDecoration(
          color: AppTheme.surface,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(
            color: widget.selected
                ? AppTheme.cyan
                : Colors.white.withValues(alpha: 0.08),
            width: widget.selected ? 2.5 : 1,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: Stack(
          fit: StackFit.expand,
          children: [
            if (preview != null)
              Image.memory(
                preview,
                fit: BoxFit.cover,
                gaplessPlayback: true,
              )
            else
              Container(
                color: AppTheme.surface2,
                child: const Icon(
                  Icons.photo_library_outlined,
                  size: 40,
                  color: Colors.white38,
                ),
              ),
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: Container(
                padding: const EdgeInsets.fromLTRB(12, 24, 12, 10),
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    colors: [
                      Colors.transparent,
                      Colors.black.withValues(alpha: 0.85),
                    ],
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      widget.entity.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    Text(
                      count != null ? '$count mục' : 'Đang đếm...',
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
                  color: Colors.black.withValues(alpha: 0.55),
                  shape: BoxShape.circle,
                ),
                child: Icon(
                  widget.selected
                      ? Icons.check_circle
                      : Icons.radio_button_unchecked,
                  color: widget.selected ? AppTheme.cyan : Colors.white70,
                  size: 22,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
