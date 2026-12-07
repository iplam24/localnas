import 'package:flutter/material.dart';

import '../models/app_config.dart';
import '../models/drive_models.dart';
import '../services/api_client.dart';
import '../theme/app_theme.dart';

Future<bool> showFolderPickerSheet({
  required BuildContext context,
  required AppConfig config,
  required List<int> mediaIds,
}) async {
  final res = await showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    backgroundColor: AppTheme.surface,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
    ),
    builder: (_) => _FolderPickerSheet(
      config: config,
      mediaIds: mediaIds,
    ),
  );
  return res == true;
}

class _FolderPickerSheet extends StatefulWidget {
  final AppConfig config;
  final List<int> mediaIds;

  const _FolderPickerSheet({
    required this.config,
    required this.mediaIds,
  });

  @override
  State<_FolderPickerSheet> createState() => _FolderPickerSheetState();
}

class _FolderPickerSheetState extends State<_FolderPickerSheet> {
  final TextEditingController _newFolderCtrl = TextEditingController();
  bool _loading = true;
  bool _busy = false;
  List<CloudFolderModel> _folders = [];
  int? _selectedFolderId;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _newFolderCtrl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    final api = ApiClient(
      baseUrl: widget.config.serverUrl,
      token: widget.config.deviceToken,
    );
    try {
      final list = await api.fetchFlatFolders();
      if (mounted) {
        setState(() {
          _folders = list;
          _loading = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _loading = false;
          _error = e.toString();
        });
      }
    } finally {
      api.close();
    }
  }

  Future<void> _quickCreateFolder() async {
    final name = _newFolderCtrl.text.trim();
    if (name.isEmpty || _busy) return;
    setState(() => _busy = true);
    final api = ApiClient(
      baseUrl: widget.config.serverUrl,
      token: widget.config.deviceToken,
    );
    try {
      final created = await api.createFolder(name: name);
      _newFolderCtrl.clear();
      _selectedFolderId = created.id;
      await _load();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('Lỗi: $e')));
      }
    } finally {
      api.close();
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _confirmAdd() async {
    if (_selectedFolderId == null || _busy) return;
    setState(() => _busy = true);
    final api = ApiClient(
      baseUrl: widget.config.serverUrl,
      token: widget.config.deviceToken,
    );
    try {
      final added =
          await api.addItemsToFolder(_selectedFolderId!, widget.mediaIds);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Đã thêm $added mục vào thư mục Drive.')),
        );
        Navigator.pop(context, true);
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('Lỗi: $e')));
      }
    } finally {
      api.close();
      if (mounted) setState(() => _busy = false);
    }
  }

  String _fullPath(CloudFolderModel f, Map<int, CloudFolderModel> byId) {
    final parts = <String>[f.name];
    var cur = f;
    int guard = 0;
    while (cur.parentId != null &&
        byId.containsKey(cur.parentId) &&
        guard++ < 15) {
      cur = byId[cur.parentId!]!;
      parts.insert(0, cur.name);
    }
    return parts.join(' / ');
  }

  Color _parseColor(String hex) {
    final clean = hex.replaceFirst('#', '');
    if (clean.length == 6) {
      final v = int.tryParse('FF$clean', radix: 16);
      if (v != null) return Color(v);
    }
    return AppTheme.indigo;
  }

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.viewInsetsOf(context).bottom;
    final byId = {for (final f in _folders) f.id: f};
    final sorted = _folders
        .map((f) => (folder: f, path: _fullPath(f, byId)))
        .toList()
      ..sort((a, b) => a.path.toLowerCase().compareTo(b.path.toLowerCase()));

    return Padding(
      padding: EdgeInsets.fromLTRB(20, 14, 20, bottomInset + 20),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.78,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                const Icon(Icons.create_new_folder_outlined,
                    color: AppTheme.cyan),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    'Thêm ${widget.mediaIds.length} mục vào thư mục',
                    style: const TextStyle(
                        fontSize: 16, fontWeight: FontWeight.w700),
                  ),
                ),
                IconButton(
                  onPressed: () => Navigator.pop(context, false),
                  icon: const Icon(Icons.close),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _newFolderCtrl,
                    decoration: const InputDecoration(
                      hintText: 'Tạo nhanh thư mục mới...',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                    onSubmitted: (_) => _quickCreateFolder(),
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton(
                  onPressed: _busy ? null : _quickCreateFolder,
                  child: const Text('+ Tạo'),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Flexible(
              child: _loading
                  ? const Center(
                      child: Padding(
                      padding: EdgeInsets.all(24),
                      child: CircularProgressIndicator(),
                    ))
                  : _error != null
                      ? Center(child: Text(_error!))
                      : sorted.isEmpty
                          ? const Padding(
                              padding: EdgeInsets.all(24),
                              child: Text(
                                'Chưa có thư mục nào. Hãy tạo nhanh ở ô phía trên!',
                                textAlign: TextAlign.center,
                                style: TextStyle(color: Colors.white60),
                              ),
                            )
                          : ListView.separated(
                              shrinkWrap: true,
                              itemCount: sorted.length,
                              separatorBuilder: (_, _) =>
                                  const SizedBox(height: 6),
                              itemBuilder: (ctx, i) {
                                final item = sorted[i];
                                final selected =
                                    _selectedFolderId == item.folder.id;
                                final color = _parseColor(item.folder.color);
                                return InkWell(
                                  onTap: () => setState(
                                      () => _selectedFolderId = item.folder.id),
                                  borderRadius: BorderRadius.circular(12),
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 12, vertical: 11),
                                    decoration: BoxDecoration(
                                      color: selected
                                          ? AppTheme.indigo
                                              .withValues(alpha: 0.2)
                                          : AppTheme.surface2,
                                      borderRadius: BorderRadius.circular(12),
                                      border: Border.all(
                                        color: selected
                                            ? AppTheme.cyan
                                            : Colors.white
                                                .withValues(alpha: 0.08),
                                        width: selected ? 1.8 : 1,
                                      ),
                                    ),
                                    child: Row(
                                      children: [
                                        Icon(Icons.folder,
                                            color: color, size: 22),
                                        const SizedBox(width: 10),
                                        Expanded(
                                          child: Text(
                                            item.path,
                                            style: const TextStyle(
                                                fontWeight: FontWeight.w600),
                                          ),
                                        ),
                                        Text(
                                          '${item.folder.itemCount} mục',
                                          style: const TextStyle(
                                              fontSize: 12,
                                              color: Colors.white60),
                                        ),
                                      ],
                                    ),
                                  ),
                                );
                              },
                            ),
            ),
            const SizedBox(height: 14),
            FilledButton.icon(
              onPressed: (_selectedFolderId == null || _busy)
                  ? null
                  : _confirmAdd,
              icon: _busy
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.check_rounded),
              label: const Text('Thêm vào thư mục đã chọn'),
            ),
          ],
        ),
      ),
    );
  }
}
