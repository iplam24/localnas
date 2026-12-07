import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:share_plus/share_plus.dart';

import '../models/app_config.dart';
import '../models/drive_models.dart';
import '../services/api_client.dart';
import '../theme/app_theme.dart';

Future<ShareLinkModel?> showShareLinkSheet({
  required BuildContext context,
  required AppConfig config,
  required String targetType,
  int? targetId,
  List<int>? mediaIds,
  String? defaultTitle,
  ShareLinkModel? existingShare,
}) {
  return showModalBottomSheet<ShareLinkModel>(
    context: context,
    isScrollControlled: true,
    backgroundColor: AppTheme.surface,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
    ),
    builder: (_) => _ShareLinkSheet(
      config: config,
      targetType: targetType,
      targetId: targetId,
      mediaIds: mediaIds,
      defaultTitle: defaultTitle,
      existingShare: existingShare,
    ),
  );
}

class _ShareLinkSheet extends StatefulWidget {
  final AppConfig config;
  final String targetType;
  final int? targetId;
  final List<int>? mediaIds;
  final String? defaultTitle;
  final ShareLinkModel? existingShare;

  const _ShareLinkSheet({
    required this.config,
    required this.targetType,
    this.targetId,
    this.mediaIds,
    this.defaultTitle,
    this.existingShare,
  });

  @override
  State<_ShareLinkSheet> createState() => _ShareLinkSheetState();
}

class _ShareLinkSheetState extends State<_ShareLinkSheet> {
  late final TextEditingController _titleCtrl;
  late final TextEditingController _descCtrl;
  late final TextEditingController _pwCtrl;
  late final TextEditingController _urlCtrl;

  bool _showPw = false;
  bool _clearPw = false;
  bool _allowDownload = true;
  String _expiryChoice = '0'; // keep | 0 | 24 | 168 | 720
  bool _saving = false;
  String? _error;

  ShareLinkModel? _result;
  TunnelStatus? _tunnel;
  bool _togglingTunnel = false;
  bool _usePublicBase = true;
  Uint8List? _qrBytes;
  bool _loadingQr = false;

  @override
  void initState() {
    super.initState();
    final ex = widget.existingShare;
    _titleCtrl = TextEditingController(
      text: ex?.title ?? widget.defaultTitle ?? '',
    );
    _descCtrl = TextEditingController(text: ex?.description ?? '');
    _pwCtrl = TextEditingController();
    _urlCtrl = TextEditingController();
    if (ex != null) {
      _allowDownload = ex.allowDownload;
      _expiryChoice = 'keep';
      _result = ex;
      _urlCtrl.text = _buildShareUrl(ex.token);
      _loadQr(ex.id, _urlCtrl.text);
    }
    _fetchTunnelStatus();
  }

  Future<void> _fetchTunnelStatus() async {
    final api = ApiClient(
      baseUrl: widget.config.serverUrl,
      token: widget.config.deviceToken,
    );
    try {
      final status = await api.getTunnelStatus();
      if (!mounted) return;
      setState(() => _tunnel = status);
      if (_result != null) {
        final nextUrl = _buildShareUrl(_result!.token);
        _urlCtrl.text = nextUrl;
        await _loadQr(_result!.id, nextUrl);
      }
    } catch (_) {
    } finally {
      api.close();
    }
  }

  Future<void> _enablePublicTunnel() async {
    if (_togglingTunnel) return;
    setState(() => _togglingTunnel = true);
    final api = ApiClient(
      baseUrl: widget.config.serverUrl,
      token: widget.config.deviceToken,
    );
    try {
      final status = await api.startPublicTunnel();
      if (!mounted) return;
      setState(() {
        _tunnel = status;
        _usePublicBase = true;
      });
      if (_result != null) {
        final nextUrl = _buildShareUrl(_result!.token);
        _urlCtrl.text = nextUrl;
        await _loadQr(_result!.id, nextUrl);
      }
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Đã mở Public Internet: ${status.effectivePublicUrl ?? ""}',
            ),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Không bật được Public Internet: $e')),
        );
      }
    } finally {
      api.close();
      if (mounted) setState(() => _togglingTunnel = false);
    }
  }

  @override
  void dispose() {
    _titleCtrl.dispose();
    _descCtrl.dispose();
    _pwCtrl.dispose();
    _urlCtrl.dispose();
    super.dispose();
  }

  String _buildShareUrl(String token) {
    final publicBase = _tunnel?.effectivePublicUrl;
    final rawBase = (_usePublicBase && publicBase != null && publicBase.isNotEmpty)
        ? publicBase
        : widget.config.serverUrl;
    final base = rawBase.trim().replaceAll(RegExp(r'/+$'), '');
    return '$base/s/$token';
  }

  String _targetLabel() {
    if (widget.targetType == 'folder') return 'Thư mục Drive (gồm thư mục con)';
    if (widget.targetType == 'collection') {
      return 'Bộ sưu tập (${widget.mediaIds?.length ?? 0} mục đã chọn)';
    }
    return 'Tệp đơn lẻ';
  }

  Future<void> _submit() async {
    final title = _titleCtrl.text.trim();
    if (title.isEmpty) {
      setState(() => _error = 'Hãy nhập tiêu đề cho liên kết.');
      return;
    }

    setState(() {
      _saving = true;
      _error = null;
    });

    final api = ApiClient(
      baseUrl: widget.config.serverUrl,
      token: widget.config.deviceToken,
    );
    try {
      final pw = _pwCtrl.text;
      final expHours = (_expiryChoice == '0' || _expiryChoice == 'keep')
          ? null
          : double.tryParse(_expiryChoice);

      late final ShareLinkModel saved;
      if (_result != null) {
        saved = await api.updateShare(
          _result!.id,
          title: title,
          description: _descCtrl.text.trim(),
          password: pw.isNotEmpty ? pw : null,
          clearPassword: _clearPw,
          allowDownload: _allowDownload,
          expiresInHours: expHours,
          clearExpiry: _expiryChoice == '0',
        );
      } else {
        saved = await api.createShare(
          targetType: widget.targetType,
          targetId: widget.targetId,
          mediaIds: widget.mediaIds,
          title: title,
          description: _descCtrl.text.trim().isEmpty ? null : _descCtrl.text.trim(),
          password: pw.isNotEmpty ? pw : null,
          expiresInHours: expHours,
          allowDownload: _allowDownload,
        );
      }

      final url = _buildShareUrl(saved.token);
      if (!mounted) return;
      setState(() {
        _result = saved;
        _pwCtrl.clear();
        _clearPw = false;
        _urlCtrl.text = url;
        _saving = false;
      });
      await _loadQr(saved.id, url);
    } catch (e) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = e.toString();
        });
      }
    } finally {
      api.close();
    }
  }

  Future<void> _loadQr(int shareId, String url) async {
    setState(() => _loadingQr = true);
    final api = ApiClient(
      baseUrl: widget.config.serverUrl,
      token: widget.config.deviceToken,
    );
    try {
      final bytes = await api.fetchShareQrBytes(shareId, url);
      if (mounted) setState(() => _qrBytes = bytes);
    } catch (_) {
    } finally {
      api.close();
      if (mounted) setState(() => _loadingQr = false);
    }
  }

  Future<void> _copyLink() async {
    final url = _urlCtrl.text.trim();
    if (url.isEmpty) return;
    await Clipboard.setData(ClipboardData(text: url));
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Đã sao chép: $url')),
      );
    }
  }

  Future<void> _shareLinkExternal() async {
    final url = _urlCtrl.text.trim();
    if (url.isEmpty) return;
    await SharePlus.instance.share(
      ShareParams(
        text: '${_result?.title ?? _titleCtrl.text.trim()}\n$url',
        subject: _result?.title ?? 'Chia sẻ từ UpAnh',
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.viewInsetsOf(context).bottom;

    return Padding(
      padding: EdgeInsets.fromLTRB(20, 14, 20, bottomInset + 20),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(9),
                  decoration: BoxDecoration(
                    color: AppTheme.indigo.withValues(alpha: 0.2),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: const Icon(Icons.link_rounded, color: AppTheme.cyan),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        _result == null
                            ? 'Tạo liên kết chia sẻ'
                            : 'Chia sẻ & Quản lý link',
                        style: const TextStyle(
                            fontSize: 17, fontWeight: FontWeight.w700),
                      ),
                      Text(
                        _targetLabel(),
                        style: const TextStyle(
                            fontSize: 12, color: Colors.white60),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  onPressed: () => Navigator.pop(context, _result),
                  icon: const Icon(Icons.close),
                ),
              ],
            ),
            const SizedBox(height: 14),
            TextField(
              controller: _titleCtrl,
              decoration: const InputDecoration(
                labelText: 'Tiêu đề chia sẻ',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _descCtrl,
              decoration: const InputDecoration(
                labelText: 'Lời nhắn (không bắt buộc)',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _pwCtrl,
              obscureText: !_showPw,
              decoration: InputDecoration(
                labelText: 'Mật khẩu bảo vệ (để trống = công khai)',
                border: const OutlineInputBorder(),
                suffixIcon: IconButton(
                  icon: Icon(_showPw ? Icons.visibility_off : Icons.visibility),
                  onPressed: () => setState(() => _showPw = !_showPw),
                ),
              ),
            ),
            if (_result?.hasPassword == true)
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Xóa mật khẩu hiện tại',
                    style: TextStyle(fontSize: 13)),
                value: _clearPw,
                onChanged: (v) => setState(() => _clearPw = v ?? false),
              ),
            const SizedBox(height: 10),
            const Text('Thời hạn liên kết:',
                style: TextStyle(fontSize: 12, color: Colors.white70)),
            const SizedBox(height: 6),
            Wrap(
              spacing: 8,
              children: [
                if (_result != null)
                  ChoiceChip(
                    label: const Text('Giữ nguyên'),
                    selected: _expiryChoice == 'keep',
                    onSelected: (_) => setState(() => _expiryChoice = 'keep'),
                  ),
                ChoiceChip(
                  label: const Text('Vĩnh viễn'),
                  selected: _expiryChoice == '0',
                  onSelected: (_) => setState(() => _expiryChoice = '0'),
                ),
                ChoiceChip(
                  label: const Text('24 giờ'),
                  selected: _expiryChoice == '24',
                  onSelected: (_) => setState(() => _expiryChoice = '24'),
                ),
                ChoiceChip(
                  label: const Text('7 ngày'),
                  selected: _expiryChoice == '168',
                  onSelected: (_) => setState(() => _expiryChoice = '168'),
                ),
                ChoiceChip(
                  label: const Text('30 ngày'),
                  selected: _expiryChoice == '720',
                  onSelected: (_) => setState(() => _expiryChoice = '720'),
                ),
              ],
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Cho phép tải file gốc & tải ZIP',
                  style: TextStyle(fontSize: 13.5)),
              value: _allowDownload,
              onChanged: (v) => setState(() => _allowDownload = v),
            ),
            if (_error != null) ...[
              Text(_error!, style: const TextStyle(color: AppTheme.danger)),
              const SizedBox(height: 8),
            ],
            FilledButton.icon(
              onPressed: _saving ? null : _submit,
              icon: _saving
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.check_rounded),
              label: Text(
                _result == null
                    ? 'Tạo link chia sẻ ngay'
                    : 'Cập nhật cấu hình link',
              ),
            ),

            if (_result != null) ...[
              const Divider(height: 26),
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: (_tunnel?.hasPublicUrl ?? false)
                      ? AppTheme.success.withValues(alpha: 0.14)
                      : AppTheme.warning.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: (_tunnel?.hasPublicUrl ?? false)
                        ? AppTheme.success.withValues(alpha: 0.45)
                        : AppTheme.warning.withValues(alpha: 0.45),
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Icon(
                          (_tunnel?.hasPublicUrl ?? false)
                              ? Icons.public_rounded
                              : Icons.vpn_lock_rounded,
                          size: 18,
                          color: (_tunnel?.hasPublicUrl ?? false)
                              ? AppTheme.success
                              : AppTheme.warning,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            (_tunnel?.hasPublicUrl ?? false)
                                ? 'Link Public Internet — ai cũng mở được (không cần Tailscale)'
                                : 'Đang dùng link nội bộ Tailscale — người ngoài sẽ không mở được',
                            style: const TextStyle(
                                fontSize: 12, fontWeight: FontWeight.w600),
                          ),
                        ),
                      ],
                    ),
                    if (_tunnel == null || !_tunnel!.hasPublicUrl) ...[
                      const SizedBox(height: 8),
                      FilledButton.icon(
                        style: FilledButton.styleFrom(
                          backgroundColor: AppTheme.cyan,
                          foregroundColor: Colors.black,
                        ),
                        onPressed:
                            _togglingTunnel ? null : _enablePublicTunnel,
                        icon: _togglingTunnel
                            ? const SizedBox(
                                width: 16,
                                height: 16,
                                child: CircularProgressIndicator(
                                    strokeWidth: 2, color: Colors.black),
                              )
                            : const Icon(Icons.public_rounded, size: 18),
                        label: Text(_togglingTunnel
                            ? 'Đang mở đường hầm Public (~3s)...'
                            : 'Bật Public Internet ngay (không cần Tailscale)'),
                      ),
                    ] else ...[
                      const SizedBox(height: 6),
                      Wrap(
                        spacing: 8,
                        children: [
                          ChoiceChip(
                            label: const Text('Public Internet'),
                            selected: _usePublicBase,
                            onSelected: (_) {
                              setState(() => _usePublicBase = true);
                              final u = _buildShareUrl(_result!.token);
                              _urlCtrl.text = u;
                              _loadQr(_result!.id, u);
                            },
                          ),
                          ChoiceChip(
                            label: const Text('Tailscale nội bộ'),
                            selected: !_usePublicBase,
                            onSelected: (_) {
                              setState(() => _usePublicBase = false);
                              final u = _buildShareUrl(_result!.token);
                              _urlCtrl.text = u;
                              _loadQr(_result!.id, u);
                            },
                          ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _urlCtrl,
                readOnly: true,
                style: const TextStyle(fontFamily: 'monospace', fontSize: 12.5),
                decoration: const InputDecoration(
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: _copyLink,
                      icon: const Icon(Icons.copy_rounded, size: 18),
                      label: const Text('Sao chép'),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: FilledButton.icon(
                      style: FilledButton.styleFrom(
                          backgroundColor: AppTheme.indigo),
                      onPressed: _shareLinkExternal,
                      icon: const Icon(Icons.send_rounded, size: 18),
                      label: const Text('Gửi qua App'),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              if (_loadingQr)
                const Center(
                    child: Padding(
                  padding: EdgeInsets.all(8),
                  child: CircularProgressIndicator(strokeWidth: 2),
                ))
              else if (_qrBytes != null)
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: AppTheme.surface2,
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Row(
                    children: [
                      ClipRRect(
                        borderRadius: BorderRadius.circular(10),
                        child: Container(
                          color: Colors.white,
                          padding: const EdgeInsets.all(4),
                          child: Image.memory(
                            _qrBytes!,
                            width: 96,
                            height: 96,
                          ),
                        ),
                      ),
                      const SizedBox(width: 14),
                      const Expanded(
                        child: Text(
                          'Đưa mã QR này cho bạn bè quét để mở xem & tải ảnh/thư mục trực tiếp (qua Tailscale hoặc LAN).',
                          style: TextStyle(fontSize: 12, color: Colors.white70),
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ],
        ),
      ),
    );
  }
}
