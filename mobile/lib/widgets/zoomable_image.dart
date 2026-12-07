import 'dart:io';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:photo_manager/photo_manager.dart';

class ZoomableImageWidget extends StatefulWidget {
  final Widget child;
  final ValueChanged<bool>? onZoomChanged;
  final VoidCallback? onSingleTap;
  final VoidCallback? onDismiss;
  final ValueChanged<double>? onDismissProgress;
  final double maxScale;

  const ZoomableImageWidget({
    super.key,
    required this.child,
    this.onZoomChanged,
    this.onSingleTap,
    this.onDismiss,
    this.onDismissProgress,
    this.maxScale = 5.0,
  });

  @override
  State<ZoomableImageWidget> createState() => _ZoomableImageWidgetState();
}

class _ZoomableImageWidgetState extends State<ZoomableImageWidget>
    with TickerProviderStateMixin {
  final TransformationController _transformCtrl = TransformationController();
  late final AnimationController _zoomAnimCtrl;
  Animation<Matrix4>? _zoomAnim;

  late final AnimationController _dismissAnimCtrl;
  Animation<double>? _dismissAnim;

  TapDownDetails? _doubleTapDetails;
  bool _isZoomed = false;
  double _dragDy = 0.0;

  @override
  void initState() {
    super.initState();
    _zoomAnimCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 220),
    )..addListener(() {
        final anim = _zoomAnim;
        if (anim != null) {
          _transformCtrl.value = anim.value;
        }
      });

    _dismissAnimCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 200),
    )..addListener(() {
        final anim = _dismissAnim;
        if (anim != null) {
          setState(() => _dragDy = anim.value);
          widget.onDismissProgress?.call((_dragDy.abs() / 240.0).clamp(0.0, 1.0));
        }
      });

    _transformCtrl.addListener(_handleTransformChange);
  }

  @override
  void dispose() {
    _transformCtrl.removeListener(_handleTransformChange);
    _transformCtrl.dispose();
    _zoomAnimCtrl.dispose();
    _dismissAnimCtrl.dispose();
    super.dispose();
  }

  void _handleTransformChange() {
    final scale = _transformCtrl.value.getMaxScaleOnAxis();
    final nextZoomed = scale > 1.04;
    if (nextZoomed != _isZoomed) {
      _isZoomed = nextZoomed;
      widget.onZoomChanged?.call(_isZoomed);
      if (mounted) setState(() {});
    }
  }

  void _animateMatrixTo(Matrix4 target) {
    _zoomAnimCtrl.stop();
    _zoomAnim = Matrix4Tween(
      begin: _transformCtrl.value,
      end: target,
    ).animate(CurvedAnimation(parent: _zoomAnimCtrl, curve: Curves.easeOutCubic));
    _zoomAnimCtrl.forward(from: 0);
  }

  void _handleDoubleTap() {
    if (_dragDy.abs() > 2) return;
    final currentScale = _transformCtrl.value.getMaxScaleOnAxis();
    if (currentScale > 1.05) {
      _animateMatrixTo(Matrix4.identity());
      return;
    }

    final tapPos = _doubleTapDetails?.localPosition;
    const targetScale = 2.6;
    if (tapPos == null) {
      _animateMatrixTo(Matrix4.diagonal3Values(targetScale, targetScale, 1.0));
      return;
    }

    final tx = -tapPos.dx * (targetScale - 1.0);
    final ty = -tapPos.dy * (targetScale - 1.0);
    final target = Matrix4.diagonal3Values(targetScale, targetScale, 1.0)
      ..setTranslationRaw(tx, ty, 0.0);
    _animateMatrixTo(target);
  }

  void _onVerticalDragUpdate(DragUpdateDetails details) {
    if (_isZoomed || widget.onDismiss == null) return;
    setState(() {
      _dragDy += details.delta.dy;
    });
    widget.onDismissProgress?.call((_dragDy.abs() / 240.0).clamp(0.0, 1.0));
  }

  void _onVerticalDragEnd(DragEndDetails details) {
    if (_isZoomed || widget.onDismiss == null) return;
    final vy = details.velocity.pixelsPerSecond.dy;
    if (_dragDy.abs() > 110 || vy.abs() > 650) {
      widget.onDismiss!.call();
      return;
    }

    _dismissAnimCtrl.stop();
    _dismissAnim = Tween<double>(begin: _dragDy, end: 0.0).animate(
      CurvedAnimation(parent: _dismissAnimCtrl, curve: Curves.easeOutCubic),
    );
    _dismissAnimCtrl.forward(from: 0);
  }

  @override
  Widget build(BuildContext context) {
    final progress = (_dragDy.abs() / 260.0).clamp(0.0, 1.0);
    final dragScale = (1.0 - progress * 0.18).clamp(0.82, 1.0);

    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onTap: widget.onSingleTap,
      onDoubleTapDown: (d) => _doubleTapDetails = d,
      onDoubleTap: _handleDoubleTap,
      onVerticalDragUpdate:
          (!_isZoomed && widget.onDismiss != null) ? _onVerticalDragUpdate : null,
      onVerticalDragEnd:
          (!_isZoomed && widget.onDismiss != null) ? _onVerticalDragEnd : null,
      child: Transform.translate(
        offset: Offset(0, _dragDy),
        child: Transform.scale(
          scale: dragScale,
          child: InteractiveViewer(
            transformationController: _transformCtrl,
            clipBehavior: Clip.none,
            minScale: 1.0,
            maxScale: widget.maxScale,
            panEnabled: _isZoomed,
            scaleEnabled: true,
            child: widget.child,
          ),
        ),
      ),
    );
  }
}

class FullscreenZoomViewer extends StatefulWidget {
  final String title;
  final String? subtitle;
  final AssetEntity? localAsset;
  final String? networkUrl;
  final Map<String, String>? networkHeaders;
  final Widget? placeholder;

  const FullscreenZoomViewer({
    super.key,
    required this.title,
    this.subtitle,
    this.localAsset,
    this.networkUrl,
    this.networkHeaders,
    this.placeholder,
  });

  @override
  State<FullscreenZoomViewer> createState() => _FullscreenZoomViewerState();
}

class _FullscreenZoomViewerState extends State<FullscreenZoomViewer> {
  File? _resolvedLocalFile;
  double _dismissProgress = 0.0;
  bool _showHud = true;

  @override
  void initState() {
    super.initState();
    if (widget.localAsset != null) {
      _loadOriginFile();
    }
  }

  Future<void> _loadOriginFile() async {
    try {
      final f =
          await widget.localAsset!.file ?? await widget.localAsset!.originFile;
      if (f != null && await f.exists() && mounted) {
        setState(() => _resolvedLocalFile = f);
      }
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    final bgAlpha = (1.0 - _dismissProgress * 0.78).clamp(0.15, 1.0);

    Widget content;
    if (_resolvedLocalFile != null) {
      content = Image.file(
        _resolvedLocalFile!,
        fit: BoxFit.contain,
        gaplessPlayback: true,
      );
    } else if (widget.localAsset != null) {
      content = widget.placeholder ?? const CircularProgressIndicator();
    } else if (widget.networkUrl != null) {
      content = CachedNetworkImage(
        imageUrl: widget.networkUrl!,
        httpHeaders: widget.networkHeaders,
        fit: BoxFit.contain,
        placeholder: (_, _) =>
            widget.placeholder ?? const CircularProgressIndicator(),
        errorWidget: (_, _, _) => const Icon(
          Icons.broken_image,
          color: Colors.white54,
          size: 48,
        ),
      );
    } else {
      content = const Icon(Icons.image, color: Colors.white54, size: 48);
    }

    return Scaffold(
      backgroundColor: Colors.black.withValues(alpha: bgAlpha),
      body: Stack(
        children: [
          Positioned.fill(
            child: ZoomableImageWidget(
              onSingleTap: () => setState(() => _showHud = !_showHud),
              onDismiss: () => Navigator.of(context).pop(),
              onDismissProgress: (p) => setState(() => _dismissProgress = p),
              child: Center(child: content),
            ),
          ),
          if (_showHud && _dismissProgress < 0.15)
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: Container(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    colors: [
                      Colors.black.withValues(alpha: 0.78),
                      Colors.transparent,
                    ],
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                  ),
                ),
                child: SafeArea(
                  bottom: false,
                  child: Padding(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                    child: Row(
                      children: [
                        IconButton(
                          onPressed: () => Navigator.of(context).pop(),
                          icon:
                              const Icon(Icons.close, color: Colors.white),
                        ),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                widget.title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              if (widget.subtitle != null)
                                Text(
                                  widget.subtitle!,
                                  style: const TextStyle(
                                      color: Colors.white70, fontSize: 12),
                                ),
                            ],
                          ),
                        ),
                        const Padding(
                          padding: EdgeInsets.only(right: 12),
                          child: Text(
                            'Chạm 2 lần / Chụm để zoom',
                            style:
                                TextStyle(color: Colors.white60, fontSize: 11),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
