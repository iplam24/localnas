import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:photo_manager/photo_manager.dart';

import '../models/app_config.dart';
import '../services/api_client.dart';
import '../services/config_store.dart';
import '../theme/app_theme.dart';

class _BackedUpItem {
  final AssetEntity asset;
  final int sizeBytes;
  final String name;

  const _BackedUpItem({
    required this.asset,
    required this.sizeBytes,
    required this.name,
  });
}

class FreeSpaceScreen extends StatefulWidget {
  final AppConfig config;

  const FreeSpaceScreen({super.key, required this.config});

  @override
  State<FreeSpaceScreen> createState() => _FreeSpaceScreenState();
}

class _FreeSpaceScreenState extends State<FreeSpaceScreen> {
  final ConfigStore _store = ConfigStore();

  bool _scanning = true;
  bool _deleting = false;
  String _statusText = 'Đang đối chiếu ảnh đã sao lưu an toàn trên PC...';
  List<_BackedUpItem> _items = [];
  final Set<String> _selectedIds = {};

  @override
  void initState() {
    super.initState();
    _scanBackedUpItems();
  }

  Future<void> _scanBackedUpItems() async {
    setState(() {
      _scanning = true;
      _items = [];
      _selectedIds.clear();
      _statusText = 'Đang kiểm tra kết nối và quét thư viện...';
    });

    if (!widget.config.isConfigured) {
      setState(() {
        _scanning = false;
        _statusText = 'Chưa kết nối máy chủ PC.';
      });
      return;
    }

    final api = ApiClient(
      baseUrl: widget.config.serverUrl,
      token: widget.config.deviceToken,
    );

    try {
      final perm = await PhotoManager.requestPermissionExtend();
      if (!perm.hasAccess) {
        setState(() {
          _scanning = false;
          _statusText = 'Chưa có quyền truy cập Ảnh & Video.';
        });
        return;
      }

      final cache = await _store.loadSyncedCache();
      final albums = await PhotoManager.getAssetPathList(
        type: RequestType.common,
        hasAll: true,
      );
      final allAlbum = albums.where((a) => a.isAll).firstOrNull ?? albums.firstOrNull;
      if (allAlbum == null) {
        setState(() {
          _scanning = false;
          _statusText = 'Không tìm thấy ảnh trên thiết bị.';
        });
        return;
      }

      final total = await allAlbum.assetCountAsync;
      final candidates = <({AssetEntity asset, String sha, int size, String name})>[];

      for (int page = 0; page * 100 < total && page < 10; page++) {
        final list = await allAlbum.getAssetListPaged(page: page, size: 100);
        if (list.isEmpty) break;
        for (final asset in list) {
          final cached = cache[asset.id];
          if (cached == null) continue;
          final parts = cached.split('|');
          if (parts.length < 3 || parts[2].length != 64) continue;
          final size = int.tryParse(parts[1]) ?? 0;
          candidates.add((
            asset: asset,
            sha: parts[2],
            size: size,
            name: asset.title ?? asset.id,
          ));
        }
      }

      if (candidates.isEmpty) {
        setState(() {
          _scanning = false;
          _statusText = 'Chưa có file nào được xác nhận đồng bộ trước đó.';
        });
        return;
      }

      final verifiedHashes = <String>{};
      for (int i = 0; i < candidates.length; i += 50) {
        final batch = candidates
            .sublist(i, i + 50 > candidates.length ? candidates.length : i + 50)
            .map((e) => e.sha)
            .toList();
        verifiedHashes.addAll(await api.checkHashes(batch));
      }

      final confirmed = <_BackedUpItem>[];
      for (final c in candidates) {
        if (verifiedHashes.contains(c.sha.toLowerCase())) {
          var size = c.size;
          if (size <= 0) {
            final f = await c.asset.originFile ?? await c.asset.file;
            if (f != null && await f.exists()) size = await f.length();
          }
          confirmed.add(_BackedUpItem(
            asset: c.asset,
            sizeBytes: size,
            name: c.name,
          ));
        }
      }

      if (mounted) {
        setState(() {
          _items = confirmed;
          _selectedIds.addAll(confirmed.map((e) => e.asset.id));
          _scanning = false;
          _statusText = confirmed.isEmpty
              ? 'Không có ảnh trùng đã sao lưu trên máy.'
              : 'Tìm thấy ${confirmed.length} mục đã sao lưu an toàn trên ổ cứng PC.';
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _scanning = false;
          _statusText = 'Lỗi kiểm tra: $e';
        });
      }
    } finally {
      api.close();
    }
  }

  Future<void> _deleteSelectedFromPhone() async {
    if (_selectedIds.isEmpty || _deleting) return;
    final selectedBytes = _items
        .where((e) => _selectedIds.contains(e.asset.id))
        .fold<int>(0, (s, e) => s + e.sizeBytes);

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Xóa ${_selectedIds.length} mục khỏi điện thoại?'),
        content: Text(
          'Các ảnh/video này ĐÃ ĐƯỢC XÁC NHẬN có bản gốc trên ổ cứng PC. '
          'Xóa bản trên điện thoại sẽ giải phóng khoảng ${_fmtBytes(selectedBytes)}.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Hủy'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppTheme.danger),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Giải phóng ngay'),
          ),
        ],
      ),
    );
    if (ok != true) return;

    setState(() => _deleting = true);
    try {
      final deleted =
          await PhotoManager.editor.deleteWithIds(_selectedIds.toList());
      final deletedSet = deleted.toSet();
      if (mounted) {
        setState(() {
          _items.removeWhere((e) => deletedSet.contains(e.asset.id));
          _selectedIds.removeAll(deletedSet);
          _deleting = false;
        });
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
                'Đã giải phóng ${deleted.length} mục khỏi bộ nhớ điện thoại!'),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        setState(() => _deleting = false);
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('Lỗi khi xóa: $e')));
      }
    }
  }

  String _fmtBytes(int bytes) {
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
    final selectedBytes = _items
        .where((e) => _selectedIds.contains(e.asset.id))
        .fold<int>(0, (s, e) => s + e.sizeBytes);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Giải phóng dung lượng'),
        actions: [
          if (_items.isNotEmpty)
            TextButton(
              onPressed: () {
                setState(() {
                  if (_selectedIds.length == _items.length) {
                    _selectedIds.clear();
                  } else {
                    _selectedIds.addAll(_items.map((e) => e.asset.id));
                  }
                });
              },
              child: Text(
                _selectedIds.length == _items.length ? 'Bỏ hết' : 'Chọn hết',
              ),
            ),
        ],
      ),
      body: Column(
        children: [
          Container(
            width: double.infinity,
            margin: const EdgeInsets.all(14),
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              gradient: LinearGradient(
                colors: [
                  AppTheme.cyan.withValues(alpha: 0.18),
                  AppTheme.indigo.withValues(alpha: 0.18),
                ],
              ),
              borderRadius: BorderRadius.circular(18),
              border: Border.all(color: AppTheme.cyan.withValues(alpha: 0.35)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  _statusText,
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
                if (_items.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Text(
                    'Đang chọn ${_selectedIds.length} mục • Giải phóng: ${_fmtBytes(selectedBytes)}',
                    style: const TextStyle(color: AppTheme.cyan),
                  ),
                ],
              ],
            ),
          ),
          Expanded(
            child: _scanning
                ? const Center(child: CircularProgressIndicator())
                : _items.isEmpty
                    ? Center(
                        child: OutlinedButton.icon(
                          onPressed: _scanBackedUpItems,
                          icon: const Icon(Icons.refresh),
                          label: const Text('Quét lại'),
                        ),
                      )
                    : GridView.builder(
                        padding: const EdgeInsets.symmetric(horizontal: 10),
                        gridDelegate:
                            const SliverGridDelegateWithFixedCrossAxisCount(
                          crossAxisCount: 3,
                          mainAxisSpacing: 4,
                          crossAxisSpacing: 4,
                        ),
                        itemCount: _items.length,
                        itemBuilder: (ctx, i) {
                          final item = _items[i];
                          final selected =
                              _selectedIds.contains(item.asset.id);
                          return GestureDetector(
                            onTap: () {
                              setState(() {
                                if (selected) {
                                  _selectedIds.remove(item.asset.id);
                                } else {
                                  _selectedIds.add(item.asset.id);
                                }
                              });
                            },
                            child: Stack(
                              fit: StackFit.expand,
                              children: [
                                _ThumbTile(asset: item.asset),
                                Container(
                                  decoration: BoxDecoration(
                                    borderRadius: BorderRadius.circular(6),
                                    border: selected
                                        ? Border.all(
                                            color: AppTheme.cyan, width: 2.5)
                                        : null,
                                    color: selected
                                        ? AppTheme.indigo.withValues(alpha: 0.25)
                                        : Colors.transparent,
                                  ),
                                  alignment: Alignment.topLeft,
                                  padding: const EdgeInsets.all(6),
                                  child: Icon(
                                    selected
                                        ? Icons.check_circle
                                        : Icons.radio_button_unchecked,
                                    color: selected
                                        ? AppTheme.cyan
                                        : Colors.white70,
                                    size: 20,
                                  ),
                                ),
                              ],
                            ),
                          );
                        },
                      ),
          ),
          if (_items.isNotEmpty)
            SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: FilledButton.icon(
                  style: FilledButton.styleFrom(
                    backgroundColor: AppTheme.danger,
                    minimumSize: const Size.fromHeight(50),
                  ),
                  onPressed: _selectedIds.isEmpty || _deleting
                      ? null
                      : _deleteSelectedFromPhone,
                  icon: _deleting
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(
                              strokeWidth: 2, color: Colors.white),
                        )
                      : const Icon(Icons.cleaning_services_rounded),
                  label: Text(
                    'Xóa ${_selectedIds.length} mục khỏi máy (${_fmtBytes(selectedBytes)})',
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _ThumbTile extends StatefulWidget {
  final AssetEntity asset;

  const _ThumbTile({required this.asset});

  @override
  State<_ThumbTile> createState() => _ThumbTileState();
}

class _ThumbTileState extends State<_ThumbTile> {
  Future<Uint8List?>? _fut;

  @override
  void initState() {
    super.initState();
    _fut = widget.asset.thumbnailDataWithSize(
      const ThumbnailSize(240, 240),
      quality: 70,
    );
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<Uint8List?>(
      future: _fut,
      builder: (ctx, snap) {
        final bytes = snap.data;
        if (bytes == null) {
          return Container(
            decoration: BoxDecoration(
              color: AppTheme.surface2,
              borderRadius: BorderRadius.circular(6),
            ),
          );
        }
        return ClipRRect(
          borderRadius: BorderRadius.circular(6),
          child: Image.memory(bytes, fit: BoxFit.cover),
        );
      },
    );
  }
}
