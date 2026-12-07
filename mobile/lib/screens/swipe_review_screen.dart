import 'dart:typed_data';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:photo_manager/photo_manager.dart';

import '../models/app_config.dart';
import '../models/media_item.dart';
import '../services/api_client.dart';
import '../services/config_store.dart';
import '../services/sync_engine.dart';
import '../theme/app_theme.dart';

enum SwipeSourceMode { phone, cloud, both }

class _ReviewCard {
  final String keyId;
  final String title;
  final String subtitle;
  final int fileSize;
  final bool isVideo;
  final AssetEntity? localAsset;
  final String? localAlbum;
  final MediaItemModel? cloudMedia;
  final bool backedUpOnPc;
  final int? matchingCloudId;

  const _ReviewCard({
    required this.keyId,
    required this.title,
    required this.subtitle,
    required this.fileSize,
    required this.isVideo,
    this.localAsset,
    this.localAlbum,
    this.cloudMedia,
    this.backedUpOnPc = false,
    this.matchingCloudId,
  });
}

class _SwipeDecision {
  final _ReviewCard card;
  final bool queuedForDelete;
  final bool uploaded;

  const _SwipeDecision({
    required this.card,
    required this.queuedForDelete,
    this.uploaded = false,
  });
}

class SwipeReviewScreen extends StatefulWidget {
  final AppConfig config;
  final VoidCallback onGoToSettings;

  const SwipeReviewScreen({
    super.key,
    required this.config,
    required this.onGoToSettings,
  });

  @override
  State<SwipeReviewScreen> createState() => _SwipeReviewScreenState();
}

class _SwipeReviewScreenState extends State<SwipeReviewScreen> {
  final ConfigStore _store = ConfigStore();
  final SyncEngine _engine = SyncEngine();

  SwipeSourceMode _mode = SwipeSourceMode.phone;
  ApiClient? _api;
  bool _loading = false;
  String? _error;

  List<_ReviewCard> _deck = [];
  int _cursorIndex = 0;
  final List<_SwipeDecision> _history = [];
  final List<_ReviewCard> _deleteQueue = [];
  int _keptCount = 0;
  int _uploadedCount = 0;

  Offset _dragOffset = Offset.zero;
  bool _isDragging = false;
  bool _executingDelete = false;

  @override
  void initState() {
    super.initState();
    _initApi();
    _loadDeck();
  }

  @override
  void didUpdateWidget(covariant SwipeReviewScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.config.serverUrl != widget.config.serverUrl ||
        oldWidget.config.deviceToken != widget.config.deviceToken) {
      _initApi();
      if (_mode != SwipeSourceMode.phone) {
        _loadDeck();
      }
    }
  }

  @override
  void dispose() {
    _api?.close();
    super.dispose();
  }

  void _initApi() {
    _api?.close();
    _api = widget.config.isConfigured
        ? ApiClient(
            baseUrl: widget.config.serverUrl,
            token: widget.config.deviceToken,
          )
        : null;
  }

  Future<void> _loadDeck() async {
    setState(() {
      _loading = true;
      _error = null;
      _deck = [];
      _cursorIndex = 0;
      _history.clear();
      _deleteQueue.clear();
      _keptCount = 0;
      _uploadedCount = 0;
      _dragOffset = Offset.zero;
    });

    try {
      if (_mode == SwipeSourceMode.cloud) {
        if (_api == null) {
          setState(() {
            _loading = false;
            _error = 'Hãy kết nối PC ở tab Cài đặt để dọn ảnh trên ổ cứng.';
          });
          return;
        }
        final page = await _api!.fetchMedia(limit: 80);
        final cards = page.items.map((m) {
          final dt = DateTime.tryParse(m.takenAt)?.toLocal();
          final dStr =
              dt != null ? DateFormat('dd/MM/yyyy').format(dt) : m.takenAt;
          return _ReviewCard(
            keyId: 'cloud_${m.id}',
            title: m.fileName,
            subtitle: '$dStr • ${_fmtBytes(m.fileSize)}',
            fileSize: m.fileSize,
            isVideo: m.isVideo,
            cloudMedia: m,
            backedUpOnPc: true,
            matchingCloudId: m.id,
          );
        }).toList();
        if (mounted) {
          setState(() {
            _deck = cards;
            _loading = false;
          });
        }
        return;
      }

      // Phone or Both mode
      final perm = await PhotoManager.requestPermissionExtend();
      if (!perm.hasAccess) {
        setState(() {
          _loading = false;
          _error = 'Chưa được cấp quyền đọc Ảnh & Video trên điện thoại.';
        });
        return;
      }

      final albums = await PhotoManager.getAssetPathList(
        type: RequestType.common,
        hasAll: true,
      );
      final targetAlbum = albums.where((a) => a.isAll).firstOrNull ??
          albums.firstOrNull;
      if (targetAlbum == null) {
        setState(() {
          _loading = false;
          _deck = [];
        });
        return;
      }

      final assets = await targetAlbum.getAssetListPaged(page: 0, size: 80);

      final Map<String, int> cloudIdBySha = {};
      Map<String, String> cache = {};
      if (_mode == SwipeSourceMode.both && _api != null) {
        cache = await _store.loadSyncedCache();
        try {
          String? next;
          for (int p = 0; p < 5; p++) {
            final page = await _api!.fetchMedia(cursor: next, limit: 100);
            for (final m in page.items) {
              cloudIdBySha[m.sha256.toLowerCase()] = m.id;
            }
            next = page.nextCursor;
            if (next == null) break;
          }
        } catch (_) {}
      }

      final cards = <_ReviewCard>[];
      for (final a in assets) {
        final f = await a.originFile ?? await a.file;
        final size = f != null && await f.exists() ? await f.length() : 0;
        final dStr = DateFormat('dd/MM/yyyy').format(a.createDateTime);

        bool backedUp = false;
        int? cloudId;
        if (_mode == SwipeSourceMode.both) {
          final cached = cache[a.id];
          if (cached != null) {
            final parts = cached.split('|');
            if (parts.length >= 3) {
              final sha = parts[2].toLowerCase();
              cloudId = cloudIdBySha[sha];
              backedUp = cloudId != null || parts[2].length == 64;
            }
          }
        }

        cards.add(_ReviewCard(
          keyId: 'local_${a.id}',
          title: a.title ?? 'IMG_${a.id}',
          subtitle: '$dStr • ${_fmtBytes(size)}',
          fileSize: size,
          isVideo: a.type == AssetType.video,
          localAsset: a,
          localAlbum: targetAlbum.isAll ? 'Camera' : targetAlbum.name,
          backedUpOnPc: backedUp,
          matchingCloudId: cloudId,
        ));
      }

      if (mounted) {
        setState(() {
          _deck = cards;
          _loading = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _loading = false;
          _error = 'Lỗi tải dữ liệu: $e';
        });
      }
    }
  }

  _ReviewCard? get _currentCard =>
      _cursorIndex < _deck.length ? _deck[_cursorIndex] : null;

  void _commitKeep() {
    final card = _currentCard;
    if (card == null) return;
    setState(() {
      _history.add(_SwipeDecision(card: card, queuedForDelete: false));
      _keptCount++;
      _cursorIndex++;
      _dragOffset = Offset.zero;
    });
  }

  void _commitQueueDelete() {
    final card = _currentCard;
    if (card == null) return;
    setState(() {
      _history.add(_SwipeDecision(card: card, queuedForDelete: true));
      _deleteQueue.add(card);
      _cursorIndex++;
      _dragOffset = Offset.zero;
    });
  }

  Future<void> _commitSwipeUpUpload() async {
    final card = _currentCard;
    if (card == null || card.localAsset == null) {
      _commitKeep();
      return;
    }
    if (!widget.config.isConfigured) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Chưa kết nối PC để đẩy ảnh lên.')),
      );
      setState(() => _dragOffset = Offset.zero);
      return;
    }

    setState(() {
      _history.add(
          _SwipeDecision(card: card, queuedForDelete: false, uploaded: true));
      _keptCount++;
      _uploadedCount++;
      _cursorIndex++;
      _dragOffset = Offset.zero;
    });

    final ok = await _engine.uploadSingleAsset(
      entity: card.localAsset!,
      config: widget.config,
      albumName: card.localAlbum ?? 'Camera',
    );
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(ok
              ? '☁️ Đã đẩy "${card.title}" lên ổ cứng PC!'
              : 'Lỗi đẩy "${card.title}" lên PC.'),
          duration: const Duration(seconds: 2),
        ),
      );
    }
  }

  void _undo() {
    if (_history.isEmpty || _cursorIndex == 0) return;
    final last = _history.removeLast();
    setState(() {
      _cursorIndex--;
      if (last.queuedForDelete) {
        _deleteQueue.removeWhere((c) => c.keyId == last.card.keyId);
      } else {
        _keptCount = (_keptCount - 1).clamp(0, 999999);
        if (last.uploaded) {
          _uploadedCount = (_uploadedCount - 1).clamp(0, 999999);
        }
      }
      _dragOffset = Offset.zero;
    });
  }

  Future<void> _openConfirmDeleteSheet() async {
    if (_deleteQueue.isEmpty) return;

    final selectedKeys = _deleteQueue.map((e) => e.keyId).toSet();
    bool deleteBothPlaces = _mode == SwipeSourceMode.both;
    bool permanentCloud = false;

    final confirmed = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppTheme.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) {
          final activeItems =
              _deleteQueue.where((e) => selectedKeys.contains(e.keyId)).toList();
          final totalBytes =
              activeItems.fold<int>(0, (sum, e) => sum + e.fileSize);

          return DraggableScrollableSheet(
            expand: false,
            initialChildSize: 0.65,
            maxChildSize: 0.9,
            builder: (ctx, scrollCtrl) => Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 16, 20, 8),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Xác nhận xóa (${activeItems.length} mục)',
                              style: Theme.of(ctx).textTheme.titleMedium,
                            ),
                            Text(
                              'Tiết kiệm khoảng ${_fmtBytes(totalBytes)}',
                              style: const TextStyle(color: AppTheme.cyan),
                            ),
                          ],
                        ),
                      ),
                      IconButton(
                        onPressed: () => Navigator.pop(ctx, false),
                        icon: const Icon(Icons.close),
                      ),
                    ],
                  ),
                ),
                if (_mode == SwipeSourceMode.both)
                  SwitchListTile(
                    title: const Text('Xóa cả trên điện thoại lẫn ổ cứng PC'),
                    subtitle: const Text(
                        'Tắt nếu chỉ muốn xóa trên điện thoại và giữ bản trên PC'),
                    value: deleteBothPlaces,
                    onChanged: (v) => setSheetState(() => deleteBothPlaces = v),
                  ),
                if (_mode == SwipeSourceMode.cloud ||
                    (_mode == SwipeSourceMode.both && deleteBothPlaces))
                  SwitchListTile(
                    title: const Text('Xóa vĩnh viễn trên PC (bỏ qua Thùng rác)'),
                    value: permanentCloud,
                    onChanged: (v) => setSheetState(() => permanentCloud = v),
                  ),
                const Divider(height: 1),
                Expanded(
                  child: ListView.builder(
                    controller: scrollCtrl,
                    itemCount: _deleteQueue.length,
                    itemBuilder: (ctx, i) {
                      final item = _deleteQueue[i];
                      final checked = selectedKeys.contains(item.keyId);
                      return CheckboxListTile(
                        value: checked,
                        onChanged: (v) {
                          setSheetState(() {
                            if (v == true) {
                              selectedKeys.add(item.keyId);
                            } else {
                              selectedKeys.remove(item.keyId);
                            }
                          });
                        },
                        title: Text(item.title,
                            maxLines: 1, overflow: TextOverflow.ellipsis),
                        subtitle: Text(
                          item.backedUpOnPc && _mode == SwipeSourceMode.both
                              ? '${item.subtitle} • Đã có trên PC'
                              : item.subtitle,
                        ),
                      );
                    },
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.all(16),
                  child: FilledButton.icon(
                    style: FilledButton.styleFrom(
                      backgroundColor: AppTheme.danger,
                      minimumSize: const Size.fromHeight(48),
                    ),
                    onPressed: activeItems.isEmpty
                        ? null
                        : () => Navigator.pop(ctx, true),
                    icon: const Icon(Icons.delete_sweep),
                    label: Text('Xóa ${activeItems.length} mục đã chọn'),
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );

    if (confirmed != true) return;

    setState(() => _executingDelete = true);
    try {
      final targets =
          _deleteQueue.where((e) => selectedKeys.contains(e.keyId)).toList();
      final localIds = targets
          .where((e) => e.localAsset != null)
          .map((e) => e.localAsset!.id)
          .toList();
      final cloudIds = targets
          .map((e) => e.matchingCloudId ?? e.cloudMedia?.id)
          .whereType<int>()
          .toList();

      int localDeleted = 0;
      if ((_mode == SwipeSourceMode.phone || _mode == SwipeSourceMode.both) &&
          localIds.isNotEmpty) {
        final deleted = await PhotoManager.editor.deleteWithIds(localIds);
        localDeleted = deleted.length;
      }

      int cloudDeleted = 0;
      if ((_mode == SwipeSourceMode.cloud ||
              (_mode == SwipeSourceMode.both && deleteBothPlaces)) &&
          _api != null &&
          cloudIds.isNotEmpty) {
        cloudDeleted =
            await _api!.batchDelete(cloudIds, permanent: permanentCloud);
      }

      if (mounted) {
        setState(() {
          _deleteQueue.removeWhere((e) => selectedKeys.contains(e.keyId));
        });
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Đã dọn xong! ĐT: $localDeleted mục • PC: $cloudDeleted mục.',
            ),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('Lỗi khi xóa: $e')));
      }
    } finally {
      if (mounted) setState(() => _executingDelete = false);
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
    return '${v.toStringAsFixed(i >= 2 ? 1 : 0)} ${units[i]}';
  }

  @override
  Widget build(BuildContext context) {
    final queueBytes = _deleteQueue.fold<int>(0, (s, e) => s + e.fileSize);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Dọn ảnh nhanh',
            style: TextStyle(fontWeight: FontWeight.w700)),
        actions: [
          if (_deleteQueue.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(right: 10),
              child: FilledButton.icon(
                style: FilledButton.styleFrom(
                  backgroundColor: AppTheme.danger,
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                ),
                onPressed: _executingDelete ? null : _openConfirmDeleteSheet,
                icon: const Icon(Icons.delete_outline, size: 18),
                label: Text('Xóa (${_deleteQueue.length})'),
              ),
            ),
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14),
            child: SegmentedButton<SwipeSourceMode>(
              segments: const [
                ButtonSegment(
                  value: SwipeSourceMode.phone,
                  label: Text('Trên máy'),
                  icon: Icon(Icons.smartphone, size: 16),
                ),
                ButtonSegment(
                  value: SwipeSourceMode.cloud,
                  label: Text('Ổ cứng PC'),
                  icon: Icon(Icons.cloud_outlined, size: 16),
                ),
                ButtonSegment(
                  value: SwipeSourceMode.both,
                  label: Text('Cả 2 nơi'),
                  icon: Icon(Icons.sync_alt, size: 16),
                ),
              ],
              selected: {_mode},
              onSelectionChanged: (s) {
                setState(() => _mode = s.first);
                _loadDeck();
              },
            ),
          ),
          const SizedBox(height: 8),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  'Giữ: $_keptCount${_uploadedCount > 0 ? " • Đẩy PC: $_uploadedCount" : ""}',
                  style: const TextStyle(fontSize: 12, color: Colors.white70),
                ),
                Text(
                  'Chờ xóa: ${_deleteQueue.length} (${_fmtBytes(queueBytes)})',
                  style: TextStyle(
                    fontSize: 12,
                    color: _deleteQueue.isNotEmpty
                        ? AppTheme.danger
                        : Colors.white54,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 8),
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
                                onPressed: _mode == SwipeSourceMode.cloud &&
                                        _api == null
                                    ? widget.onGoToSettings
                                    : _loadDeck,
                                child: Text(_mode == SwipeSourceMode.cloud &&
                                        _api == null
                                    ? 'Đi tới Cài đặt'
                                    : 'Thử lại'),
                              ),
                            ],
                          ),
                        ),
                      )
                    : _currentCard == null
                        ? Center(
                            child: Padding(
                              padding: const EdgeInsets.all(24),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  const Icon(Icons.check_circle_outline,
                                      size: 64, color: AppTheme.success),
                                  const SizedBox(height: 12),
                                  const Text(
                                    'Đã duyệt xong danh sách!',
                                    style: TextStyle(
                                        fontSize: 18,
                                        fontWeight: FontWeight.bold),
                                  ),
                                  const SizedBox(height: 8),
                                  if (_deleteQueue.isNotEmpty)
                                    FilledButton.icon(
                                      style: FilledButton.styleFrom(
                                          backgroundColor: AppTheme.danger),
                                      onPressed: _openConfirmDeleteSheet,
                                      icon: const Icon(Icons.delete_sweep),
                                      label: Text(
                                          'Xác nhận xóa ${_deleteQueue.length} mục'),
                                    ),
                                  const SizedBox(height: 8),
                                  OutlinedButton.icon(
                                    onPressed: _loadDeck,
                                    icon: const Icon(Icons.refresh),
                                    label: const Text('Tải lượt tiếp theo'),
                                  ),
                                ],
                              ),
                            ),
                          )
                        : _buildCardDeck(),
          ),
          if (_currentCard != null) _buildActionRow(),
          const SizedBox(height: 12),
        ],
      ),
    );
  }

  Widget _buildCardDeck() {
    final card = _currentCard!;
    final nextCard =
        _cursorIndex + 1 < _deck.length ? _deck[_cursorIndex + 1] : null;
    final dx = _dragOffset.dx;
    final dy = _dragOffset.dy;
    final angle = (dx / 320) * 0.18;

    String? stampText;
    Color stampColor = Colors.transparent;
    double stampOpacity = 0;

    if (dx > 30) {
      stampText = 'GIỮ LẠI';
      stampColor = AppTheme.success;
      stampOpacity = ((dx - 30) / 90).clamp(0.0, 1.0);
    } else if (dx < -30) {
      stampText = 'XÓA';
      stampColor = AppTheme.danger;
      stampOpacity = ((-dx - 30) / 90).clamp(0.0, 1.0);
    } else if (dy < -40 && card.localAsset != null) {
      stampText = 'ĐẨY LÊN PC';
      stampColor = AppTheme.cyan;
      stampOpacity = ((-dy - 40) / 90).clamp(0.0, 1.0);
    }

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 4),
      child: Stack(
        alignment: Alignment.center,
        children: [
          if (nextCard != null)
            Transform.scale(
              scale: 0.94,
              child: Opacity(
                opacity: 0.65,
                child: _CardSurface(card: nextCard, api: _api),
              ),
            ),
          GestureDetector(
            onPanStart: (_) => setState(() => _isDragging = true),
            onPanUpdate: (d) {
              setState(() => _dragOffset += d.delta);
            },
            onPanEnd: (d) {
              setState(() => _isDragging = false);
              if (_dragOffset.dx > 110) {
                _commitKeep();
              } else if (_dragOffset.dx < -110) {
                _commitQueueDelete();
              } else if (_dragOffset.dy < -110 && card.localAsset != null) {
                _commitSwipeUpUpload();
              } else {
                setState(() => _dragOffset = Offset.zero);
              }
            },
            child: AnimatedContainer(
              duration: _isDragging
                  ? Duration.zero
                  : const Duration(milliseconds: 220),
              curve: Curves.easeOut,
              transform: Matrix4.identity()
                ..translateByDouble(_dragOffset.dx, _dragOffset.dy, 0, 1)
                ..rotateZ(angle),
              child: Stack(
                children: [
                  _CardSurface(
                    card: card,
                    api: _api,
                    glowColor: stampOpacity > 0.1
                        ? stampColor.withValues(alpha: stampOpacity * 0.7)
                        : null,
                  ),
                  if (stampText != null && stampOpacity > 0.05)
                    Positioned(
                      top: 28,
                      left: dx < 0 ? null : 24,
                      right: dx < 0 ? 24 : null,
                      child: Opacity(
                        opacity: stampOpacity,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 14, vertical: 6),
                          decoration: BoxDecoration(
                            color: Colors.black.withValues(alpha: 0.55),
                            border: Border.all(color: stampColor, width: 3),
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Text(
                            stampText,
                            style: TextStyle(
                              color: stampColor,
                              fontSize: 22,
                              fontWeight: FontWeight.w900,
                              letterSpacing: 1.5,
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildActionRow() {
    final canUpload = _currentCard?.localAsset != null;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 6),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceEvenly,
        children: [
          _CircleSwipeButton(
            icon: Icons.close_rounded,
            color: AppTheme.danger,
            size: 60,
            onTap: _commitQueueDelete,
            tooltip: 'Vuốt trái: Xóa',
          ),
          _CircleSwipeButton(
            icon: Icons.undo_rounded,
            color: Colors.amberAccent,
            size: 46,
            onTap: _history.isEmpty ? null : _undo,
            tooltip: 'Hoàn tác',
          ),
          if (canUpload)
            _CircleSwipeButton(
              icon: Icons.cloud_upload_rounded,
              color: AppTheme.cyan,
              size: 46,
              onTap: _commitSwipeUpUpload,
              tooltip: 'Vuốt lên: Đẩy lên PC',
            ),
          _CircleSwipeButton(
            icon: Icons.favorite_rounded,
            color: AppTheme.success,
            size: 60,
            onTap: _commitKeep,
            tooltip: 'Vuốt phải: Giữ',
          ),
        ],
      ),
    );
  }
}

class _CircleSwipeButton extends StatelessWidget {
  final IconData icon;
  final Color color;
  final double size;
  final VoidCallback? onTap;
  final String tooltip;

  const _CircleSwipeButton({
    required this.icon,
    required this.color,
    required this.size,
    required this.onTap,
    required this.tooltip,
  });

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: Material(
        color: AppTheme.surface2,
        shape: CircleBorder(
          side: BorderSide(
            color: onTap == null
                ? Colors.white12
                : color.withValues(alpha: 0.5),
            width: 1.5,
          ),
        ),
        child: InkWell(
          onTap: onTap,
          customBorder: const CircleBorder(),
          child: SizedBox(
            width: size,
            height: size,
            child: Icon(
              icon,
              color: onTap == null ? Colors.white24 : color,
              size: size * 0.48,
            ),
          ),
        ),
      ),
    );
  }
}

class _CardSurface extends StatelessWidget {
  final _ReviewCard card;
  final ApiClient? api;
  final Color? glowColor;

  const _CardSurface({
    required this.card,
    required this.api,
    this.glowColor,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      height: double.infinity,
      decoration: BoxDecoration(
        color: AppTheme.surface,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(
          color: glowColor ?? Colors.white.withValues(alpha: 0.12),
          width: glowColor != null ? 3 : 1,
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.45),
            blurRadius: 18,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      clipBehavior: Clip.antiAlias,
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (card.cloudMedia != null && api != null)
            CachedNetworkImage(
              imageUrl: card.cloudMedia!.isVideo
                  ? api!.thumbUrl(card.cloudMedia!.id)
                  : api!.fileUrl(card.cloudMedia!.id),
              httpHeaders: api!.authHeaders,
              fit: BoxFit.cover,
              placeholder: (_, _) =>
                  const Center(child: CircularProgressIndicator()),
              errorWidget: (_, _, _) =>
                  const Center(child: Icon(Icons.broken_image, size: 48)),
            )
          else if (card.localAsset != null)
            _LocalAssetPreview(asset: card.localAsset!)
          else
            const Center(child: Icon(Icons.image, size: 48)),

          // Top status pill
          Positioned(
            top: 12,
            left: 12,
            right: 12,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.62),
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        card.backedUpOnPc
                            ? Icons.cloud_done
                            : Icons.smartphone,
                        size: 14,
                        color: card.backedUpOnPc
                            ? AppTheme.cyan
                            : Colors.amberAccent,
                      ),
                      const SizedBox(width: 5),
                      Text(
                        card.backedUpOnPc ? 'Đã lưu trên PC' : 'Chỉ trên máy',
                        style: const TextStyle(
                            color: Colors.white, fontSize: 11),
                      ),
                    ],
                  ),
                ),
                if (card.isVideo)
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.62),
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: const Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.videocam, size: 14, color: Colors.white),
                        SizedBox(width: 4),
                        Text('Video',
                            style:
                                TextStyle(color: Colors.white, fontSize: 11)),
                      ],
                    ),
                  ),
              ],
            ),
          ),

          // Bottom gradient metadata
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: Container(
              padding: const EdgeInsets.fromLTRB(16, 34, 16, 14),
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
                    card.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.w700,
                      fontSize: 16,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    '${card.subtitle}  •  ← Xóa  |  ↑ Đẩy PC  |  → Giữ',
                    style: const TextStyle(color: Colors.white70, fontSize: 12),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _LocalAssetPreview extends StatefulWidget {
  final AssetEntity asset;

  const _LocalAssetPreview({required this.asset});

  @override
  State<_LocalAssetPreview> createState() => _LocalAssetPreviewState();
}

class _LocalAssetPreviewState extends State<_LocalAssetPreview> {
  Future<Uint8List?>? _future;

  @override
  void initState() {
    super.initState();
    _future = widget.asset.thumbnailDataWithSize(
      const ThumbnailSize(900, 1200),
      quality: 85,
    );
  }

  @override
  void didUpdateWidget(covariant _LocalAssetPreview oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.asset.id != widget.asset.id) {
      _future = widget.asset.thumbnailDataWithSize(
        const ThumbnailSize(900, 1200),
        quality: 85,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<Uint8List?>(
      future: _future,
      builder: (ctx, snap) {
        if (snap.connectionState == ConnectionState.waiting) {
          return const Center(child: CircularProgressIndicator());
        }
        final bytes = snap.data;
        if (bytes == null) {
          return const Center(child: Icon(Icons.broken_image, size: 48));
        }
        return Image.memory(bytes, fit: BoxFit.cover);
      },
    );
  }
}
