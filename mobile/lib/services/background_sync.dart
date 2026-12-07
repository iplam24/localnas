import 'package:workmanager/workmanager.dart';

import '../models/app_config.dart';
import 'config_store.dart';
import 'sync_engine.dart';

const String kPeriodicSyncUniqueName = 'upanh_periodic_sync';
const String kPeriodicSyncTaskName = 'upanh_sync_task';

@pragma('vm:entry-point')
void callbackDispatcher() {
  Workmanager().executeTask((taskName, inputData) async {
    try {
      final store = ConfigStore();
      final config = await store.loadConfig();
      if (!config.autoSyncEnabled || !config.isConfigured) {
        return true;
      }
      final engine = SyncEngine(store: store);
      final res = await engine.runSync(overrideConfig: config, backgroundMode: true);
      return res.failed == 0;
    } catch (_) {
      return false;
    }
  });
}

class BackgroundSyncManager {
  static bool _initialized = false;

  static Future<void> ensureInitialized() async {
    if (_initialized) return;
    await Workmanager().initialize(callbackDispatcher);
    _initialized = true;
  }

  static Future<void> applySchedule(AppConfig config) async {
    await ensureInitialized();
    if (!config.autoSyncEnabled || !config.isConfigured) {
      await Workmanager().cancelByUniqueName(kPeriodicSyncUniqueName);
      return;
    }

    final minutes = config.syncIntervalMinutes < 15 ? 15 : config.syncIntervalMinutes;
    await Workmanager().registerPeriodicTask(
      kPeriodicSyncUniqueName,
      kPeriodicSyncTaskName,
      frequency: Duration(minutes: minutes),
      existingWorkPolicy: ExistingPeriodicWorkPolicy.replace,
      constraints: Constraints(
        networkType: config.wifiOnly ? NetworkType.unmetered : NetworkType.connected,
        requiresCharging: config.chargingOnly,
        requiresBatteryNotLow: true,
      ),
    );
  }
}
