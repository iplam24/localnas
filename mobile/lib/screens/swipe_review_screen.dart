import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:photo_manager/photo_manager.dart';

import '../models/app_config.dart';
import '../models/media_item.dart';
import '../services/api_client.dart';
import '../services/config_store.dart';
import '../services/live_cloud_store.dart';
import '../services/sync_engine.dart';
import '../theme/app_theme.dart';
import '../widgets/zoomable_image.dart';

enum SwipeSourceMode { phone, cloud, both }

enum _SwipeAction { keep, delete, upload }

class _ReviewCard {
  final String keyId;
  final String title;
  final String subtitle;
  int fileSize;
  final bool isVideo;
  final AssetEntity? localAsset;
  final String? localAlbum;
  final MediaItemModel? cloudMedia;
  bool backedUpOnPc;
  int? matchingCloudId;
  final String? cachedSha256;

  _ReviewCard({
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
    this.cachedSha256,
  });
}

class _SwipeDecision {
  final _ReviewCard card;
  final _SwipeAction action;
  final Offset exitOffset;

  const _SwipeDecision({
    required this.card,
    required this.action,
    required this.exitOffset,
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

class _SwipeReviewScreenState extends State<SwipeReviewScreen>
    with SingleTickerProviderStateMixin {
  final ConfigStore _store = ConfigStore();
  final SyncEngine _engine = SyncEngine();

  final ValueNotifier<Offset> _dragOffset = ValueNotifier<Offset>(Offset.zero);
  late final AnimationController _animCtrl;
  Animation<Offset>? _offsetAnim;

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

  bool _isAnimating = false;
  bool _crossedThreshold = false;
  bool _executingDelete = false;

  // Bounded 2-stage thumbnail memory cache for local assets (instant micro -> crisp preview)
  final Map<String, Uint8List> _decodedThumbMemory = {};
  final Set<String> _hiResDone = {};
  final Set<String> _decodingInFlight = {};

  // Fast incremental & realtime pagination state for local MediaStore
  AssetPathEntity? _activeLocalAlbum;
  int _localNextStart = 0;
  bool _hasMoreLocal = false;
  bool _streamingLocal = false;
  int _loadGeneration = 0;
  Map<String, String> _localSyncedCache = {};
  final Map<String, int> _cloudIdBySha = {};

  String? _cloudNextCursor;
  bool _loadingMoreCloud = false;
  Timer? _cloudPrecacheTimer;
  int _activeLocalDecodes = 0;
  static const int _maxConcurrentLocalDecodes = 2;

  @override
  void initState() {
    super.initState();
    _animCtrl = AnimationController(vsync: this);
    _animCtrl.addListener(() {
      final anim = _offsetAnim;
      if (anim != null) {
        _dragOffset.value = anim.value;
      }
    });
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
    _cloudPrecacheTimer?.cancel();
    _animCtrl.dispose();
    _dragOffset.dispose();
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
    _cloudPrecacheTimer?.cancel();
    _animCtrl.stop();
    _dragOffset.value = Offset.zero;
    _isAnimating = false;
    _crossedThreshold = false;

    final gen = ++_loadGeneration;
    setState(() {
      _loading = true;
      _error = null;
      _deck = [];
      _cursorIndex = 0;
      _history.clear();
      _deleteQueue.clear();
      _keptCount = 0;
      _uploadedCount = 0;
      _decodedThumbMemory.clear();
      _hiResDone.clear();
      _decodingInFlight.clear();
      _activeLocalAlbum = null;
      _localNextStart = 0;
      _hasMoreLocal = false;
      _streamingLocal = false;
      _cloudIdBySha.clear();
      _cloudNextCursor = null;
      _loadingMoreCloud = false;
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
        final page = await _api!.fetchMedia(limit: 40);
        if (!mounted || gen != _loadGeneration) return;
        _cloudNextCursor = page.nextCursor;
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
          _preloadAround(0);
        }
        return;
      }

      // Phone or Both mode: single fast onlyAll query + initial 25 items in parallel
      final perm = await PhotoManager.requestPermissionExtend();
      if (!perm.hasAccess) {
        setState(() {
          _loading = false;
          _error = 'Chưa được cấp quyền đọc Ảnh & Video trên điện thoại.';
        });
        return;
      }

      final fastResults = await Future.wait([
        PhotoManager.getAssetPathList(
          type: RequestType.common,
          hasAll: true,
          onlyAll: true,
        ),
        _store.loadSyncedCache(),
      ]);

      final albums = fastResults[0] as List<AssetPathEntity>;
      _localSyncedCache = fastResults[1] as Map<String, String>;

      final targetAlbum = albums.firstOrNull;
      if (targetAlbum == null) {
        setState(() {
          _loading = false;
          _deck = [];
        });
        return;
      }

      _activeLocalAlbum = targetAlbum;
      // Fetch tiny initial slice (8 items) for <150ms first paint, then stream remaining items realtime!
      final firstAssets = await targetAlbum.getAssetListRange(start: 0, end: 8);
      if (!mounted || gen != _loadGeneration) return;

      _localNextStart = firstAssets.length;
      _hasMoreLocal = firstAssets.length == 8;

      final cards = _buildLocalCards(
        firstAssets,
        targetAlbum.isAll ? 'Camera' : targetAlbum.name,
      );

      if (mounted) {
        setState(() {
          _deck = cards;
          _loading = false;
        });
        _preloadAround(0);
        if (_hasMoreLocal) {
          _streamMoreLocalInBackground(gen);
        }
        if (_mode == SwipeSourceMode.both && _api != null) {
          _hydrateCloudIdsInBackground();
        }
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

  List<_ReviewCard> _buildLocalCards(List<AssetEntity> assets, String albumName) {
    final cards = <_ReviewCard>[];
    for (final a in assets) {
      int size = 0;
      bool backedUp = false;
      int? cloudId;
      String? sha;

      final cached = _localSyncedCache[a.id];
      if (cached != null) {
        final parts = cached.split('|');
        if (parts.length >= 2) {
          size = int.tryParse(parts[1]) ?? 0;
        }
        if (parts.length >= 3 && parts[2].length == 64) {
          sha = parts[2].toLowerCase();
          cloudId = _cloudIdBySha[sha];
          backedUp = true;
        }
      }

      final dStr = DateFormat('dd/MM/yyyy').format(a.createDateTime);
      final sizePart = size > 0 ? ' • ${_fmtBytes(size)}' : '';
      cards.add(_ReviewCard(
        keyId: 'local_${a.id}',
        title: a.title ?? 'IMG_${a.id}',
        subtitle: '$dStr$sizePart',
        fileSize: size,
        isVideo: a.type == AssetType.video,
        localAsset: a,
        localAlbum: albumName,
        backedUpOnPc: backedUp,
        matchingCloudId: cloudId,
        cachedSha256: sha,
      ));
    }
    return cards;
  }

  Future<void> _loadMoreCloudInBackground(int gen) async {
    if (_mode != SwipeSourceMode.cloud ||
        _api == null ||
        _cloudNextCursor == null ||
        _loadingMoreCloud) {
      return;
    }
    _loadingMoreCloud = true;
    try {
      final page = await _api!.fetchMedia(
        cursor: _cloudNextCursor,
        limit: 30,
      );
      if (!mounted || gen != _loadGeneration || _mode != SwipeSourceMode.cloud) {
        return;
      }
      _cloudNextCursor = page.nextCursor;
      final more = page.items.map((m) {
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
      if (more.isNotEmpty) {
        setState(() => _deck.addAll(more));
      }
    } catch (_) {
    } finally {
      _loadingMoreCloud = false;
    }
  }

  Future<void> _hydrateCloudIdsInBackground() async {
    if (_api == null) return;
    try {
      String? next;
      for (int p = 0; p < 2; p++) {
        if (!mounted || _mode != SwipeSourceMode.both) return;
        final page = await _api!.fetchMedia(cursor: next, limit: 60);
        for (final m in page.items) {
          _cloudIdBySha[m.sha256.toLowerCase()] = m.id;
        }
        next = page.nextCursor;
        if (next == null) break;
        await Future<void>.delayed(const Duration(milliseconds: 120));
      }
      if (!mounted || _mode != SwipeSourceMode.both) return;
      bool changed = false;
      for (final card in _deck) {
        if (card.cachedSha256 != null && card.matchingCloudId == null) {
          final cid = _cloudIdBySha[card.cachedSha256!];
          if (cid != null) {
            card.matchingCloudId = cid;
            card.backedUpOnPc = true;
            changed = true;
          }
        }
      }
      if (changed && mounted) setState(() {});
    } catch (_) {}
  }

  Future<void> _streamMoreLocalInBackground(int gen) async {
    if (_mode == SwipeSourceMode.cloud ||
        !_hasMoreLocal ||
        _streamingLocal ||
        _activeLocalAlbum == null) {
      return;
    }
    _streamingLocal = true;
    try {
      while (mounted &&
          gen == _loadGeneration &&
          _hasMoreLocal &&
          _deck.length < _cursorIndex + 24) {
        const chunkSize = 16;
        final nextEnd = _localNextStart + chunkSize;
        final assets = await _activeLocalAlbum!
            .getAssetListRange(start: _localNextStart, end: nextEnd);
        if (!mounted || gen != _loadGeneration) return;
        if (assets.isEmpty) {
          _hasMoreLocal = false;
          break;
        }
        _localNextStart += assets.length;
        _hasMoreLocal = assets.length == chunkSize;
        final more = _buildLocalCards(
          assets,
          _activeLocalAlbum!.isAll ? 'Camera' : _activeLocalAlbum!.name,
        );
        if (more.isNotEmpty) {
          for (final c in more) {
            if (c.cachedSha256 != null && c.matchingCloudId == null) {
              final cid = _cloudIdBySha[c.cachedSha256!];
              if (cid != null) {
                c.matchingCloudId = cid;
                c.backedUpOnPc = true;
              }
            }
          }
          final prevLen = _deck.length;
          setState(() => _deck.addAll(more));
          if (prevLen < _cursorIndex + 3) {
            _preloadAround(_cursorIndex);
          }
        }
      }
    } catch (_) {
    } finally {
      _streamingLocal = false;
      if (mounted && gen == _loadGeneration) {
        setState(() {});
      }
    }
  }

  void _preloadAround(int index) {
    // Evict old thumbnails behind cursor to keep RAM lean
    if (index > 2) {
      for (int i = 0; i < index - 2 && i < _deck.length; i++) {
        _decodedThumbMemory.remove(_deck[i].keyId);
        _hiResDone.remove(_deck[i].keyId);
      }
    }
    if (_decodedThumbMemory.length > 8) {
      final keepKeys = <String>{};
      final keepStart = (index - 1).clamp(0, _deck.length);
      final keepEnd = (index + 3).clamp(0, _deck.length);
      for (int i = keepStart; i < keepEnd; i++) {
        keepKeys.add(_deck[i].keyId);
      }
      _decodedThumbMemory.removeWhere((k, _) => !keepKeys.contains(k));
      _hiResDone.removeWhere((k) => !keepKeys.contains(k));
    }

    _cloudPrecacheTimer?.cancel();
    final end = (index + 3).clamp(0, _deck.length);
    for (int i = index; i < end; i++) {
      final c = _deck[i];
      if (c.localAsset != null) {
        _ensureLocalThumb(c, isTopCard: i == index);
      } else if (c.cloudMedia != null && _api != null && mounted && i > index) {
        precacheImage(
          ResizeImage(
            CachedNetworkImageProvider(
              _api!.thumbUrl(c.cloudMedia!.id),
              headers: _api!.authHeaders,
            ),
            width: 480,
          ),
          context,
        );
      }
    }

    if (index + 1 < _deck.length && _api != null && mounted) {
      final next = _deck[index + 1];
      if (next.cloudMedia != null && !next.cloudMedia!.isVideo) {
        _cloudPrecacheTimer = Timer(const Duration(milliseconds: 220), () {
          if (!mounted || _api == null || _cursorIndex != index) return;
          precacheImage(
            ResizeImage(
              CachedNetworkImageProvider(
                _api!.fileUrl(next.cloudMedia!.id),
                headers: _api!.authHeaders,
              ),
              width: 1080,
            ),
            context,
          );
        });
      }
    }
  }

  Future<void> _ensureLocalThumb(
    _ReviewCard card, {
    required bool isTopCard,
  }) async {
    if (card.localAsset == null) return;
    if (_hiResDone.contains(card.keyId) || _decodingInFlight.contains(card.keyId)) {
      return;
    }
    if (_activeLocalDecodes >= _maxConcurrentLocalDecodes && !isTopCard) {
      return;
    }
    _decodingInFlight.add(card.keyId);
    _activeLocalDecodes++;
    try {
      if (isTopCard && !_decodedThumbMemory.containsKey(card.keyId)) {
        // Stage 1: Instant micro-thumb from Android MediaStore cache
        final fastBytes = await card.localAsset!.thumbnailDataWithSize(
          const ThumbnailSize.square(200),
          quality: 65,
        );
        if (fastBytes != null && mounted) {
          _decodedThumbMemory[card.keyId] = fastBytes;
          final idx = _deck.indexWhere((d) => d.keyId == card.keyId);
          if (idx >= _cursorIndex && idx < _cursorIndex + 3 && mounted) {
            setState(() {});
          }
        }
      }

      if (!mounted) return;
      final hdBytes = await card.localAsset!.thumbnailDataWithSize(
        isTopCard ? const ThumbnailSize(640, 854) : const ThumbnailSize(540, 720),
        quality: isTopCard ? 80 : 78,
      );
      if (hdBytes != null && mounted) {
        _decodedThumbMemory[card.keyId] = hdBytes;
        _hiResDone.add(card.keyId);
        final idx = _deck.indexWhere((d) => d.keyId == card.keyId);
        if (idx >= _cursorIndex && idx < _cursorIndex + 3 && mounted) {
          setState(() {});
        }
      }
    } catch (_) {
      // Ignore single thumb decode failure
    } finally {
      _decodingInFlight.remove(card.keyId);
      if (_activeLocalDecodes > 0) {
        _activeLocalDecodes--;
      }
      if (mounted && _activeLocalDecodes < _maxConcurrentLocalDecodes) {
        final end = (_cursorIndex + 3).clamp(0, _deck.length);
        for (int i = _cursorIndex; i < end; i++) {
          final next = _deck[i];
          if (next.localAsset != null &&
              !_hiResDone.contains(next.keyId) &&
              !_decodingInFlight.contains(next.keyId)) {
            _ensureLocalThumb(next, isTopCard: i == _cursorIndex);
            break;
          }
        }
      }
    }
  }

  Future<void> _resolveLazyFileSize(_ReviewCard card) async {
    if (card.fileSize > 0 || card.localAsset == null) return;
    try {
      final f = await card.localAsset!.file ?? await card.localAsset!.originFile;
      if (f != null && await f.exists()) {
        final len = await f.length();
        if (len > 0 && mounted) {
          setState(() => card.fileSize = len);
        }
      }
    } catch (_) {}
  }

  _ReviewCard? get _currentCard =>
      _cursorIndex < _deck.length ? _deck[_cursorIndex] : null;

  Future<void> _animateOffsetTo(
    Offset target, {
    required Duration duration,
    required Curve curve,
  }) async {
    _animCtrl.stop();
    _animCtrl.duration = duration;
    _offsetAnim = Tween<Offset>(
      begin: _dragOffset.value,
      end: target,
    ).animate(CurvedAnimation(parent: _animCtrl, curve: curve));
    _animCtrl.reset();
    await _animCtrl.forward();
  }

  void _onPanStart(DragStartDetails details) {
    if (_isAnimating || _currentCard == null) return;
    _animCtrl.stop();
    _crossedThreshold = false;
  }

  void _onPanUpdate(DragUpdateDetails details) {
    if (_isAnimating || _currentCard == null) return;
    final next = _dragOffset.value + details.delta;
    _dragOffset.value = next;

    final screenW = MediaQuery.sizeOf(context).width;
    final canUpload = _currentCard!.localAsset != null;
    final crossed = next.dx.abs() > screenW * 0.24 ||
        (canUpload && next.dy < -110);
    if (crossed && !_crossedThreshold) {
      _crossedThreshold = true;
      HapticFeedback.selectionClick();
    } else if (!crossed && _crossedThreshold) {
      _crossedThreshold = false;
    }
  }

  Future<void> _onPanEnd(DragEndDetails details) async {
    final card = _currentCard;
    if (_isAnimating || card == null) return;

    final size = MediaQuery.sizeOf(context);
    final screenW = size.width;
    final screenH = size.height;
    final cur = _dragOffset.value;
    final vx = details.velocity.pixelsPerSecond.dx;
    final vy = details.velocity.pixelsPerSecond.dy;

    if (cur.dx > screenW * 0.24 || (vx > 550 && cur.dx > 20)) {
      final exit = Offset(
        screenW * 1.45,
        cur.dy + (vy * 0.12).clamp(-180.0, 180.0),
      );
      await _commitFlyOff(card, _SwipeAction.keep, exit,
          curve: Curves.easeOutCubic, duration: const Duration(milliseconds: 220));
    } else if (cur.dx < -screenW * 0.24 || (vx < -550 && cur.dx < -20)) {
      final exit = Offset(
        -screenW * 1.45,
        cur.dy + (vy * 0.12).clamp(-180.0, 180.0),
      );
      await _commitFlyOff(card, _SwipeAction.delete, exit,
          curve: Curves.easeOutCubic, duration: const Duration(milliseconds: 220));
    } else if (card.localAsset != null &&
        (cur.dy < -110 || (vy < -650 && cur.dy < -25))) {
      final exit = Offset(cur.dx * 0.4, -screenH * 1.15);
      await _commitFlyOff(card, _SwipeAction.upload, exit,
          curve: Curves.easeOutCubic, duration: const Duration(milliseconds: 230));
    } else {
      _isAnimating = true;
      await _animateOffsetTo(
        Offset.zero,
        duration: const Duration(milliseconds: 300),
        curve: Curves.easeOutBack,
      );
      _isAnimating = false;
    }
  }

  Future<void> _triggerButtonAction(_SwipeAction action) async {
    final card = _currentCard;
    if (_isAnimating || card == null) return;
    final size = MediaQuery.sizeOf(context);
    late final Offset exit;
    switch (action) {
      case _SwipeAction.keep:
        exit = Offset(size.width * 1.45, 40);
      case _SwipeAction.delete:
        exit = Offset(-size.width * 1.45, 40);
      case _SwipeAction.upload:
        if (card.localAsset == null) return;
        exit = Offset(0, -size.height * 1.15);
    }
    await _commitFlyOff(
      card,
      action,
      exit,
      curve: Curves.easeInOutCubic,
      duration: const Duration(milliseconds: 240),
    );
  }

  Future<void> _commitFlyOff(
    _ReviewCard card,
    _SwipeAction action,
    Offset exitTarget, {
    required Curve curve,
    required Duration duration,
  }) async {
    if (action == _SwipeAction.upload && !widget.config.isConfigured) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Chưa kết nối PC để đẩy ảnh lên.')),
      );
      _isAnimating = true;
      await _animateOffsetTo(
        Offset.zero,
        duration: const Duration(milliseconds: 260),
        curve: Curves.easeOutBack,
      );
      _isAnimating = false;
      return;
    }

    _isAnimating = true;
    HapticFeedback.lightImpact();

    await _animateOffsetTo(exitTarget, duration: duration, curve: curve);
    if (!mounted) return;

    _dragOffset.value = Offset.zero;
    setState(() {
      _history.add(
        _SwipeDecision(card: card, action: action, exitOffset: exitTarget),
      );
      switch (action) {
        case _SwipeAction.keep:
          _keptCount++;
        case _SwipeAction.delete:
          _deleteQueue.add(card);
        case _SwipeAction.upload:
          _keptCount++;
          _uploadedCount++;
      }
      _cursorIndex++;
      _isAnimating = false;
    });

    if (action == _SwipeAction.delete) {
      _resolveLazyFileSize(card);
    } else if (action == _SwipeAction.upload && card.localAsset != null) {
      _engine
          .uploadSingleAsset(
            entity: card.localAsset!,
            config: widget.config,
            albumName: card.localAlbum ?? 'Camera',
          )
          .then((ok) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(ok
                ? '☁️ Đã đẩy "${card.title}" lên ổ cứng PC!'
                : 'Lỗi đẩy "${card.title}" lên PC.'),
            duration: const Duration(seconds: 2),
          ),
        );
      });
    }

    _preloadAround(_cursorIndex);
    if (_hasMoreLocal && _deck.length < _cursorIndex + 12) {
      _streamMoreLocalInBackground(_loadGeneration);
    }
    if (_mode == SwipeSourceMode.cloud &&
        _cloudNextCursor != null &&
        _deck.length < _cursorIndex + 10) {
      _loadMoreCloudInBackground(_loadGeneration);
    }
  }

  void _openZoomViewer(_ReviewCard card) {
    final thumbBytes = _decodedThumbMemory[card.keyId];
    Navigator.of(context).push(
      PageRouteBuilder<void>(
        opaque: false,
        pageBuilder: (_, _, _) => FullscreenZoomViewer(
          title: card.title,
          subtitle: card.subtitle,
          localAsset: card.localAsset,
          networkUrl: card.cloudMedia != null && _api != null
              ? (card.cloudMedia!.isVideo
                  ? _api!.thumbUrl(card.cloudMedia!.id)
                  : _api!.fileUrl(card.cloudMedia!.id))
              : null,
          networkHeaders: _api?.authHeaders,
          placeholder: thumbBytes != null
              ? Image.memory(thumbBytes, fit: BoxFit.contain)
              : null,
        ),
        transitionsBuilder: (_, anim, _, child) =>
            FadeTransition(opacity: anim, child: child),
      ),
    );
  }

  Future<void> _undo() async {
    if (_isAnimating || _history.isEmpty || _cursorIndex == 0) return;
    _isAnimating = true;
    final last = _history.removeLast();

    _dragOffset.value = last.exitOffset;
    setState(() {
      _cursorIndex--;
      switch (last.action) {
        case _SwipeAction.keep:
          _keptCount = (_keptCount - 1).clamp(0, 999999);
        case _SwipeAction.delete:
          _deleteQueue.removeWhere((c) => c.keyId == last.card.keyId);
        case _SwipeAction.upload:
          _keptCount = (_keptCount - 1).clamp(0, 999999);
          _uploadedCount = (_uploadedCount - 1).clamp(0, 999999);
      }
    });

    await _animateOffsetTo(
      Offset.zero,
      duration: const Duration(milliseconds: 240),
      curve: Curves.easeOutCubic,
    );
    _isAnimating = false;
  }

  Future<void> _openConfirmDeleteSheet() async {
    if (_deleteQueue.isEmpty) return;

    // Resolve any pending file sizes before showing confirmation sheet
    for (final card in _deleteQueue) {
      if (card.fileSize == 0 && card.localAsset != null) {
        await _resolveLazyFileSize(card);
      }
    }
    if (!mounted) return;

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
                              totalBytes > 0
                                  ? 'Tiết kiệm khoảng ${_fmtBytes(totalBytes)}'
                                  : '${activeItems.length} mục chờ xóa',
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
                      final sizeText =
                          item.fileSize > 0 ? ' • ${_fmtBytes(item.fileSize)}' : '';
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
                              ? '${item.subtitle}$sizeText • Đã có trên PC'
                              : '${item.subtitle}$sizeText',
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
        final cloudItems = targets
            .map((e) => e.cloudMedia)
            .whereType<MediaItemModel>()
            .toList();
        if (cloudItems.isNotEmpty) {
          LiveCloudStore.instance
              .recordBatchDelete(cloudItems, permanent: permanentCloud);
        }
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
          const SizedBox(height: 6),
          if (_streamingLocal)
            const LinearProgressIndicator(minHeight: 2),
          const SizedBox(height: 4),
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
                  queueBytes > 0
                      ? 'Chờ xóa: ${_deleteQueue.length} (${_fmtBytes(queueBytes)})'
                      : 'Chờ xóa: ${_deleteQueue.length}',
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
          const SizedBox(height: 6),
          if (_streamingLocal)
            const LinearProgressIndicator(minHeight: 2),
          const SizedBox(height: 4),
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
                                  const SizedBox(height: 6),
          if (_streamingLocal)
            const LinearProgressIndicator(minHeight: 2),
          const SizedBox(height: 4),
                                  if (_deleteQueue.isNotEmpty)
                                    FilledButton.icon(
                                      style: FilledButton.styleFrom(
                                          backgroundColor: AppTheme.danger),
                                      onPressed: _openConfirmDeleteSheet,
                                      icon: const Icon(Icons.delete_sweep),
                                      label: Text(
                                          'Xác nhận xóa ${_deleteQueue.length} mục'),
                                    ),
                                  const SizedBox(height: 6),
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
    final thirdCard =
        _cursorIndex + 2 < _deck.length ? _deck[_cursorIndex + 2] : null;

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 4),
      child: Stack(
        alignment: Alignment.center,
        children: [
          // 3rd card at the back
          if (thirdCard != null)
            Transform.translate(
              offset: const Offset(0, 24),
              child: Transform.scale(
                scale: 0.87,
                child: Opacity(
                  opacity: 0.5,
                  child: RepaintBoundary(
                    child: _CardSurface(
                      key: ValueKey(thirdCard.keyId),
                      card: thirdCard,
                      api: _api,
                      predecodedBytes: _decodedThumbMemory[thirdCard.keyId],
                    ),
                  ),
                ),
              ),
            ),

          // 2nd card: smoothly rises & scales up as top card drags away
          if (nextCard != null)
            ValueListenableBuilder<Offset>(
              valueListenable: _dragOffset,
              builder: (ctx, offset, child) {
                final progress = (offset.distance / 160.0).clamp(0.0, 1.0);
                final scale = 0.93 + (0.07 * progress);
                final dy = 16.0 * (1.0 - progress);
                final opacity = 0.78 + (0.22 * progress);
                return Transform.translate(
                  offset: Offset(0, dy),
                  child: Transform.scale(
                    scale: scale,
                    child: Opacity(opacity: opacity, child: child),
                  ),
                );
              },
              child: RepaintBoundary(
                child: _CardSurface(
                  key: ValueKey(nextCard.keyId),
                  card: nextCard,
                  api: _api,
                  predecodedBytes: _decodedThumbMemory[nextCard.keyId],
                ),
              ),
            ),

          // Top interactive card: zero setState during drag/fly-off! Tap to Zoom!
          GestureDetector(
            onTap: () => _openZoomViewer(card),
            onPanStart: _onPanStart,
            onPanUpdate: _onPanUpdate,
            onPanEnd: _onPanEnd,
            child: ValueListenableBuilder<Offset>(
              valueListenable: _dragOffset,
              builder: (ctx, offset, child) {
                final screenW = MediaQuery.sizeOf(ctx).width;
                final angle = (offset.dx / (screenW * 1.6)).clamp(-0.35, 0.35);

                String? stampText;
                Color stampColor = Colors.transparent;
                double stampOpacity = 0;

                if (offset.dx > 28) {
                  stampText = 'GIỮ LẠI';
                  stampColor = AppTheme.success;
                  stampOpacity = ((offset.dx - 28) / 85).clamp(0.0, 1.0);
                } else if (offset.dx < -28) {
                  stampText = 'XÓA';
                  stampColor = AppTheme.danger;
                  stampOpacity = ((-offset.dx - 28) / 85).clamp(0.0, 1.0);
                } else if (offset.dy < -36 && card.localAsset != null) {
                  stampText = 'ĐẨY LÊN PC';
                  stampColor = AppTheme.cyan;
                  stampOpacity = ((-offset.dy - 36) / 85).clamp(0.0, 1.0);
                }

                return Transform.translate(
                  offset: offset,
                  child: Transform.rotate(
                    angle: angle,
                    alignment: Alignment.bottomCenter,
                    child: Stack(
                      children: [
                        child!,
                        if (stampOpacity > 0.04)
                          Positioned.fill(
                            child: IgnorePointer(
                              child: DecoratedBox(
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(24),
                                  border: Border.all(
                                    color: stampColor.withValues(
                                        alpha: stampOpacity * 0.85),
                                    width: 3.5,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        if (stampText != null && stampOpacity > 0.04)
                          Positioned(
                            top: 28,
                            left: offset.dx < 0 ? null : 24,
                            right: offset.dx < 0 ? 24 : null,
                            child: IgnorePointer(
                              child: Opacity(
                                opacity: stampOpacity,
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 14, vertical: 6),
                                  decoration: BoxDecoration(
                                    color: Colors.black.withValues(alpha: 0.6),
                                    border:
                                        Border.all(color: stampColor, width: 3),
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
                          ),
                      ],
                    ),
                  ),
                );
              },
              child: RepaintBoundary(
                child: _CardSurface(
                  key: ValueKey(card.keyId),
                  card: card,
                  api: _api,
                  predecodedBytes: _decodedThumbMemory[card.keyId],
                  onZoomTap: () => _openZoomViewer(card),
                  isTopCard: true,
                ),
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
            onTap: () => _triggerButtonAction(_SwipeAction.delete),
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
              onTap: () => _triggerButtonAction(_SwipeAction.upload),
              tooltip: 'Vuốt lên: Đẩy lên PC',
            ),
          _CircleSwipeButton(
            icon: Icons.favorite_rounded,
            color: AppTheme.success,
            size: 60,
            onTap: () => _triggerButtonAction(_SwipeAction.keep),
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
  final Uint8List? predecodedBytes;
  final VoidCallback? onZoomTap;
  final bool isTopCard;

  const _CardSurface({
    super.key,
    required this.card,
    required this.api,
    this.predecodedBytes,
    this.onZoomTap,
    this.isTopCard = false,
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
          color: Colors.white.withValues(alpha: 0.12),
          width: 1,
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
            (!isTopCard || card.cloudMedia!.isVideo)
                ? CachedNetworkImage(
                    imageUrl: api!.thumbUrl(card.cloudMedia!.id),
                    httpHeaders: api!.authHeaders,
                    fit: BoxFit.cover,
                    memCacheWidth: 480,
                    fadeInDuration: const Duration(milliseconds: 100),
                    placeholder: (_, _) =>
                        const Center(child: CircularProgressIndicator()),
                    errorWidget: (_, _, _) =>
                        const Center(child: Icon(Icons.broken_image, size: 48)),
                  )
                : CachedNetworkImage(
                    imageUrl: api!.fileUrl(card.cloudMedia!.id),
                    httpHeaders: api!.authHeaders,
                    fit: BoxFit.cover,
                    memCacheWidth: 1080,
                    fadeInDuration: const Duration(milliseconds: 100),
                    placeholder: (_, _) => CachedNetworkImage(
                      imageUrl: api!.thumbUrl(card.cloudMedia!.id),
                      httpHeaders: api!.authHeaders,
                      fit: BoxFit.cover,
                      memCacheWidth: 480,
                    ),
                    errorWidget: (_, _, _) =>
                        const Center(child: Icon(Icons.broken_image, size: 48)),
                  )
          else if (predecodedBytes != null)
            Image.memory(
              predecodedBytes!,
              fit: BoxFit.cover,
              gaplessPlayback: true,
            )
          else if (card.localAsset != null)
            Container(
              color: AppTheme.surface2,
              child: const Center(
                child: SizedBox(
                  width: 24,
                  height: 24,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              ),
            )
          else
            const Center(child: Icon(Icons.image, size: 48)),

          // Top status pill + Zoom button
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
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (card.isVideo)
                      Container(
                        margin: const EdgeInsets.only(right: 6),
                        padding: const EdgeInsets.symmetric(
                            horizontal: 8, vertical: 4),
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
                                style: TextStyle(
                                    color: Colors.white, fontSize: 11)),
                          ],
                        ),
                      ),
                    if (onZoomTap != null)
                      GestureDetector(
                        onTap: onZoomTap,
                        child: Container(
                          padding: const EdgeInsets.all(6),
                          decoration: BoxDecoration(
                            color: Colors.black.withValues(alpha: 0.62),
                            shape: BoxShape.circle,
                          ),
                          child: const Icon(
                            Icons.zoom_in_rounded,
                            color: Colors.white,
                            size: 18,
                          ),
                        ),
                      ),
                  ],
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
                    '${card.subtitle}  •  Chạm để zoom  |  ← Xóa  |  → Giữ',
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
