import 'dart:async';
import 'dart:io';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:intl/intl.dart';
import 'package:path_provider/path_provider.dart';
import 'package:photo_manager/photo_manager.dart';
import 'package:share_plus/share_plus.dart';

import '../models/app_config.dart';
import '../models/media_item.dart';
import '../services/api_client.dart';
import '../services/live_cloud_store.dart';
import '../services/sync_engine.dart';
import '../theme/app_theme.dart';
import '../widgets/folder_picker_sheet.dart';
import '../widgets/share_sheet.dart';
import 'drive_screen.dart';
import 'media_viewer_screen.dart';

enum _GalleryFilter { all, image, video, file, favorite, trash }

class GalleryScreen extends StatefulWidget {
  final AppConfig config;
  final bool isActive;
  final VoidCallback onGoToSettings;

  const GalleryScreen({
    super.key,
    required this.config,
    this.isActive = true,
    required this.onGoToSettings,
  });

  @override
  State<GalleryScreen> createState() => _GalleryScreenState();
}

class _GalleryScreenState extends State<GalleryScreen> {
  final ScrollController _scrollCtrl = ScrollController();
  final TextEditingController _searchCtrl = TextEditingController();

  ApiClient? _api;
  _GalleryFilter _filter = _GalleryFilter.all;
  String? _selectedAlbum;
  String _searchQuery = '';
  bool _showSearch = false;

  List<MediaItemModel> _items = [];
  List<CloudAlbumCount> _albums = [];
  MemoriesResult? _memories;
  String? _nextCursor;
  bool _loading = false;
  bool _loadingMore = false;
  String? _error;

  bool _selectMode = false;
  final Set<int> _selectedIds = {};
  bool _batchBusy = false;

  bool _uploadingFiles = false;
  String _uploadStatus = '';
  double _uploadPct = 0;

  StreamSubscription<MediaItemModel>? _uploadSub;
  StreamSubscription<Set<int>>? _deleteSub;
  final List<MediaItemModel> _pendingRealtimeUploads = [];
  Timer? _realtimeFlushTimer;
  List<MapEntry<String, List<int>>> _cachedDayGroups = const [];

  @override
  void initState() {
    super.initState();
    _initApi();
    _scrollCtrl.addListener(_onScroll);
    _uploadSub = LiveCloudStore.instance.onMediaUploaded.listen(_onRealtimeMediaUploaded);
    _deleteSub = LiveCloudStore.instance.onMediaDeleted.listen(_onRealtimeMediaDeleted);
    _loadInitial();
  }

  @override
  void didUpdateWidget(covariant GalleryScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.config.serverUrl != widget.config.serverUrl ||
        oldWidget.config.deviceToken != widget.config.deviceToken) {
      _initApi();
      _loadInitial();
    } else if (widget.isActive &&
        !oldWidget.isActive &&
        _pendingRealtimeUploads.isNotEmpty) {
      _flushPendingRealtimeUploads();
    }
  }

  @override
  void dispose() {
    _realtimeFlushTimer?.cancel();
    _uploadSub?.cancel();
    _deleteSub?.cancel();
    _scrollCtrl.dispose();
    _searchCtrl.dispose();
    _api?.close();
    super.dispose();
  }

  void _rebuildDayGroups() {
    final groups = <String, List<int>>{};
    for (int i = 0; i < _items.length; i++) {
      final label = _formatDayLabel(
        _filter == _GalleryFilter.trash
            ? (_items[i].deletedAt ?? _items[i].takenAt)
            : _items[i].takenAt,
      );
      groups.putIfAbsent(label, () => []).add(i);
    }
    _cachedDayGroups = groups.entries.toList();
  }

  bool _matchesCurrentView(MediaItemModel media) {
    if (_filter == _GalleryFilter.trash || _filter == _GalleryFilter.favorite) {
      return false;
    }
    if (_filter == _GalleryFilter.image && !media.isImage) return false;
    if (_filter == _GalleryFilter.video && !media.isVideo) return false;
    if (_filter == _GalleryFilter.file && !media.isFile) return false;
    if (_selectedAlbum != null && media.albumName != _selectedAlbum) return false;
    if (_searchQuery.isNotEmpty &&
        !media.fileName.toLowerCase().contains(_searchQuery.toLowerCase())) {
      return false;
    }
    return true;
  }

  void _onRealtimeMediaUploaded(MediaItemModel media) {
    if (!mounted) return;
    if (!_matchesCurrentView(media)) return;
    if (_items.any((e) => e.id == media.id) ||
        _pendingRealtimeUploads.any((e) => e.id == media.id)) {
      return;
    }

    _pendingRealtimeUploads.add(media);
    if (!widget.isActive) return;
    _realtimeFlushTimer ??= Timer(
      const Duration(milliseconds: 650),
      _flushPendingRealtimeUploads,
    );
  }

  void _flushPendingRealtimeUploads() {
    _realtimeFlushTimer?.cancel();
    _realtimeFlushTimer = null;
    if (!mounted || _pendingRealtimeUploads.isEmpty) return;

    final batch = List<MediaItemModel>.from(_pendingRealtimeUploads);
    _pendingRealtimeUploads.clear();

    setState(() {
      bool addedAny = false;
      for (final media in batch) {
        if (!_matchesCurrentView(media)) continue;
        if (_items.any((e) => e.id == media.id)) continue;
        _items.insert(0, media);
        addedAny = true;
        if (media.albumName != null && media.albumName!.isNotEmpty) {
          final idx = _albums.indexWhere((a) => a.name == media.albumName);
          if (idx >= 0) {
            _albums[idx] = CloudAlbumCount(
              name: _albums[idx].name,
              count: _albums[idx].count + 1,
            );
          } else {
            _albums.add(CloudAlbumCount(name: media.albumName!, count: 1));
          }
        }
      }
      if (addedAny) {
        _rebuildDayGroups();
      }
    });
  }

  void _onRealtimeMediaDeleted(Set<int> ids) {
    if (!mounted || _filter == _GalleryFilter.trash) return;
    _pendingRealtimeUploads.removeWhere((e) => ids.contains(e.id));
    if (!_items.any((e) => ids.contains(e.id))) return;
    setState(() {
      _items.removeWhere((e) => ids.contains(e.id));
      _rebuildDayGroups();
    });
  }

  void _initApi() {
    _api?.close();
    if (widget.config.isConfigured) {
      _api = ApiClient(
        baseUrl: widget.config.serverUrl,
        token: widget.config.deviceToken,
      );
    } else {
      _api = null;
    }
  }

  void _onScroll() {
    if (_scrollCtrl.position.pixels >=
            _scrollCtrl.position.maxScrollExtent - 400 &&
        !_loadingMore &&
        _nextCursor != null) {
      _loadMore();
    }
  }

  Future<void> _loadInitial() async {
    if (_api == null) return;
    setState(() {
      _loading = true;
      _error = null;
      _selectedIds.clear();
      _selectMode = false;
    });

    try {
      final typeParam = _filter == _GalleryFilter.image
          ? 'image'
          : _filter == _GalleryFilter.video
              ? 'video'
              : _filter == _GalleryFilter.file
                  ? 'file'
                  : null;
      final results = await Future.wait([
        _api!.fetchMedia(
          type: typeParam,
          album: _selectedAlbum,
          search: _searchQuery.isEmpty ? null : _searchQuery,
          favorite: _filter == _GalleryFilter.favorite,
          trash: _filter == _GalleryFilter.trash,
          limit: 42,
        ),
        _api!.fetchAlbums(),
        if (_filter == _GalleryFilter.all &&
            _selectedAlbum == null &&
            _searchQuery.isEmpty)
          _api!.fetchMemories()
        else
          Future.value(null),
      ]);

      final page = results[0] as MediaPageResult;
      final albums = results[1] as List<CloudAlbumCount>;
      final memories = results[2] as MemoriesResult?;

      if (mounted) {
        _pendingRealtimeUploads.clear();
        setState(() {
          _items = page.items;
          _nextCursor = page.nextCursor;
          _albums = albums;
          if (memories != null) _memories = memories;
          _rebuildDayGroups();
          _loading = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _loading = false;
          _error = e.toString();
        });
      }
    }
  }

  Future<void> _loadMore() async {
    if (_api == null || _nextCursor == null || _loadingMore) return;
    setState(() => _loadingMore = true);
    try {
      final typeParam = _filter == _GalleryFilter.image
          ? 'image'
          : _filter == _GalleryFilter.video
              ? 'video'
              : _filter == _GalleryFilter.file
                  ? 'file'
                  : null;
      final page = await _api!.fetchMedia(
        cursor: _nextCursor,
        type: typeParam,
        album: _selectedAlbum,
        search: _searchQuery.isEmpty ? null : _searchQuery,
        favorite: _filter == _GalleryFilter.favorite,
        trash: _filter == _GalleryFilter.trash,
        limit: 42,
      );
      if (mounted) {
        setState(() {
          _items.addAll(page.items);
          _nextCursor = page.nextCursor;
          _rebuildDayGroups();
          _loadingMore = false;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _loadingMore = false);
    }
  }

  void _toggleSelect(int id) {
    setState(() {
      if (_selectedIds.contains(id)) {
        _selectedIds.remove(id);
        if (_selectedIds.isEmpty) _selectMode = false;
      } else {
        _selectedIds.add(id);
      }
    });
  }

  Future<void> _openViewer(List<MediaItemModel> source, int index) async {
    final changed = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => MediaViewerScreen(
          config: widget.config,
          items: source,
          initialIndex: index,
          isTrashMode: _filter == _GalleryFilter.trash,
        ),
      ),
    );
    if (changed == true) {
      _loadInitial();
    }
  }

  Future<void> _batchFavorite() async {
    if (_api == null || _selectedIds.isEmpty) return;
    setState(() => _batchBusy = true);
    try {
      for (final id in _selectedIds) {
        await _api!.setFavorite(id, true);
      }
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Đã thêm ${_selectedIds.length} mục vào Yêu thích.')),
        );
      }
      await _loadInitial();
    } finally {
      if (mounted) setState(() => _batchBusy = false);
    }
  }

  Future<void> _batchDownload() async {
    if (_api == null || _selectedIds.isEmpty) return;
    setState(() => _batchBusy = true);
    int saved = 0;
    try {
      final targets = _items.where((e) => _selectedIds.contains(e.id)).toList();
      for (final item in targets) {
        File? tmp;
        try {
          tmp = await _api!.downloadToTempFile(item.id, item.fileName);
          if (item.isFile) {
            bool savedLocal = false;
            try {
              final dl = Directory('/storage/emulated/0/Download');
              if (await dl.exists()) {
                await tmp.copy('${dl.path}/${item.fileName}');
                savedLocal = true;
              }
            } catch (_) {}
            if (!savedLocal) {
              final extDir = await getExternalStorageDirectory();
              if (extDir != null) {
                await tmp.copy('${extDir.path}/${item.fileName}');
                savedLocal = true;
              }
            }
          } else if (item.isVideo) {
            await PhotoManager.editor.saveVideo(tmp, title: item.fileName);
          } else {
            await PhotoManager.editor
                .saveImageWithPath(tmp.path, title: item.fileName);
          }
          saved++;
        } finally {
          if (tmp != null && await tmp.exists()) await tmp.delete();
        }
      }
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Đã lưu $saved mục về máy.')),
        );
        setState(() {
          _selectMode = false;
          _selectedIds.clear();
        });
      }
    } finally {
      if (mounted) setState(() => _batchBusy = false);
    }
  }

  Future<void> _batchShare() async {
    if (_api == null || _selectedIds.isEmpty) return;
    setState(() => _batchBusy = true);
    try {
      final targets =
          _items.where((e) => _selectedIds.contains(e.id)).take(10).toList();
      final files = <XFile>[];
      for (final item in targets) {
        final tmp = await _api!.downloadToTempFile(item.id, item.fileName);
        files.add(XFile(tmp.path));
      }
      if (files.isNotEmpty) {
        await SharePlus.instance.share(ShareParams(files: files));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('Lỗi chia sẻ: $e')));
      }
    } finally {
      if (mounted) setState(() => _batchBusy = false);
    }
  }

  Future<void> _batchDelete({required bool permanent}) async {
    if (_api == null || _selectedIds.isEmpty) return;
    final count = _selectedIds.length;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(permanent ? 'Xóa vĩnh viễn $count mục?' : 'Xóa $count mục?'),
        content: Text(
          permanent
              ? 'File gốc trên ổ cứng PC sẽ bị xóa vĩnh viễn.'
              : 'Các mục đã chọn sẽ chuyển vào Thùng rác trên PC.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Hủy'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppTheme.danger),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Xác nhận'),
          ),
        ],
      ),
    );
    if (ok != true) return;

    setState(() => _batchBusy = true);
    try {
      final deletedItems =
          _items.where((e) => _selectedIds.contains(e.id)).toList();
      await _api!.batchDelete(_selectedIds.toList(), permanent: permanent);
      LiveCloudStore.instance
          .recordBatchDelete(deletedItems, permanent: permanent);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Đã xử lý $count mục.')),
        );
        setState(() {
          _items.removeWhere((e) => _selectedIds.contains(e.id));
          _selectedIds.clear();
          _selectMode = false;
          _rebuildDayGroups();
        });
      }
    } finally {
      if (mounted) setState(() => _batchBusy = false);
    }
  }

  Future<void> _batchRestore() async {
    if (_api == null || _selectedIds.isEmpty) return;
    setState(() => _batchBusy = true);
    try {
      final restoredItems =
          _items.where((e) => _selectedIds.contains(e.id)).toList();
      final count = await _api!.batchRestore(_selectedIds.toList());
      LiveCloudStore.instance.recordBatchRestore(restoredItems);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Đã khôi phục $count mục.')),
        );
        setState(() {
          _items.removeWhere((e) => _selectedIds.contains(e.id));
          _selectedIds.clear();
          _selectMode = false;
          _rebuildDayGroups();
        });
      }
    } finally {
      if (mounted) setState(() => _batchBusy = false);
    }
  }

  Future<void> _emptyTrash() async {
    if (_api == null) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Dọn sạch thùng rác?'),
        content: const Text(
            'Xóa vĩnh viễn tất cả ảnh/video trong Thùng rác khỏi ổ cứng PC?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Hủy'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppTheme.danger),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Dọn sạch'),
          ),
        ],
      ),
    );
    if (ok != true) return;

    setState(() => _batchBusy = true);
    try {
      final freedBytes = _items.fold<int>(0, (sum, e) => sum + e.fileSize);
      final count = await _api!.emptyTrash();
      LiveCloudStore.instance.recordEmptyTrash(count, freedBytes);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Đã dọn sạch $count mục khỏi ổ cứng.')),
        );
        setState(() {
          _items.clear();
          _nextCursor = null;
          _selectedIds.clear();
          _selectMode = false;
          _rebuildDayGroups();
        });
      }
    } finally {
      if (mounted) setState(() => _batchBusy = false);
    }
  }

  Future<void> _pickAndUploadFiles() async {
    if (!widget.config.isConfigured || _uploadingFiles) return;
    final picked = await FilePicker.pickFiles();
    if (picked.isEmpty) return;

    final engine = SyncEngine();
    setState(() {
      _uploadingFiles = true;
      _uploadPct = 0;
      _uploadStatus = 'Đang chuẩn bị ${picked.length} file...';
    });

    int okCount = 0;
    try {
      for (int i = 0; i < picked.length; i++) {
        final pf = picked[i];
        if (pf.path == null) continue;
        final f = File(pf.path!);
        setState(() {
          _uploadStatus = '(${i + 1}/${picked.length}) ${pf.name}';
          _uploadPct = 0;
        });
        final ok = await engine.uploadArbitraryFile(
          file: f,
          fileName: pf.name,
          config: widget.config,
          albumName: 'Files',
          onProgress: (pct, _) {
            if (mounted) setState(() => _uploadPct = pct);
          },
        );
        if (ok) okCount++;
      }
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Đã đẩy $okCount/${picked.length} file lên ổ cứng PC!')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('Lỗi tải file: $e')));
      }
    } finally {
      if (mounted) setState(() => _uploadingFiles = false);
    }
  }

  String _formatDayLabel(String iso) {
    final dt = DateTime.tryParse(iso)?.toLocal();
    if (dt == null) return 'Không rõ ngày';
    final now = DateTime.now();
    if (dt.year == now.year && dt.month == now.month && dt.day == now.day) {
      return 'Hôm nay';
    }
    return DateFormat('dd/MM/yyyy').format(dt);
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.config.isConfigured) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(24),
                child: Image.asset('assets/logo.png', width: 88, height: 88),
              ),
              const SizedBox(height: 16),
              const Text(
                'Chào mừng đến UpAnh Cloud',
                style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 8),
              const Text(
                'Quét mã QR từ PC để xem toàn bộ ảnh/video trên ổ cứng và bật đồng bộ tự động.',
                textAlign: TextAlign.center,
                style: TextStyle(color: Colors.grey),
              ),
              const SizedBox(height: 20),
              FilledButton.icon(
                onPressed: widget.onGoToSettings,
                icon: const Icon(Icons.qr_code_scanner),
                label: const Text('Kết nối với máy tính PC'),
              ),
            ],
          ),
        ),
      );
    }

    return Scaffold(
      appBar: _selectMode
          ? AppBar(
              leading: IconButton(
                onPressed: () => setState(() {
                  _selectMode = false;
                  _selectedIds.clear();
                }),
                icon: const Icon(Icons.close),
              ),
              title: Text('Đã chọn ${_selectedIds.length}'),
              actions: [
                if (_filter != _GalleryFilter.trash && _selectedIds.isNotEmpty)
                  IconButton(
                    tooltip: 'Gửi file gốc qua App khác',
                    onPressed: _batchBusy ? null : _batchShare,
                    icon: const Icon(Icons.ios_share_rounded),
                  ),
                TextButton(
                  onPressed: () {
                    setState(() {
                      if (_selectedIds.length == _items.length) {
                        _selectedIds.clear();
                      } else {
                        _selectedIds.addAll(_items.map((e) => e.id));
                      }
                    });
                  },
                  child: Text(
                    _selectedIds.length == _items.length
                        ? 'Bỏ hết'
                        : 'Chọn hết',
                  ),
                ),
              ],
            )
          : AppBar(
              title: _showSearch
                  ? TextField(
                      controller: _searchCtrl,
                      autofocus: true,
                      decoration: const InputDecoration(
                        hintText: 'Tìm theo tên file...',
                        border: InputBorder.none,
                      ),
                      onSubmitted: (v) {
                        _searchQuery = v.trim();
                        _loadInitial();
                      },
                    )
                  : Row(
                      children: [
                        ClipRRect(
                          borderRadius: BorderRadius.circular(10),
                          child: Image.asset('assets/logo.png',
                              width: 30, height: 30),
                        ),
                        const SizedBox(width: 10),
                        const Expanded(
                          child: Text(
                            'UpAnh Cloud',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontWeight: FontWeight.w700),
                          ),
                        ),
                      ],
                    ),
              actions: [
                IconButton(
                  icon: Icon(_showSearch ? Icons.close : Icons.search),
                  onPressed: () {
                    setState(() {
                      if (_showSearch) {
                        _showSearch = false;
                        _searchCtrl.clear();
                        if (_searchQuery.isNotEmpty) {
                          _searchQuery = '';
                          _loadInitial();
                        }
                      } else {
                        _showSearch = true;
                      }
                    });
                  },
                ),
                if (_items.isNotEmpty)
                  TextButton(
                    onPressed: () => setState(() => _selectMode = true),
                    child: const Text('Chọn'),
                  ),
              ],
            ),
      body: Stack(
        children: [
          Column(
            children: [
              // Clean Drive & Public Share Shortcut Bar (zero overlap with AppBar title)
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 4, 12, 6),
                child: Row(
                  children: [
                    Expanded(
                      child: _QuickNavCard(
                        icon: Icons.folder_copy_rounded,
                        label: 'Thư mục Drive',
                        accentColor: AppTheme.indigo,
                        onTap: () => Navigator.of(context).push(
                          MaterialPageRoute(
                            builder: (_) => DriveScreen(config: widget.config),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: _QuickNavCard(
                        icon: Icons.public_rounded,
                        label: 'Chia sẻ Public',
                        accentColor: AppTheme.cyan,
                        onTap: () => Navigator.of(context).push(
                          MaterialPageRoute(
                            builder: (_) => DriveScreen(
                              config: widget.config,
                              initialTab: 1,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              // Filter Chips Bar
              SizedBox(
                height: 46,
                child: ListView(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  children: [
                    _buildFilterChip('Tất cả', _GalleryFilter.all),
                    _buildFilterChip('Ảnh', _GalleryFilter.image),
                    _buildFilterChip('Video', _GalleryFilter.video),
                    _buildFilterChip('📄 File', _GalleryFilter.file),
                    _buildFilterChip('❤️ Yêu thích', _GalleryFilter.favorite),
                    _buildFilterChip('🗑️ Thùng rác', _GalleryFilter.trash),
                    if (_albums.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(left: 6),
                        child: ActionChip(
                          avatar: const Icon(Icons.folder_outlined, size: 16),
                          label: Text(_selectedAlbum ?? 'Album'),
                          onPressed: _pickAlbumSheet,
                        ),
                      ),
                  ],
                ),
              ),
              if (_filter == _GalleryFilter.trash && _items.isNotEmpty)
                Container(
                  margin:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  decoration: BoxDecoration(
                    color: AppTheme.danger.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                        color: AppTheme.danger.withValues(alpha: 0.35)),
                  ),
                  child: Row(
                    children: [
                      const Expanded(
                        child: Text(
                          'Ảnh trong thùng rác vẫn nằm trên ổ cứng tới khi bạn dọn sạch.',
                          style: TextStyle(fontSize: 12),
                        ),
                      ),
                      TextButton(
                        onPressed: _batchBusy ? null : _emptyTrash,
                        child: const Text('Dọn sạch',
                            style: TextStyle(color: AppTheme.danger)),
                      ),
                    ],
                  ),
                ),

              if (_uploadingFiles)
                Container(
                  margin:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: AppTheme.surface2,
                    borderRadius: BorderRadius.circular(14),
                    border:
                        Border.all(color: AppTheme.cyan.withValues(alpha: 0.4)),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(_uploadStatus,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 12)),
                      const SizedBox(height: 6),
                      LinearProgressIndicator(value: _uploadPct),
                    ],
                  ),
                ),

              // Content
              Expanded(
                child: _loading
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
                                    onPressed: _loadInitial,
                                    child: const Text('Thử lại'),
                                  ),
                                ],
                              ),
                            ),
                          )
                        : _items.isEmpty
                            ? RefreshIndicator(
                                onRefresh: _loadInitial,
                                child: ListView(
                                  children: [
                                    SizedBox(
                                      height: 300,
                                      child: Center(
                                        child: Text(
                                          _filter == _GalleryFilter.trash
                                              ? 'Thùng rác đang trống.'
                                              : 'Chưa có ảnh/video nào khớp bộ lọc.',
                                          style: const TextStyle(
                                              color: Colors.grey),
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              )
                            : RefreshIndicator(
                                onRefresh: _loadInitial,
                                child: _buildTimeline(),
                              ),
              ),
            ],
          ),

          // Multi-select bottom action bar
          if (_selectMode && _selectedIds.isNotEmpty)
            Positioned(
              left: 14,
              right: 14,
              bottom: 12,
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                decoration: BoxDecoration(
                  color: AppTheme.surface2,
                  borderRadius: BorderRadius.circular(20),
                  border:
                      Border.all(color: Colors.white.withValues(alpha: 0.14)),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.5),
                      blurRadius: 16,
                    ),
                  ],
                ),
                child: _batchBusy
                    ? const Center(
                        child: Padding(
                          padding: EdgeInsets.all(8),
                          child: SizedBox(
                            width: 22,
                            height: 22,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          ),
                        ),
                      )
                    : Row(
                        mainAxisAlignment: MainAxisAlignment.spaceAround,
                        children: _filter == _GalleryFilter.trash
                            ? [
                                _BottomSelectAction(
                                  icon: Icons.restore_from_trash,
                                  label: 'Khôi phục',
                                  color: AppTheme.cyan,
                                  onTap: _batchRestore,
                                ),
                                _BottomSelectAction(
                                  icon: Icons.delete_forever,
                                  label: 'Xóa vĩnh viễn',
                                  color: AppTheme.danger,
                                  onTap: () => _batchDelete(permanent: true),
                                ),
                              ]
                            : [
                                _BottomSelectAction(
                                  icon: Icons.link_rounded,
                                  label: 'Tạo link',
                                  color: AppTheme.cyan,
                                  onTap: () {
                                    final ids = _selectedIds.toList();
                                    if (ids.isEmpty) return;
                                    final firstItem = _items
                                        .where((e) => e.id == ids.first)
                                        .firstOrNull;
                                    showShareLinkSheet(
                                      context: context,
                                      config: widget.config,
                                      targetType: ids.length == 1
                                          ? 'media'
                                          : 'collection',
                                      targetId:
                                          ids.length == 1 ? ids.first : null,
                                      mediaIds: ids.length == 1 ? null : ids,
                                      defaultTitle: ids.length == 1
                                          ? (firstItem?.fileName ??
                                              'Mục #${ids.first}')
                                          : 'Chia sẻ ${ids.length} mục',
                                    );
                                  },
                                ),
                                _BottomSelectAction(
                                  icon: Icons.create_new_folder_outlined,
                                  label: 'Thư mục',
                                  color: Colors.white,
                                  onTap: () {
                                    showFolderPickerSheet(
                                      context: context,
                                      config: widget.config,
                                      mediaIds: _selectedIds.toList(),
                                    );
                                  },
                                ),
                                _BottomSelectAction(
                                  icon: Icons.favorite,
                                  label: 'Thích',
                                  color: Colors.pinkAccent,
                                  onTap: _batchFavorite,
                                ),
                                _BottomSelectAction(
                                  icon: Icons.download_rounded,
                                  label: 'Lưu máy',
                                  color: Colors.white,
                                  onTap: _batchDownload,
                                ),
                                _BottomSelectAction(
                                  icon: Icons.delete_outline,
                                  label: 'Xóa',
                                  color: AppTheme.danger,
                                  onTap: () => _batchDelete(permanent: false),
                                ),
                              ],
                      ),
              ),
            ),
        ],
      ),
      floatingActionButton: (!_selectMode && widget.config.isConfigured)
          ? FloatingActionButton.extended(
              onPressed: _uploadingFiles ? null : _pickAndUploadFiles,
              backgroundColor: AppTheme.indigo,
              foregroundColor: Colors.white,
              icon: const Icon(Icons.upload_file_rounded),
              label: const Text('Tải file'),
            )
          : null,
    );
  }

  Widget _buildFilterChip(String label, _GalleryFilter target) {
    final selected = _filter == target;
    return Padding(
      padding: const EdgeInsets.only(right: 6),
      child: ChoiceChip(
        label: Text(label),
        selected: selected,
        onSelected: (_) {
          setState(() => _filter = target);
          _loadInitial();
        },
      ),
    );
  }

  void _pickAlbumSheet() {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: AppTheme.surface,
      builder: (ctx) => ListView(
        shrinkWrap: true,
        children: [
          ListTile(
            title: const Text('Tất cả album'),
            trailing: _selectedAlbum == null ? const Icon(Icons.check) : null,
            onTap: () {
              Navigator.pop(ctx);
              setState(() => _selectedAlbum = null);
              _loadInitial();
            },
          ),
          ..._albums.map(
            (a) => ListTile(
              title: Text(a.name),
              subtitle: Text('${a.count} mục'),
              trailing: _selectedAlbum == a.name ? const Icon(Icons.check) : null,
              onTap: () {
                Navigator.pop(ctx);
                setState(() =>
                    _selectedAlbum = a.name == 'Khác' ? null : a.name);
                _loadInitial();
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTimeline() {
    final entries = _cachedDayGroups;
    final showMemories = _filter == _GalleryFilter.all &&
        _selectedAlbum == null &&
        _searchQuery.isEmpty &&
        _memories != null &&
        _memories!.items.isNotEmpty;

    return CustomScrollView(
      controller: _scrollCtrl,
      scrollCacheExtent: const ScrollCacheExtent.pixels(500),
      slivers: [
        if (showMemories)
          SliverToBoxAdapter(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(14, 10, 14, 8),
                  child: Row(
                    children: [
                      const Icon(Icons.auto_awesome,
                          size: 18, color: AppTheme.cyan),
                      const SizedBox(width: 6),
                      Text(
                        _memories!.title,
                        style: const TextStyle(
                            fontWeight: FontWeight.w700, fontSize: 15),
                      ),
                    ],
                  ),
                ),
                SizedBox(
                  height: 118,
                  child: ListView.builder(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    itemCount: _memories!.items.length,
                    itemBuilder: (ctx, i) {
                      final m = _memories!.items[i];
                      return GestureDetector(
                        onTap: () => _openViewer(_memories!.items, i),
                        child: Container(
                          width: 96,
                          margin: const EdgeInsets.only(right: 8),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(
                              color: AppTheme.cyan.withValues(alpha: 0.35),
                            ),
                          ),
                          clipBehavior: Clip.antiAlias,
                          child: m.thumbPath != null && _api != null
                              ? CachedNetworkImage(
                                  imageUrl: _api!.thumbUrl(m.id),
                                  httpHeaders: _api!.authHeaders,
                                  fit: BoxFit.cover,
                                  memCacheWidth: 240,
                                  fadeInDuration:
                                      const Duration(milliseconds: 100),
                                )
                              : const Center(child: Icon(Icons.photo)),
                        ),
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
        for (final group in entries) ...[
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(14, 14, 14, 6),
              child: Text(
                group.key,
                style: const TextStyle(
                  color: Colors.white70,
                  fontWeight: FontWeight.w600,
                  fontSize: 13,
                ),
              ),
            ),
          ),
          SliverPadding(
            padding: const EdgeInsets.symmetric(horizontal: 6),
            sliver: SliverGrid(
              gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: 3,
                mainAxisSpacing: 4,
                crossAxisSpacing: 4,
              ),
              delegate: SliverChildBuilderDelegate(
                (ctx, idx) {
                  final globalIndex = group.value[idx];
                  if (globalIndex >= _items.length) {
                    return const SizedBox.shrink();
                  }
                  final item = _items[globalIndex];
                  final selected = _selectedIds.contains(item.id);
                  return GestureDetector(
                    onTap: () {
                      if (_selectMode) {
                        _toggleSelect(item.id);
                      } else {
                        _openViewer(_items, globalIndex);
                      }
                    },
                    onLongPress: () {
                      if (!_selectMode) {
                        setState(() {
                          _selectMode = true;
                          _selectedIds.add(item.id);
                        });
                      } else {
                        _toggleSelect(item.id);
                      }
                    },
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        ClipRRect(
                          borderRadius: BorderRadius.circular(6),
                          child: item.isFile
                              ? _FileGridCard(item: item)
                              : item.thumbPath != null && _api != null
                                  ? CachedNetworkImage(
                                  imageUrl: _api!.thumbUrl(item.id),
                                  httpHeaders: _api!.authHeaders,
                                  fit: BoxFit.cover,
                                  memCacheWidth: 320,
                                  fadeInDuration:
                                      const Duration(milliseconds: 100),
                                  placeholder: (_, _) => Container(
                                    color: AppTheme.surface2,
                                  ),
                                  errorWidget: (_, _, _) => Container(
                                    color: AppTheme.surface2,
                                    child: const Icon(Icons.broken_image,
                                        size: 22),
                                  ),
                                )
                              : Container(
                                  color: AppTheme.surface2,
                                  child: Icon(
                                    item.isVideo
                                        ? Icons.videocam
                                        : Icons.image_outlined,
                                    color: Colors.white54,
                                  ),
                                ),
                        ),
                        if (item.isVideo)
                          Positioned(
                            top: 5,
                            right: 5,
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 5, vertical: 2),
                              decoration: BoxDecoration(
                                color: Colors.black.withValues(alpha: 0.65),
                                borderRadius: BorderRadius.circular(6),
                              ),
                              child: const Icon(Icons.play_arrow,
                                  size: 14, color: Colors.white),
                            ),
                          ),
                        if (item.isFavorite)
                          const Positioned(
                            bottom: 5,
                            right: 5,
                            child: Icon(Icons.favorite,
                                size: 15, color: Colors.pinkAccent),
                          ),
                        if (_selectMode)
                          Container(
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(6),
                              color: selected
                                  ? AppTheme.indigo.withValues(alpha: 0.35)
                                  : Colors.black.withValues(alpha: 0.15),
                              border: selected
                                  ? Border.all(color: AppTheme.cyan, width: 2.5)
                                  : null,
                            ),
                            alignment: Alignment.topLeft,
                            padding: const EdgeInsets.all(6),
                            child: Icon(
                              selected
                                  ? Icons.check_circle
                                  : Icons.radio_button_unchecked,
                              color: selected ? AppTheme.cyan : Colors.white70,
                              size: 20,
                            ),
                          ),
                      ],
                    ),
                  );
                },
                childCount: group.value.length,
                addAutomaticKeepAlives: false,
              ),
            ),
          ),
        ],
        if (_loadingMore)
          const SliverToBoxAdapter(
            child: Padding(
              padding: EdgeInsets.all(20),
              child: Center(child: CircularProgressIndicator()),
            ),
          ),
        const SliverToBoxAdapter(child: SizedBox(height: 84)),
      ],
    );
  }
}

class _QuickNavCard extends StatelessWidget {
  final IconData icon;
  final String label;
  final Color accentColor;
  final VoidCallback onTap;

  const _QuickNavCard({
    required this.icon,
    required this.label,
    required this.accentColor,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: AppTheme.surface2,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: accentColor.withValues(alpha: 0.35)),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, size: 18, color: accentColor),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontWeight: FontWeight.w600,
                    fontSize: 13,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _BottomSelectAction extends StatelessWidget {
  final IconData icon;
  final String label;
  final Color color;
  final VoidCallback onTap;

  const _BottomSelectAction({
    required this.icon,
    required this.label,
    required this.color,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(10),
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

class _FileGridCard extends StatelessWidget {
  final MediaItemModel item;

  const _FileGridCard({required this.item});

  Color _badgeColor(String ext) {
    switch (ext) {
      case 'PDF':
        return const Color(0xFFEF4444);
      case 'ZIP':
      case 'RAR':
      case '7Z':
      case 'TAR':
      case 'GZ':
        return const Color(0xFFF59E0B);
      case 'DOC':
      case 'DOCX':
      case 'XLS':
      case 'XLSX':
      case 'PPT':
      case 'PPTX':
        return const Color(0xFF3B82F6);
      case 'MP3':
      case 'WAV':
      case 'FLAC':
      case 'M4A':
      case 'OGG':
        return const Color(0xFFA855F7);
      case 'APK':
        return const Color(0xFF10B981);
      default:
        return AppTheme.cyan;
    }
  }

  @override
  Widget build(BuildContext context) {
    final ext = item.extensionLabel;
    final color = _badgeColor(ext);
    return Container(
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: AppTheme.surface2,
        border: Border.all(color: Colors.white.withValues(alpha: 0.08)),
      ),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            decoration: BoxDecoration(
              color: color.withValues(alpha: 0.2),
              borderRadius: BorderRadius.circular(6),
              border: Border.all(color: color.withValues(alpha: 0.6)),
            ),
            child: Text(
              ext,
              style: TextStyle(
                color: color,
                fontSize: 11,
                fontWeight: FontWeight.w800,
              ),
            ),
          ),
          const SizedBox(height: 6),
          Text(
            item.fileName,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
            style: const TextStyle(fontSize: 11, color: Colors.white),
          ),
        ],
      ),
    );
  }
}
