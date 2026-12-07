import 'dart:io';

import 'package:device_info_plus/device_info_plus.dart';
import 'package:flutter/material.dart';
import 'package:permission_handler/permission_handler.dart';

import '../models/app_config.dart';
import '../services/api_client.dart';
import '../services/background_sync.dart';
import '../services/config_store.dart';
import '../theme/app_theme.dart';
import 'qr_scan_screen.dart';

class SettingsScreen extends StatefulWidget {
  final AppConfig config;
  final ValueChanged<AppConfig> onConfigUpdated;

  const SettingsScreen({
    super.key,
    required this.config,
    required this.onConfigUpdated,
  });

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  final ConfigStore _store = ConfigStore();
  late final TextEditingController _urlCtrl;
  late final TextEditingController _tokenCtrl;
  late final TextEditingController _deviceCtrl;
  bool _testing = false;
  String? _testResult;

  @override
  void initState() {
    super.initState();
    _urlCtrl = TextEditingController(text: widget.config.serverUrl);
    _tokenCtrl = TextEditingController(text: widget.config.deviceToken);
    _deviceCtrl = TextEditingController(text: widget.config.deviceName);
    _fillDefaultDeviceNameIfEmpty();
  }

  Future<void> _fillDefaultDeviceNameIfEmpty() async {
    if (widget.config.deviceName != 'Android') return;
    try {
      if (Platform.isAndroid) {
        final info = await DeviceInfoPlugin().androidInfo;
        final model = '${info.brand} ${info.model}'.trim();
        if (model.isNotEmpty && mounted) {
          _deviceCtrl.text = model;
        }
      }
    } catch (_) {}
  }

  @override
  void dispose() {
    _urlCtrl.dispose();
    _tokenCtrl.dispose();
    _deviceCtrl.dispose();
    super.dispose();
  }

  Future<void> _saveFields({bool showToast = true}) async {
    final next = widget.config.copyWith(
      serverUrl: _urlCtrl.text.trim(),
      deviceToken: _tokenCtrl.text.trim(),
      deviceName: _deviceCtrl.text.trim().isEmpty
          ? 'Android'
          : _deviceCtrl.text.trim(),
    );
    await _store.saveConfig(next);
    await BackgroundSyncManager.applySchedule(next);
    widget.onConfigUpdated(next);
    if (showToast && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Đã lưu cấu hình')),
      );
    }
  }

  Future<void> _scanQr() async {
    final result = await Navigator.of(context).push<QrPairingData>(
      MaterialPageRoute(builder: (_) => const QrScanScreen()),
    );
    if (result == null) return;
    _urlCtrl.text = result.url;
    _tokenCtrl.text = result.token;
    await _saveFields(showToast: false);
    await _testConnection();
  }

  Future<void> _testConnection() async {
    await _saveFields(showToast: false);
    setState(() {
      _testing = true;
      _testResult = null;
    });
    final client = ApiClient(
      baseUrl: _urlCtrl.text.trim(),
      token: _tokenCtrl.text.trim(),
    );
    try {
      await client.ping();
      final stats = await client.getStats();
      final freeGb =
          (stats.driveFreeBytes / (1024 * 1024 * 1024)).toStringAsFixed(1);
      setState(() {
        _testResult =
            'Kết nối OK! Ổ cứng trống $freeGb GB (${stats.totalPhotos} ảnh, ${stats.totalVideos} video).';
      });
    } catch (e) {
      setState(() {
        _testResult = 'Thất bại: $e';
      });
    } finally {
      client.close();
      if (mounted) {
        setState(() => _testing = false);
      }
    }
  }

  Future<void> _updateToggle(AppConfig next) async {
    await _store.saveConfig(next);
    await BackgroundSyncManager.applySchedule(next);
    widget.onConfigUpdated(next);
  }

  Future<void> _requestBatteryUnrestricted() async {
    final status = await Permission.ignoreBatteryOptimizations.request();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(status.isGranted
            ? 'Đã tắt tối ưu pin cho UpAnh.'
            : 'Vui lòng cấp quyền "Không hạn chế pin" trong Cài đặt ứng dụng.'),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cfg = widget.config;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Cài đặt',
            style: TextStyle(fontWeight: FontWeight.w700)),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 28),
        children: [
          // Brand Header
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: AppTheme.surface,
              borderRadius: BorderRadius.circular(18),
              border: Border.all(color: Colors.white.withValues(alpha: 0.08)),
            ),
            child: Row(
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(14),
                  child: Image.asset('assets/logo.png', width: 52, height: 52),
                ),
                const SizedBox(width: 14),
                const Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('UpAnh Cloud',
                          style: TextStyle(
                              fontSize: 18, fontWeight: FontWeight.w800)),
                      Text('Personal Photo & Video Vault • v2.0 VIP',
                          style: TextStyle(fontSize: 12, color: Colors.grey)),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),

          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text('Kết nối máy chủ PC',
                      style: Theme.of(context).textTheme.titleMedium),
                  const SizedBox(height: 12),
                  FilledButton.icon(
                    onPressed: _scanQr,
                    icon: const Icon(Icons.qr_code_scanner),
                    label: const Text('Quét mã QR từ PC'),
                  ),
                  const SizedBox(height: 14),
                  TextField(
                    controller: _urlCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Địa chỉ Server (Tailscale / LAN)',
                      hintText: 'http://100.85.171.29:9800',
                      border: OutlineInputBorder(),
                    ),
                    keyboardType: TextInputType.url,
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _tokenCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Device Token',
                      border: OutlineInputBorder(),
                    ),
                    obscureText: true,
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _deviceCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Tên thiết bị hiển thị',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton(
                          onPressed: _testing ? null : _testConnection,
                          child: _testing
                              ? const SizedBox(
                                  width: 16,
                                  height: 16,
                                  child:
                                      CircularProgressIndicator(strokeWidth: 2),
                                )
                              : const Text('Kiểm tra'),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: FilledButton(
                          onPressed: _saveFields,
                          child: const Text('Lưu'),
                        ),
                      ),
                    ],
                  ),
                  if (_testResult != null) ...[
                    const SizedBox(height: 10),
                    Text(
                      _testResult!,
                      style: TextStyle(
                        color: _testResult!.startsWith('Kết nối OK')
                            ? AppTheme.success
                            : AppTheme.danger,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          Card(
            child: Column(
              children: [
                SwitchListTile(
                  title: const Text('Tự động đồng bộ ngầm'),
                  subtitle: const Text('Chạy định kỳ bằng Android WorkManager'),
                  value: cfg.autoSyncEnabled,
                  onChanged: (v) async {
                    await Permission.notification.request();
                    await _updateToggle(cfg.copyWith(autoSyncEnabled: v));
                  },
                ),
                SwitchListTile(
                  title: const Text('Chỉ đồng bộ khi có Wi-Fi'),
                  subtitle: const Text('Tránh tốn 4G/5G khi đẩy video nặng'),
                  value: cfg.wifiOnly,
                  onChanged: (v) => _updateToggle(cfg.copyWith(wifiOnly: v)),
                ),
                SwitchListTile(
                  title: const Text('Chỉ đồng bộ khi đang sạc pin'),
                  value: cfg.chargingOnly,
                  onChanged: (v) =>
                      _updateToggle(cfg.copyWith(chargingOnly: v)),
                ),
                ListTile(
                  title: const Text('Chu kỳ kiểm tra định kỳ'),
                  trailing: DropdownButton<int>(
                    value: cfg.syncIntervalMinutes,
                    items: const [
                      DropdownMenuItem(value: 15, child: Text('15 phút')),
                      DropdownMenuItem(value: 30, child: Text('30 phút')),
                      DropdownMenuItem(value: 60, child: Text('1 giờ')),
                      DropdownMenuItem(value: 360, child: Text('6 giờ')),
                    ],
                    onChanged: (v) {
                      if (v != null) {
                        _updateToggle(cfg.copyWith(syncIntervalMinutes: v));
                      }
                    },
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text('Chạy ngầm ổn định & Cache',
                      style: Theme.of(context).textTheme.titleSmall),
                  const SizedBox(height: 10),
                  OutlinedButton.icon(
                    onPressed: _requestBatteryUnrestricted,
                    icon: const Icon(Icons.battery_saver),
                    label: const Text('Tắt tối ưu pin (khuyên dùng)'),
                  ),
                  const SizedBox(height: 6),
                  TextButton(
                    onPressed: () async {
                      await _store.clearSyncedCache();
                      if (context.mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(
                            content: Text(
                                'Đã xóa cache cục bộ (lần sync tới sẽ đối chiếu lại SHA-256).'),
                          ),
                        );
                      }
                    },
                    child: const Text('Xóa cache kiểm tra cục bộ'),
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
