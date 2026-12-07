import 'dart:convert';

class AppConfig {
  final String serverUrl;
  final String deviceToken;
  final String deviceName;
  final List<String> selectedAlbumIds;
  final bool autoSyncEnabled;
  final bool wifiOnly;
  final bool chargingOnly;
  final int syncIntervalMinutes;

  const AppConfig({
    this.serverUrl = '',
    this.deviceToken = '',
    this.deviceName = 'Android',
    this.selectedAlbumIds = const [],
    this.autoSyncEnabled = false,
    this.wifiOnly = true,
    this.chargingOnly = false,
    this.syncIntervalMinutes = 60,
  });

  bool get isConfigured =>
      serverUrl.trim().isNotEmpty && deviceToken.trim().isNotEmpty;

  AppConfig copyWith({
    String? serverUrl,
    String? deviceToken,
    String? deviceName,
    List<String>? selectedAlbumIds,
    bool? autoSyncEnabled,
    bool? wifiOnly,
    bool? chargingOnly,
    int? syncIntervalMinutes,
  }) {
    return AppConfig(
      serverUrl: serverUrl ?? this.serverUrl,
      deviceToken: deviceToken ?? this.deviceToken,
      deviceName: deviceName ?? this.deviceName,
      selectedAlbumIds: selectedAlbumIds ?? this.selectedAlbumIds,
      autoSyncEnabled: autoSyncEnabled ?? this.autoSyncEnabled,
      wifiOnly: wifiOnly ?? this.wifiOnly,
      chargingOnly: chargingOnly ?? this.chargingOnly,
      syncIntervalMinutes: syncIntervalMinutes ?? this.syncIntervalMinutes,
    );
  }

  Map<String, dynamic> toJson() => {
        'serverUrl': serverUrl,
        'deviceToken': deviceToken,
        'deviceName': deviceName,
        'selectedAlbumIds': selectedAlbumIds,
        'autoSyncEnabled': autoSyncEnabled,
        'wifiOnly': wifiOnly,
        'chargingOnly': chargingOnly,
        'syncIntervalMinutes': syncIntervalMinutes,
      };

  factory AppConfig.fromJson(Map<String, dynamic> json) {
    return AppConfig(
      serverUrl: (json['serverUrl'] as String?) ?? '',
      deviceToken: (json['deviceToken'] as String?) ?? '',
      deviceName: (json['deviceName'] as String?) ?? 'Android',
      selectedAlbumIds: ((json['selectedAlbumIds'] as List<dynamic>?) ?? [])
          .map((e) => e.toString())
          .toList(),
      autoSyncEnabled: (json['autoSyncEnabled'] as bool?) ?? false,
      wifiOnly: (json['wifiOnly'] as bool?) ?? true,
      chargingOnly: (json['chargingOnly'] as bool?) ?? false,
      syncIntervalMinutes: (json['syncIntervalMinutes'] as int?) ?? 60,
    );
  }

  String toJsonString() => jsonEncode(toJson());

  factory AppConfig.fromJsonString(String raw) {
    return AppConfig.fromJson(jsonDecode(raw) as Map<String, dynamic>);
  }
}
