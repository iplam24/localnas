import 'dart:io';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:share_plus/share_plus.dart';

import '../models/app_config.dart';
import '../models/drive_models.dart';
import '../models/media_item.dart';
import '../services/api_client.dart';
import '../services/sync_engine.dart';
import '../theme/app_theme.dart';
import '../widgets/folder_picker_sheet.dart';
import '../widgets/share_sheet.dart';
import 'media_viewer_screen.dart';

class DriveScreen extends StatefulWidget {
  final AppConfig config;
  final int initialTab;

  const DriveScreen({
    super.key,
    required this.config,
    this.initialTab = 0,
  });

  @override
  State<DriveScreen> createState() => _DriveScreenState();
}

class _DriveScreenState extends State<DriveScreen>
    with SingleTickerProviderStateMixin {
  static const List<String> _folderColors = [
    '#4f46e5',
    '#06b6d4',
    '#10b981',
    '#f59e0b',
    '#ec4899',
    '#8b5cf6',
    '#ef4444',
    '#64748b',
  ];

  late final TabController _tabCtrl;
  late final ApiClient _api;

  // Drive Folders state
  int? _currentFolderId;
  CloudFolderView? _folderView;
  bool _loadingDrive = true;
  String? _driveError;
  bool _uploading = false;
  String _uploadStatus = '';
  double _uploadPct = 0;

  bool _selectMode = false;
  final Set<int> _selectedIds = {};

  // Shares Manager state
  List<ShareLinkModel> _shares = [];
  TunnelStatus? _tunnel;
  bool _togglingTunnel = false;
  bool _loadingShares = true;
  String? _sharesError;

  @override
  void initState() {
    super.initState();
    _tabCtrl = TabController(
      length: 2,
      vsync: this,
      initialIndex: widget.initialTab.clamp(0, 1),
    );
    _api = ApiClient(
      baseUrl: widget.config.serverUrl,
      token: widget.config.deviceToken,
    );
    _loadFolder(null);
    _loadShares();
  }

  @override
  void dispose() {
    _tabCtrl.dispose();
    _api.close();
    super.dispose();
  }

  Future<void> _loadFolder(int? folderId) async {
    setState(() {
      _currentFolderId = folderId;
      _loadingDrive = true;
      _driveError = null;
      _selectMode = false;
      _selectedIds.clear();
    });
    try {
      final view = await _api.fetchFolderView(folderId: folderId);
      if (mounted) {
        setState(() {
          _folderView = view;
          _loadingDrive = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _loadingDrive = false;
          _driveError = e.toString();
        });
      }
    }
  }

  Future<void> _loadShares() async {
    setState(() {
      _loadingShares = true;
      _sharesError = null;
    });
    try {
      final results = await Future.wait([
        _api.fetchShares(),
        _api.getTunnelStatus().catchError((_) => const TunnelStatus(running: false, starting: false)),
      ]);
      if (mounted) {
        setState(() {
          _shares = results[0] as List<ShareLinkModel>;
          _tunnel = results[1] as TunnelStatus;
          _loadingShares = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _loadingShares = false;
          _sharesError = e.toString();
        });
      }
    }
  }

  Future<void> _toggleTunnel() async {
    if (_togglingTunnel) return;
    setState(() => _togglingTunnel = true);
    try {
      final next = (_tunnel?.running ?? false)
          ? await _api.stopPublicTunnel()
          : await _api.startPublicTunnel();
      if (mounted) {
        setState(() => _tunnel = next);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(next.hasPublicUrl
                ? 'Đã bật Public Internet: ${next.effectivePublicUrl}'
                : 'Đã tắt Public Internet.'),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('Lỗi Public Tunnel: $e')));
      }
    } finally {
      if (mounted) setState(() => _togglingTunnel = false);
    }
  }

  Color _parseColor(String hex) {
    final clean = hex.replaceFirst('#', '');
    if (clean.length == 6) {
      final v = int.tryParse('FF$clean', radix: 16);
      if (v != null) return Color(v);
    }
    return AppTheme.indigo;
  }

  Future<void> _openFolderDialog({CloudFolderModel? editFolder}) async {
    final nameCtrl = TextEditingController(text: editFolder?.name ?? '');
    String selectedColor = editFolder?.color ?? _folderColors[0];

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlgState) => AlertDialog(
          title: Text(editFolder == null ? 'Tạo thư mục mới' : 'Đổi tên & màu'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TextField(
                controller: nameCtrl,
                autofocus: true,
                decoration: const InputDecoration(
                  labelText: 'Tên thư mục',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 14),
              const Text('Màu nhãn:',
                  style: TextStyle(fontSize: 12, color: Colors.white70)),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: _folderColors.map((hex) {
                  final active = selectedColor.toLowerCase() == hex;
                  return GestureDetector(
                    onTap: () => setDlgState(() => selectedColor = hex),
                    child: Container(
                      width: 28,
                      height: 28,
                      decoration: BoxDecoration(
                        color: _parseColor(hex),
                        shape: BoxShape.circle,
                        border: active
                            ? Border.all(color: Colors.white, width: 2.5)
                            : null,
                      ),
                    ),
                  );
                }).toList(),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Hủy'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(editFolder == null ? 'Tạo ngay' : 'Lưu'),
            ),
          ],
        ),
      ),
    );

    if (confirmed != true) return;
    final name = nameCtrl.text.trim();
    if (name.isEmpty) return;

    try {
      if (editFolder == null) {
        await _api.createFolder(
          name: name,
          parentId: _currentFolderId,
          color: selectedColor,
        );
      } else {
        await _api.updateFolder(
          editFolder.id,
          name: name,
          color: selectedColor,
        );
      }
      await _loadFolder(_currentFolderId);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('Lỗi: $e')));
      }
    }
  }

  Future<void> _deleteFolder(CloudFolderModel folder) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Xóa thư mục "${folder.name}"?'),
        content: const Text(
          'Thư mục và link chia sẻ của thư mục này sẽ bị xóa. Ảnh & file gốc trong Thư viện vẫn được giữ nguyên.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Hủy'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppTheme.danger),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Xóa thư mục'),
          ),
        ],
      ),
    );
    if (ok != true) return;

    try {
      await _api.deleteFolder(folder.id);
      await Future.wait([_loadFolder(_currentFolderId), _loadShares()]);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('Lỗi xóa: $e')));
      }
    }
  }

  Future<void> _uploadIntoCurrentFolder() async {
    if (_currentFolderId == null || _uploading) return;
    final picked = await FilePicker.pickFiles();
    if (picked.isEmpty) return;

    setState(() {
      _uploading = true;
      _uploadPct = 0;
      _uploadStatus = 'Đang chuẩn bị ${picked.length} tệp...';
    });

    final engine = SyncEngine();
    final uploadedIds = <int>[];
    try {
      for (int i = 0; i < picked.length; i++) {
        final pf = picked[i];
        if (pf.path == null) continue;
        setState(() {
          _uploadStatus = '(${i + 1}/${picked.length}) ${pf.name}';
          _uploadPct = 0;
        });
        await engine.uploadArbitraryFile(
          file: File(pf.path!),
          fileName: pf.name,
          config: widget.config,
          albumName: _folderView?.folder?.name ?? 'Files',
          onProgress: (pct, _) {
            if (mounted) setState(() => _uploadPct = pct);
          },
          onCompletedMediaId: (mid) => uploadedIds.add(mid),
        );
      }

      if (uploadedIds.isNotEmpty) {
        await _api.addItemsToFolder(_currentFolderId!, uploadedIds);
      }
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Đã thêm ${uploadedIds.length} tệp vào thư mục!')),
        );
      }
      await _loadFolder(_currentFolderId);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('Lỗi tải lên: $e')));
      }
    } finally {
      if (mounted) setState(() => _uploading = false);
    }
  }

  Future<void> _removeSelectedFromFolder() async {
    if (_currentFolderId == null || _selectedIds.isEmpty) return;
    try {
      final removed = await _api.removeItemsFromFolder(
        _currentFolderId!,
        _selectedIds.toList(),
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Đã gỡ $removed mục khỏi thư mục.')),
        );
      }
      await _loadFolder(_currentFolderId);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('Lỗi: $e')));
      }
    }
  }

  String _shareUrl(String token) {
    final publicBase = _tunnel?.effectivePublicUrl;
    final rawBase = (publicBase != null && publicBase.isNotEmpty)
        ? publicBase
        : widget.config.serverUrl;
    final base = rawBase.trim().replaceAll(RegExp(r'/+$'), '');
    return '$base/s/$token';
  }

  @override
  Widget build(BuildContext context) {
    final activeFolder = _folderView?.folder;

    return Scaffold(
      appBar: AppBar(
        title: Text(
          _selectMode
              ? 'Đã chọn ${_selectedIds.length}'
              : 'Drive & Chia sẻ',
          style: const TextStyle(fontWeight: FontWeight.w700),
        ),
        leading: _selectMode
            ? IconButton(
                onPressed: () => setState(() {
                  _selectMode = false;
                  _selectedIds.clear();
                }),
                icon: const Icon(Icons.close),
              )
            : null,
        actions: _selectMode
            ? [
                TextButton(
                  onPressed: () {
                    final items = _folderView?.items ?? [];
                    setState(() {
                      if (_selectedIds.length == items.length) {
                        _selectedIds.clear();
                      } else {
                        _selectedIds.addAll(items.map((e) => e.id));
                      }
                    });
                  },
                  child: const Text('Chọn hết'),
                ),
              ]
            : [
                if (activeFolder != null)
                  IconButton(
                    tooltip: 'Chia sẻ thư mục đang mở',
                    icon: const Icon(Icons.link_rounded),
                    onPressed: () async {
                      await showShareLinkSheet(
                        context: context,
                        config: widget.config,
                        targetType: 'folder',
                        targetId: activeFolder.id,
                        defaultTitle: activeFolder.name,
                      );
                      await Future.wait([
                        _loadFolder(_currentFolderId),
                        _loadShares(),
                      ]);
                    },
                  ),
                IconButton(
                  tooltip: 'Thư mục mới',
                  icon: const Icon(Icons.create_new_folder_outlined),
                  onPressed: () => _openFolderDialog(),
                ),
              ],
        bottom: TabBar(
          controller: _tabCtrl,
          tabs: [
            const Tab(icon: Icon(Icons.folder_outlined, size: 18), text: 'Thư mục Drive'),
            Tab(
              icon: const Icon(Icons.link_rounded, size: 18),
              text: _shares.isNotEmpty
                  ? 'Đã chia sẻ (${_shares.length})'
                  : 'Đã chia sẻ',
            ),
          ],
        ),
      ),
      body: TabBarView(
        controller: _tabCtrl,
        children: [
          _buildDriveTab(activeFolder),
          _buildSharesTab(),
        ],
      ),
      floatingActionButton: (!_selectMode && activeFolder != null)
          ? FloatingActionButton.extended(
              onPressed: _uploading ? null : _uploadIntoCurrentFolder,
              backgroundColor: AppTheme.indigo,
              foregroundColor: Colors.white,
              icon: const Icon(Icons.upload_file_rounded),
              label: const Text('Tải vào thư mục'),
            )
          : null,
    );
  }

  Widget _buildDriveTab(CloudFolderModel? activeFolder) {
    if (_loadingDrive) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_driveError != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(_driveError!, textAlign: TextAlign.center),
              const SizedBox(height: 12),
              FilledButton(
                onPressed: () => _loadFolder(_currentFolderId),
                child: const Text('Thử lại'),
              ),
            ],
          ),
        ),
      );
    }

    final view = _folderView!;
    final folders = view.folders;
    final items = view.items;

    return Stack(
      children: [
        Column(
          children: [
            // Breadcrumbs bar
            SizedBox(
              height: 44,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 12),
                itemCount: view.breadcrumbs.length,
                separatorBuilder: (_, _) => const Center(
                  child: Icon(Icons.chevron_right, size: 18, color: Colors.white38),
                ),
                itemBuilder: (ctx, i) {
                  final b = view.breadcrumbs[i];
                  final isCurrent = i == view.breadcrumbs.length - 1;
                  return Center(
                    child: ActionChip(
                      label: Text(
                        b.name,
                        style: TextStyle(
                          fontWeight:
                              isCurrent ? FontWeight.w700 : FontWeight.normal,
                          color: isCurrent ? AppTheme.cyan : Colors.white70,
                        ),
                      ),
                      onPressed: isCurrent ? null : () => _loadFolder(b.id),
                    ),
                  );
                },
              ),
            ),
            if (_uploading)
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 4, 14, 6),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(_uploadStatus,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 12)),
                    const SizedBox(height: 4),
                    LinearProgressIndicator(value: _uploadPct),
                  ],
                ),
              ),
            Expanded(
              child: RefreshIndicator(
                onRefresh: () => _loadFolder(_currentFolderId),
                child: folders.isEmpty && items.isEmpty
                    ? ListView(
                        children: [
                          SizedBox(
                            height: 320,
                            child: Center(
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  const Icon(Icons.folder_open_rounded,
                                      size: 56, color: Colors.white38),
                                  const SizedBox(height: 10),
                                  Text(
                                    activeFolder == null
                                        ? 'Chưa có thư mục Drive nào.'
                                        : 'Thư mục "${activeFolder.name}" đang trống.',
                                    style: const TextStyle(color: Colors.white70),
                                  ),
                                  const SizedBox(height: 12),
                                  FilledButton.icon(
                                    onPressed: () => _openFolderDialog(),
                                    icon: const Icon(Icons.create_new_folder),
                                    label: const Text('Tạo thư mục mới'),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ],
                      )
                    : CustomScrollView(
                        scrollCacheExtent: const ScrollCacheExtent.pixels(500),
                        slivers: [
                          if (folders.isNotEmpty) ...[
                            const SliverToBoxAdapter(
                              child: Padding(
                                padding: EdgeInsets.fromLTRB(14, 10, 14, 8),
                                child: Text(
                                  'Thư mục',
                                  style: TextStyle(
                                      fontSize: 12.5,
                                      fontWeight: FontWeight.w700,
                                      color: Colors.white60),
                                ),
                              ),
                            ),
                            SliverPadding(
                              padding: const EdgeInsets.symmetric(horizontal: 12),
                              sliver: SliverGrid(
                                gridDelegate:
                                    const SliverGridDelegateWithFixedCrossAxisCount(
                                  crossAxisCount: 2,
                                  mainAxisSpacing: 10,
                                  crossAxisSpacing: 10,
                                  childAspectRatio: 0.96,
                                ),
                                delegate: SliverChildBuilderDelegate(
                                  (ctx, i) => _buildFolderCard(folders[i]),
                                  childCount: folders.length,
                                ),
                              ),
                            ),
                          ],
                          if (items.isNotEmpty) ...[
                            const SliverToBoxAdapter(
                              child: Padding(
                                padding: EdgeInsets.fromLTRB(14, 16, 14, 8),
                                child: Text(
                                  'Ảnh & Tệp trong thư mục',
                                  style: TextStyle(
                                      fontSize: 12.5,
                                      fontWeight: FontWeight.w700,
                                      color: Colors.white60),
                                ),
                              ),
                            ),
                            SliverPadding(
                              padding: const EdgeInsets.symmetric(horizontal: 6),
                              sliver: SliverGrid(
                                gridDelegate:
                                    const SliverGridDelegateWithFixedCrossAxisCount(
                                  crossAxisCount: 3,
                                  mainAxisSpacing: 4,
                                  crossAxisSpacing: 4,
                                ),
                                delegate: SliverChildBuilderDelegate(
                                  (ctx, i) => _buildFileTile(items, i),
                                  childCount: items.length,
                                  addAutomaticKeepAlives: false,
                                ),
                              ),
                            ),
                          ],
                          const SliverToBoxAdapter(child: SizedBox(height: 88)),
                        ],
                      ),
              ),
            ),
          ],
        ),
        if (_selectMode && _selectedIds.isNotEmpty)
          Positioned(
            left: 14,
            right: 14,
            bottom: 14,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                color: AppTheme.surface2,
                borderRadius: BorderRadius.circular(20),
                border: Border.all(color: Colors.white.withValues(alpha: 0.14)),
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceAround,
                children: [
                  _MiniDockBtn(
                    icon: Icons.link_rounded,
                    label: 'Tạo link',
                    color: AppTheme.cyan,
                    onTap: () async {
                      final ids = _selectedIds.toList();
                      await showShareLinkSheet(
                        context: context,
                        config: widget.config,
                        targetType: ids.length == 1 ? 'media' : 'collection',
                        targetId: ids.length == 1 ? ids.first : null,
                        mediaIds: ids.length == 1 ? null : ids,
                        defaultTitle: ids.length == 1
                            ? items
                                .firstWhere((e) => e.id == ids.first)
                                .fileName
                            : 'Chia sẻ ${ids.length} tệp',
                      );
                      await _loadShares();
                    },
                  ),
                  _MiniDockBtn(
                    icon: Icons.drive_file_move_outlined,
                    label: 'Thêm vào...',
                    color: Colors.white,
                    onTap: () async {
                      await showFolderPickerSheet(
                        context: context,
                        config: widget.config,
                        mediaIds: _selectedIds.toList(),
                      );
                    },
                  ),
                  _MiniDockBtn(
                    icon: Icons.folder_off_outlined,
                    label: 'Gỡ ra',
                    color: AppTheme.warning,
                    onTap: _removeSelectedFromFolder,
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildFolderCard(CloudFolderModel f) {
    final color = _parseColor(f.color);
    final previews = f.previewMediaIds;

    return GestureDetector(
      onTap: () => _loadFolder(f.id),
      child: Container(
        decoration: BoxDecoration(
          color: AppTheme.surface,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: Colors.white.withValues(alpha: 0.1)),
        ),
        clipBehavior: Clip.antiAlias,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: Stack(
                fit: StackFit.expand,
                children: [
                  if (previews.isNotEmpty)
                    GridView.count(
                      crossAxisCount: previews.length == 1 ? 1 : 2,
                      physics: const NeverScrollableScrollPhysics(),
                      mainAxisSpacing: 1.5,
                      crossAxisSpacing: 1.5,
                      children: previews.take(4).map((mid) {
                        return CachedNetworkImage(
                          imageUrl: _api.thumbUrl(mid),
                          httpHeaders: _api.authHeaders,
                          fit: BoxFit.cover,
                          memCacheWidth: 240,
                          fadeInDuration: const Duration(milliseconds: 100),
                        );
                      }).toList(),
                    )
                  else
                    Container(
                      color: AppTheme.surface2,
                      child: Icon(Icons.folder_rounded, size: 48, color: color),
                    ),
                  Positioned(
                    top: 4,
                    right: 4,
                    child: Container(
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.58),
                        shape: BoxShape.circle,
                      ),
                      child: PopupMenuButton<String>(
                        icon: const Icon(Icons.more_vert,
                            color: Colors.white, size: 18),
                        onSelected: (v) async {
                          if (v == 'share') {
                            await showShareLinkSheet(
                              context: context,
                              config: widget.config,
                              targetType: 'folder',
                              targetId: f.id,
                              defaultTitle: f.name,
                            );
                            await Future.wait([
                              _loadFolder(_currentFolderId),
                              _loadShares(),
                            ]);
                          } else if (v == 'edit') {
                            await _openFolderDialog(editFolder: f);
                          } else if (v == 'delete') {
                            await _deleteFolder(f);
                          }
                        },
                        itemBuilder: (_) => const [
                          PopupMenuItem(
                            value: 'share',
                            child: Text('Chia sẻ thư mục'),
                          ),
                          PopupMenuItem(
                            value: 'edit',
                            child: Text('Đổi tên / màu'),
                          ),
                          PopupMenuItem(
                            value: 'delete',
                            child: Text('Xóa thư mục'),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
            Container(height: 3.5, color: color),
            Padding(
              padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          f.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontWeight: FontWeight.w700),
                        ),
                      ),
                      if (f.activeShareToken != null)
                        Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 6, vertical: 2),
                          decoration: BoxDecoration(
                            color: AppTheme.success.withValues(alpha: 0.18),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: const Text(
                            'Share',
                            style: TextStyle(
                                fontSize: 10,
                                fontWeight: FontWeight.w700,
                                color: AppTheme.success),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 2),
                  Text(
                    '${f.itemCount} mục${f.subfolderCount > 0 ? " • ${f.subfolderCount} thư mục" : ""}',
                    style:
                        const TextStyle(fontSize: 11.5, color: Colors.white60),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildFileTile(List<MediaItemModel> items, int index) {
    final item = items[index];
    final selected = _selectedIds.contains(item.id);
    return GestureDetector(
      onTap: () async {
        if (_selectMode) {
          setState(() {
            if (selected) {
              _selectedIds.remove(item.id);
              if (_selectedIds.isEmpty) _selectMode = false;
            } else {
              _selectedIds.add(item.id);
            }
          });
          return;
        }
        final changed = await Navigator.of(context).push<bool>(
          MaterialPageRoute(
            builder: (_) => MediaViewerScreen(
              config: widget.config,
              items: items,
              initialIndex: index,
            ),
          ),
        );
        if (changed == true) _loadFolder(_currentFolderId);
      },
      onLongPress: () {
        setState(() {
          _selectMode = true;
          _selectedIds.add(item.id);
        });
      },
      child: Stack(
        fit: StackFit.expand,
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(6),
            child: item.isFile
                ? Container(
                    padding: const EdgeInsets.all(6),
                    color: AppTheme.surface2,
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Text(
                          item.extensionLabel,
                          style: const TextStyle(
                            color: AppTheme.cyan,
                            fontWeight: FontWeight.w800,
                            fontSize: 11,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          item.fileName,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          textAlign: TextAlign.center,
                          style: const TextStyle(fontSize: 10.5),
                        ),
                      ],
                    ),
                  )
                : item.thumbPath != null
                    ? CachedNetworkImage(
                        imageUrl: _api.thumbUrl(item.id),
                        httpHeaders: _api.authHeaders,
                        fit: BoxFit.cover,
                        memCacheWidth: 320,
                        fadeInDuration: const Duration(milliseconds: 100),
                      )
                    : Container(
                        color: AppTheme.surface2,
                        child: const Icon(Icons.image_outlined),
                      ),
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
                selected ? Icons.check_circle : Icons.radio_button_unchecked,
                color: selected ? AppTheme.cyan : Colors.white70,
                size: 20,
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildSharesTab() {
    if (_loadingShares) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_sharesError != null) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(_sharesError!),
            const SizedBox(height: 10),
            FilledButton(onPressed: _loadShares, child: const Text('Thử lại')),
          ],
        ),
      );
    }
    final hasPublic = _tunnel?.hasPublicUrl ?? false;
    final bannerWidget = Container(
      margin: const EdgeInsets.fromLTRB(14, 12, 14, 4),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: hasPublic
            ? AppTheme.success.withValues(alpha: 0.14)
            : AppTheme.surface2,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: hasPublic
              ? AppTheme.success.withValues(alpha: 0.45)
              : Colors.white.withValues(alpha: 0.1),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(
                hasPublic ? Icons.public_rounded : Icons.vpn_lock_rounded,
                color: hasPublic ? AppTheme.success : AppTheme.warning,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      hasPublic
                          ? 'Public Internet ĐANG BẬT'
                          : 'Public Internet đang tắt',
                      style: const TextStyle(fontWeight: FontWeight.w700),
                    ),
                    Text(
                      hasPublic
                          ? _tunnel!.effectivePublicUrl!
                          : 'Bật để mọi người mở link bằng 4G/Wi-Fi mà không cần cài Tailscale.',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style:
                          const TextStyle(fontSize: 12, color: Colors.white70),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          FilledButton.icon(
            style: FilledButton.styleFrom(
              backgroundColor:
                  (_tunnel?.running ?? false) ? AppTheme.danger : AppTheme.cyan,
              foregroundColor:
                  (_tunnel?.running ?? false) ? Colors.white : Colors.black,
            ),
            onPressed: _togglingTunnel ? null : _toggleTunnel,
            icon: _togglingTunnel
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : Icon((_tunnel?.running ?? false)
                    ? Icons.stop_rounded
                    : Icons.public_rounded),
            label: Text(_togglingTunnel
                ? 'Đang xử lý...'
                : (_tunnel?.running ?? false)
                    ? 'Tắt Public Internet'
                    : 'Bật Public Internet ngay'),
          ),
        ],
      ),
    );

    if (_shares.isEmpty) {
      return RefreshIndicator(
        onRefresh: _loadShares,
        child: ListView(
          children: [
            bannerWidget,
            const SizedBox(
              height: 260,
              child: Center(
                child: Padding(
                  padding: EdgeInsets.all(24),
                  child: Text(
                    'Chưa có link chia sẻ nào.\nMở một Thư mục Drive hoặc chọn ảnh ở Thư viện rồi bấm "Tạo link".',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: Colors.white60),
                  ),
                ),
              ),
            ),
          ],
        ),
      );
    }

    return RefreshIndicator(
      onRefresh: _loadShares,
      child: ListView.separated(
        padding: const EdgeInsets.fromLTRB(14, 0, 14, 24),
        itemCount: _shares.length + 1,
        separatorBuilder: (_, _) => const SizedBox(height: 10),
        itemBuilder: (ctx, idx) {
          if (idx == 0) return bannerWidget;
          final s = _shares[idx - 1];
          final fullUrl = _shareUrl(s.token);
          final statusColor = !s.isActive
              ? AppTheme.danger
              : s.isExpired
                  ? AppTheme.warning
                  : AppTheme.success;
          final statusText = !s.isActive
              ? 'Đã tắt'
              : s.isExpired
                  ? 'Hết hạn'
                  : 'Đang bật';
          final typeText = s.targetType == 'folder'
              ? 'Thư mục'
              : s.targetType == 'collection'
                  ? 'Bộ sưu tập'
                  : 'Tệp đơn';

          return Card(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          s.title,
                          style: const TextStyle(
                              fontWeight: FontWeight.w700, fontSize: 15),
                        ),
                      ),
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 8, vertical: 3),
                        decoration: BoxDecoration(
                          color: statusColor.withValues(alpha: 0.16),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Text(
                          statusText,
                          style: TextStyle(
                              color: statusColor,
                              fontSize: 11,
                              fontWeight: FontWeight.w700),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text(
                    '$typeText: ${s.targetName} (${s.itemCount} mục) • 👁 ${s.viewCount} • ⬇ ${s.downloadCount}',
                    style:
                        const TextStyle(fontSize: 12, color: Colors.white70),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    '/s/${s.token}${s.hasPassword ? "  • 🔒 Có mật khẩu" : ""}',
                    style: const TextStyle(
                        fontFamily: 'monospace',
                        fontSize: 11.5,
                        color: AppTheme.cyan),
                  ),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: [
                      OutlinedButton.icon(
                        onPressed: () async {
                          await Clipboard.setData(ClipboardData(text: fullUrl));
                          if (mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(content: Text('Đã sao chép: $fullUrl')),
                            );
                          }
                        },
                        icon: const Icon(Icons.copy, size: 15),
                        label: const Text('Copy'),
                      ),
                      OutlinedButton.icon(
                        onPressed: () => SharePlus.instance.share(
                          ShareParams(text: '${s.title}\n$fullUrl'),
                        ),
                        icon: const Icon(Icons.send_rounded, size: 15),
                        label: const Text('Gửi'),
                      ),
                      OutlinedButton.icon(
                        onPressed: () async {
                          await showShareLinkSheet(
                            context: context,
                            config: widget.config,
                            targetType: s.targetType,
                            targetId: s.targetId,
                            existingShare: s,
                          );
                          await _loadShares();
                        },
                        icon: const Icon(Icons.qr_code_2, size: 15),
                        label: const Text('Sửa / QR'),
                      ),
                      IconButton(
                        tooltip: s.isActive ? 'Tạm tắt' : 'Bật lại',
                        onPressed: () async {
                          await _api.updateShare(s.id, isActive: !s.isActive);
                          await _loadShares();
                        },
                        icon: Icon(
                          s.isActive ? Icons.pause_circle_outline : Icons.play_circle_outline,
                          color: Colors.amberAccent,
                        ),
                      ),
                      IconButton(
                        tooltip: 'Xóa link',
                        onPressed: () async {
                          await _api.deleteShare(s.id);
                          await Future.wait([
                            _loadShares(),
                            _loadFolder(_currentFolderId),
                          ]);
                        },
                        icon: const Icon(Icons.delete_outline,
                            color: AppTheme.danger),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}

class _MiniDockBtn extends StatelessWidget {
  final IconData icon;
  final String label;
  final Color color;
  final VoidCallback onTap;

  const _MiniDockBtn({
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
