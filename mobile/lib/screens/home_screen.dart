import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:permission_handler/permission_handler.dart';

import '../models/app_config.dart';
import '../services/api_client.dart';
import '../services/config_store.dart';
import '../services/live_cloud_store.dart';
import '../services/sync_engine.dart';
import '../theme/app_theme.dart';
import 'free_space_screen.dart';

class HomeScreen extends StatefulWidget {
  final AppConfig config;
  final bool isActive;
  final VoidCallback onGoToSettings;
  final VoidCallback onGoToAlbums;

  const HomeScreen({
    super.key,
    required this.config,
    this.isActive = true,
    required this.onGoToSettings,
    required this.onGoToAlbums,
  });

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  final ConfigStore _store = ConfigStore();
  final SyncEngine _engine = SyncEngine();

  SyncProgress _progress = const SyncProgress();
  ServerStats? _stats;
  String? _statsError;
  List<String> _logs = [];
  String? _lastSyncAt;
  bool _uploadingAnyFile = false;
  String _anyFileStatus = '';
  double _anyFilePct = 0;
  bool _dirtyWhileInactive = false;
  Timer? _liveRefreshTimer;

  @override
  void initState() {
    super.initState();
    LiveCloudStore.instance.addListener(_onLiveStoreChanged);
    _stats = LiveCloudStore.instance.stats;
    _statsError = LiveCloudStore.instance.statsError;
    _refreshOverview();
  }

  @override
  void dispose() {
    _liveRefreshTimer?.cancel();
    LiveCloudStore.instance.removeListener(_onLiveStoreChanged);
    super.dispose();
  }

  void _onLiveStoreChanged() {
    if (!mounted) return;
    if (!widget.isActive) {
      _dirtyWhileInactive = true;
      return;
    }
    _liveRefreshTimer ??= Timer(const Duration(milliseconds: 250), () {
      _liveRefreshTimer = null;
      if (!mounted) return;
      setState(() {
        _stats = LiveCloudStore.instance.stats;
        _statsError = LiveCloudStore.instance.statsError;
      });
    });
  }

  @override
  void didUpdateWidget(covariant HomeScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.config.serverUrl != widget.config.serverUrl ||
        oldWidget.config.deviceToken != widget.config.deviceToken) {
      _refreshOverview();
    } else if (widget.isActive && !oldWidget.isActive && _dirtyWhileInactive) {
      _dirtyWhileInactive = false;
      setState(() {
        _stats = LiveCloudStore.instance.stats;
        _statsError = LiveCloudStore.instance.statsError;
      });
    }
  }

  Future<void> _refreshOverview() async {
    final logs = await _store.loadLogs();
    final last = await _store.loadLastSyncAt();
    if (mounted) {
      setState(() {
        _logs = logs;
        _lastSyncAt = last;
      });
    }

    if (!widget.config.isConfigured) {
      LiveCloudStore.instance.setError('Chưa kết nối với máy chủ PC.');
      return;
    }

    final client = ApiClient(
      baseUrl: widget.config.serverUrl,
      token: widget.config.deviceToken,
    );
    try {
      final stats = await client.getStats();
      LiveCloudStore.instance.setStats(stats);
    } catch (e) {
      LiveCloudStore.instance.setError(e.toString());
    } finally {
      client.close();
    }
  }

  Future<void> _startOrStopSync() async {
    if (_progress.isRunning) {
      _engine.requestCancel();
      return;
    }
    if (!widget.config.isConfigured) {
      widget.onGoToSettings();
      return;
    }
    await Permission.notification.request();
    await _engine.runSync(
      overrideConfig: widget.config,
      onProgress: (p) {
        if (mounted) {
          setState(() => _progress = p);
        }
      },
    );
    // Only reload logs/lastSync silently; LiveCloudStore already incremented stats live per file!
    final logs = await _store.loadLogs();
    final last = await _store.loadLastSyncAt();
    if (mounted) {
      setState(() {
        _logs = logs;
        _lastSyncAt = last;
      });
    }
  }

  Future<void> _pickAndUploadAnyFile() async {
    if (!widget.config.isConfigured) {
      widget.onGoToSettings();
      return;
    }
    if (_uploadingAnyFile) return;
    final picked = await FilePicker.pickFiles();
    if (picked.isEmpty) return;

    setState(() {
      _uploadingAnyFile = true;
      _anyFilePct = 0;
      _anyFileStatus = 'Đang chuẩn bị ${picked.length} file...';
    });

    int okCount = 0;
    try {
      for (int i = 0; i < picked.length; i++) {
        final pf = picked[i];
        if (pf.path == null) continue;
        setState(() {
          _anyFileStatus = '(${i + 1}/${picked.length}) ${pf.name}';
          _anyFilePct = 0;
        });
        final ok = await _engine.uploadArbitraryFile(
          file: File(pf.path!),
          fileName: pf.name,
          config: widget.config,
          albumName: 'Files',
          onProgress: (pct, _) {
            if (mounted) setState(() => _anyFilePct = pct);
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
      if (mounted) {
        setState(() {
          _uploadingAnyFile = false;
          _anyFileStatus = '';
        });
      }
    }
  }

  String _formatBytes(int bytes) {
    if (bytes <= 0) return '0 B';
    const units = ['B', 'KB', 'MB', 'GB', 'TB'];
    var val = bytes.toDouble();
    int i = 0;
    while (val >= 1024 && i < units.length - 1) {
      val /= 1024;
      i++;
    }
    return '${val.toStringAsFixed(i >= 2 ? 1 : 0)} ${units[i]}';
  }

  @override
  Widget build(BuildContext context) {
    final cfg = widget.config;
    final online = _stats != null && _stats!.storageOnline;
    final usedDrive = _stats != null && _stats!.driveTotalBytes > 0
        ? ((_stats!.driveTotalBytes - _stats!.driveFreeBytes) /
                _stats!.driveTotalBytes)
            .clamp(0.0, 1.0)
        : 0.0;

    return Scaffold(
      appBar: AppBar(
        title: Row(
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(10),
              child: Image.asset('assets/logo.png', width: 32, height: 32),
            ),
            const SizedBox(width: 10),
            const Text('Trung tâm đồng bộ',
                style: TextStyle(fontWeight: FontWeight.w700)),
          ],
        ),
        actions: [
          IconButton(
            onPressed: _refreshOverview,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: _refreshOverview,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 28),
          children: [
            // Hero Storage Card
            Container(
              padding: const EdgeInsets.all(18),
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  colors: [
                    AppTheme.indigo.withValues(alpha: 0.24),
                    AppTheme.surface,
                  ],
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                ),
                borderRadius: BorderRadius.circular(20),
                border: Border.all(
                  color: online
                      ? AppTheme.cyan.withValues(alpha: 0.35)
                      : Colors.white.withValues(alpha: 0.1),
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: (online ? AppTheme.success : AppTheme.warning)
                              .withValues(alpha: 0.18),
                          borderRadius: BorderRadius.circular(14),
                        ),
                        child: Icon(
                          online ? Icons.cloud_done : Icons.cloud_off,
                          color: online ? AppTheme.success : AppTheme.warning,
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              online
                                  ? 'Ổ cứng PC sẵn sàng'
                                  : 'Chưa kết nối PC',
                              style: const TextStyle(
                                fontWeight: FontWeight.w700,
                                fontSize: 16,
                              ),
                            ),
                            Text(
                              cfg.isConfigured
                                  ? cfg.serverUrl
                                  : 'Quét QR ở tab Cài đặt',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                  color: Colors.white60, fontSize: 12),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  if (_stats != null) ...[
                    const SizedBox(height: 16),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(8),
                      child: LinearProgressIndicator(
                        value: usedDrive,
                        minHeight: 8,
                        backgroundColor: Colors.white12,
                        valueColor:
                            const AlwaysStoppedAnimation(AppTheme.cyan),
                      ),
                    ),
                    const SizedBox(height: 8),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(
                          'Còn trống ${_formatBytes(_stats!.driveFreeBytes)} / ${_formatBytes(_stats!.driveTotalBytes)}',
                          style: const TextStyle(
                              fontSize: 12, color: Colors.white70),
                        ),
                        Text(
                          'RAM PC: ${(_stats!.workingSetBytes / (1024 * 1024)).toStringAsFixed(0)} MB',
                          style: const TextStyle(
                              fontSize: 12, color: AppTheme.cyan),
                        ),
                      ],
                    ),
                    const SizedBox(height: 14),
                    Row(
                      children: [
                        _MiniStat(
                            label: 'Ảnh', value: '${_stats!.totalPhotos}'),
                        _MiniStat(
                            label: 'Video', value: '${_stats!.totalVideos}'),
                        _MiniStat(
                            label: 'File', value: '${_stats!.totalFiles}'),
                        _MiniStat(
                            label: 'Thùng rác', value: '${_stats!.trashCount}'),
                      ],
                    ),
                  ] else if (_statsError != null) ...[
                    const SizedBox(height: 10),
                    Text(_statsError!,
                        style: const TextStyle(color: AppTheme.warning)),
                    if (!cfg.isConfigured) ...[
                      const SizedBox(height: 10),
                      FilledButton.icon(
                        onPressed: widget.onGoToSettings,
                        icon: const Icon(Icons.qr_code_scanner),
                        label: const Text('Quét mã QR ghép nối ngay'),
                      ),
                    ],
                  ],
                ],
              ),
            ),
            const SizedBox(height: 14),

            // Sync Action Card
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Container(
                      decoration: BoxDecoration(
                        gradient: _progress.isRunning
                            ? null
                            : AppTheme.brandGradient,
                        color: _progress.isRunning ? AppTheme.danger : null,
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: Material(
                        color: Colors.transparent,
                        child: InkWell(
                          onTap: _startOrStopSync,
                          borderRadius: BorderRadius.circular(14),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(vertical: 16),
                            child: Row(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                Icon(
                                  _progress.isRunning
                                      ? Icons.stop_rounded
                                      : Icons.cloud_upload_rounded,
                                  color: Colors.white,
                                ),
                                const SizedBox(width: 8),
                                Text(
                                  _progress.isRunning
                                      ? 'Dừng đồng bộ'
                                      : 'Đồng bộ ảnh & video ngay',
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 16,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 12),
                    Text(_progress.statusText),
                    if (_progress.isRunning) ...[
                      const SizedBox(height: 8),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(6),
                        child: LinearProgressIndicator(
                          value: _progress.totalFiles > 0
                              ? _progress.currentFileProgress.clamp(0.0, 1.0)
                              : null,
                          minHeight: 6,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text(
                            'Xong: ${_progress.completedFiles}/${_progress.totalFiles} • Bỏ qua: ${_progress.skippedFiles}',
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                          if (_progress.speedBytesPerSec > 0)
                            Text(
                              '${(_progress.speedBytesPerSec / (1024 * 1024)).toStringAsFixed(1)} MB/s',
                              style: const TextStyle(
                                  color: AppTheme.cyan, fontSize: 12),
                            ),
                        ],
                      ),
                    ],
                    const Divider(height: 24),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Expanded(
                          child: Text(
                            cfg.autoSyncEnabled
                                ? 'Tự động ngầm: BẬT (mỗi ${cfg.syncIntervalMinutes} phút${cfg.wifiOnly ? ", Wi-Fi" : ""})'
                                : 'Tự động ngầm: TẮT',
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                        ),
                        TextButton(
                          onPressed: widget.onGoToAlbums,
                          child: Text(
                            cfg.selectedAlbumIds.isEmpty
                                ? 'Album: Camera'
                                : '${cfg.selectedAlbumIds.length} album',
                          ),
                        ),
                      ],
                    ),
                    if (_lastSyncAt != null)
                      Text(
                        'Đồng bộ gần nhất: ${_lastSyncAt!.substring(0, 19).replaceFirst("T", " ")}',
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 14),

            // Upload Any File Card
            Card(
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Column(
                  children: [
                    ListTile(
                      contentPadding: const EdgeInsets.symmetric(
                          horizontal: 16, vertical: 6),
                      leading: Container(
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: AppTheme.violet.withValues(alpha: 0.18),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: const Icon(Icons.upload_file_rounded,
                            color: AppTheme.violet),
                      ),
                      title: const Text(
                        'Tải lên file bất kỳ',
                        style: TextStyle(fontWeight: FontWeight.w700),
                      ),
                      subtitle: Text(
                        _uploadingAnyFile
                            ? _anyFileStatus
                            : 'Đẩy PDF, ZIP, Word, Excel, APK, âm thanh... lên ổ cứng PC',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 12),
                      ),
                      trailing: _uploadingAnyFile
                          ? const SizedBox(
                              width: 20,
                              height: 20,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.chevron_right),
                      onTap: _uploadingAnyFile ? null : _pickAndUploadAnyFile,
                    ),
                    if (_uploadingAnyFile)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                        child: LinearProgressIndicator(value: _anyFilePct),
                      ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 14),

            // VIP Free Up Space Card
            Card(
              child: ListTile(
                contentPadding:
                    const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                leading: Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: AppTheme.cyan.withValues(alpha: 0.16),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: const Icon(Icons.cleaning_services_rounded,
                      color: AppTheme.cyan),
                ),
                title: const Text(
                  'Giải phóng dung lượng điện thoại',
                  style: TextStyle(fontWeight: FontWeight.w700),
                ),
                subtitle: const Text(
                  'Tìm & xóa ảnh/video đã sao lưu an toàn trên PC để trống bộ nhớ máy',
                  style: TextStyle(fontSize: 12),
                ),
                trailing: const Icon(Icons.chevron_right),
                onTap: () {
                  Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (_) => FreeSpaceScreen(config: cfg),
                    ),
                  );
                },
              ),
            ),
            const SizedBox(height: 14),

            // Logs Card
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Nhật ký gần đây',
                        style: Theme.of(context).textTheme.titleMedium),
                    const SizedBox(height: 8),
                    if (_logs.isEmpty)
                      const Text('Chưa có lịch sử đồng bộ.',
                          style: TextStyle(color: Colors.grey))
                    else
                      ..._logs.take(10).map(
                            (l) => Padding(
                              padding: const EdgeInsets.symmetric(vertical: 3),
                              child: Text(
                                l,
                                style: Theme.of(context).textTheme.bodySmall,
                              ),
                            ),
                          ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _MiniStat extends StatelessWidget {
  final String label;
  final String value;

  const _MiniStat({required this.label, required this.value});

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: Container(
        margin: const EdgeInsets.only(right: 6),
        padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 6),
        decoration: BoxDecoration(
          color: Colors.black.withValues(alpha: 0.25),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Column(
          children: [
            AnimatedSwitcher(
              duration: const Duration(milliseconds: 180),
              transitionBuilder: (child, anim) =>
                  ScaleTransition(scale: anim, child: child),
              child: Text(
                value,
                key: ValueKey<String>(value),
                style: const TextStyle(
                    fontWeight: FontWeight.w700, fontSize: 15),
              ),
            ),
            Text(
              label,
              style: const TextStyle(fontSize: 11, color: Colors.white60),
            ),
          ],
        ),
      ),
    );
  }
}
