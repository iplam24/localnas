import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/app_config.dart';

class ConfigStore {
  static const _configKey = 'upanh_app_config_v1';
  static const _logsKey = 'upanh_sync_logs_v1';
  static const _lastSyncKey = 'upanh_last_sync_v1';

  Future<AppConfig> loadConfig() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_configKey);
    if (raw == null || raw.isEmpty) {
      return const AppConfig();
    }
    try {
      return AppConfig.fromJsonString(raw);
    } catch (_) {
      return const AppConfig();
    }
  }

  Future<void> saveConfig(AppConfig config) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_configKey, config.toJsonString());
  }

  Future<List<String>> loadLogs() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getStringList(_logsKey) ?? const [];
  }

  Future<void> appendLog(String entry) async {
    final prefs = await SharedPreferences.getInstance();
    final existing = prefs.getStringList(_logsKey) ?? <String>[];
    final next = [entry, ...existing].take(30).toList();
    await prefs.setStringList(_logsKey, next);
  }

  Future<String?> loadLastSyncAt() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(_lastSyncKey);
  }

  Future<void> saveLastSyncAt(DateTime dt) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_lastSyncKey, dt.toIso8601String());
  }

  Future<File> _getSyncedCacheFile() async {
    final dir = await getApplicationSupportDirectory();
    return File('${dir.path}/synced_cache_v1.json');
  }

  Future<File> _getHashCacheFile() async {
    final dir = await getApplicationSupportDirectory();
    return File('${dir.path}/hash_cache_v1.json');
  }

  Future<Map<String, String>> loadSyncedCache() async {
    return _readMapFile(await _getSyncedCacheFile());
  }

  Future<void> saveSyncedCache(Map<String, String> cache) async {
    final file = await _getSyncedCacheFile();
    await file.writeAsString(jsonEncode(cache));
  }

  Future<Map<String, String>> loadHashCache() async {
    return _readMapFile(await _getHashCacheFile());
  }

  Future<void> saveHashCache(Map<String, String> cache) async {
    final file = await _getHashCacheFile();
    await file.writeAsString(jsonEncode(cache));
  }

  Future<void> clearSyncedCache() async {
    final file = await _getSyncedCacheFile();
    if (await file.exists()) {
      await file.delete();
    }
  }

  Future<Map<String, String>> _readMapFile(File file) async {
    try {
      if (!await file.exists()) return {};
      final raw = await file.readAsString();
      if (raw.isEmpty) return {};
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      return decoded.map((k, v) => MapEntry(k, v.toString()));
    } catch (_) {
      return {};
    }
  }
}
