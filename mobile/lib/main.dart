import 'package:flutter/material.dart';

import 'models/app_config.dart';
import 'screens/albums_screen.dart';
import 'screens/gallery_screen.dart';
import 'screens/home_screen.dart';
import 'screens/settings_screen.dart';
import 'screens/swipe_review_screen.dart';
import 'services/background_sync.dart';
import 'services/config_store.dart';
import 'theme/app_theme.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  PaintingBinding.instance.imageCache.maximumSize = 150;
  PaintingBinding.instance.imageCache.maximumSizeBytes = 80 << 20;
  await BackgroundSyncManager.ensureInitialized();
  runApp(const UpAnhApp());
}

class UpAnhApp extends StatelessWidget {
  const UpAnhApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'UpAnh',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.darkTheme,
      home: const MainShell(),
    );
  }
}

class MainShell extends StatefulWidget {
  const MainShell({super.key});

  @override
  State<MainShell> createState() => _MainShellState();
}

class _MainShellState extends State<MainShell> {
  final ConfigStore _store = ConfigStore();
  AppConfig _config = const AppConfig();
  bool _loaded = false;
  int _tabIndex = 0;
  final Set<int> _mountedTabs = {0};

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final cfg = await _store.loadConfig();
    await BackgroundSyncManager.applySchedule(cfg);
    if (mounted) {
      setState(() {
        _config = cfg;
        _loaded = true;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!_loaded) {
      return const Scaffold(
        body: Center(child: CircularProgressIndicator()),
      );
    }

    void goToTab(int idx) {
      setState(() {
        _mountedTabs.add(idx);
        _tabIndex = idx;
      });
    }

    final pages = [
      GalleryScreen(
        config: _config,
        isActive: _tabIndex == 0,
        onGoToSettings: () => goToTab(4),
      ),
      SwipeReviewScreen(
        config: _config,
        onGoToSettings: () => goToTab(4),
      ),
      HomeScreen(
        config: _config,
        isActive: _tabIndex == 2,
        onGoToSettings: () => goToTab(4),
        onGoToAlbums: () => goToTab(3),
      ),
      AlbumsScreen(
        config: _config,
        onConfigUpdated: (c) => setState(() => _config = c),
      ),
      SettingsScreen(
        config: _config,
        onConfigUpdated: (c) => setState(() => _config = c),
      ),
    ];

    return Scaffold(
      body: IndexedStack(
        index: _tabIndex,
        children: List.generate(
          pages.length,
          (i) => _mountedTabs.contains(i) ? pages[i] : const SizedBox.shrink(),
        ),
      ),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _tabIndex,
        onDestinationSelected: (i) => setState(() {
          _mountedTabs.add(i);
          _tabIndex = i;
        }),
        destinations: const [
          NavigationDestination(
            icon: Icon(Icons.photo_library_outlined),
            selectedIcon: Icon(Icons.photo_library),
            label: 'Thư viện',
          ),
          NavigationDestination(
            icon: Icon(Icons.swipe_outlined),
            selectedIcon: Icon(Icons.swipe),
            label: 'Dọn ảnh',
          ),
          NavigationDestination(
            icon: Icon(Icons.cloud_upload_outlined),
            selectedIcon: Icon(Icons.cloud_upload),
            label: 'Đồng bộ',
          ),
          NavigationDestination(
            icon: Icon(Icons.folder_copy_outlined),
            selectedIcon: Icon(Icons.folder_copy),
            label: 'Album',
          ),
          NavigationDestination(
            icon: Icon(Icons.settings_outlined),
            selectedIcon: Icon(Icons.settings),
            label: 'Cài đặt',
          ),
        ],
      ),
    );
  }
}
