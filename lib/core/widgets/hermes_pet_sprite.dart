// Animated petdex spritesheet renderer. The gateway sends one sheet plus frame
// geometry; the client slices frames locally so a multi-MB sheet crosses the
// socket once and animation costs no further traffic.
import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../models/hermes_pet.dart';

/// Draws one animation state of a petdex spritesheet.
///
/// [bytes] must be the decoded sheet from `pet.info` (or the disk cache). The
/// decoded image is shared across sprites that hold the same byte set, so
/// rebuilding the chat page does not decode the multi-MB sheet again. The
/// animation timer is disposed with the widget.
class HermesPetSprite extends StatefulWidget {
  const HermesPetSprite({
    super.key,
    required this.info,
    required this.bytes,
    this.state = HermesPetState.idle,
    this.scaleOverride,
  });

  final HermesPetInfo info;
  final Uint8List bytes;
  final HermesPetState state;

  /// Optional display scale for previews (the gateway's scale is the default).
  final double? scaleOverride;

  @override
  State<HermesPetSprite> createState() => _HermesPetSpriteState();
}

/// Shared decoded sheets. A chat switch destroys and recreates the sprite, so
/// a per-widget decode paid for the same multi-MB WebP on every switch. The
/// cache keeps the original handle and hands each sprite a clone: a widget can
/// dispose its handle without touching the cached image, and eviction only
/// releases the native data once every clone is gone.
class _PetSheetCache {
  static const _maxEntries = 2;
  static final Map<Uint8List, ui.Image> _images = {};
  static final Map<Uint8List, Future<ui.Image>> _pending = {};

  static Future<ui.Image> decode(Uint8List bytes) {
    final cached = _acquire(bytes);
    if (cached != null) return Future.value(cached);
    final pending = _pending[bytes];
    if (pending != null) return pending.then((image) => image.clone());

    final future = decodeImageFromList(bytes).then(
      (image) {
        _pending.remove(bytes);
        _images.remove(bytes)?.dispose();
        _images[bytes] = image;
        while (_images.length > _maxEntries) {
          _images.remove(_images.keys.first)?.dispose();
        }
        return image;
      },
      onError: (Object error, StackTrace stack) {
        _pending.remove(bytes);
        Error.throwWithStackTrace(error, stack);
      },
    );
    _pending[bytes] = future;
    return future.then((image) => image.clone());
  }

  static ui.Image? _acquire(Uint8List bytes) {
    final image = _images.remove(bytes);
    if (image == null) return null;
    _images[bytes] = image;
    return image.clone();
  }
}

class _HermesPetSpriteState extends State<HermesPetSprite> {
  /// An idle mascot is decoration, not information. Left looping forever it
  /// keeps producing frames even when nothing about the app changes, and where
  /// the pet overlaps the composer's glass every frame re-filters the backdrop
  /// and re-rasterizes a large slab of the window. Play a few idle loops, then
  /// rest on the standing frame until the state changes.
  static const _idleBudget = Duration(seconds: 6);

  ui.Image? _image;
  Uint8List? _decodedFrom;
  Timer? _timer;
  Timer? _restTimer;
  int _frame = 0;
  bool? _tickerEnabled;
  bool? _reduceMotion;

  @override
  void initState() {
    super.initState();
    _decode();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final tickerEnabled = TickerMode.valuesOf(context).enabled;
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    if (tickerEnabled == _tickerEnabled && reduceMotion == _reduceMotion) {
      return;
    }
    _tickerEnabled = tickerEnabled;
    _reduceMotion = reduceMotion;
    _syncLoop();
  }

  @override
  void didUpdateWidget(covariant HermesPetSprite old) {
    super.didUpdateWidget(old);
    if (!identical(old.bytes, widget.bytes)) _decode();
    if (old.state != widget.state ||
        old.info.loopMs != widget.info.loopMs ||
        old.info.frameCountFor(widget.state) !=
            widget.info.frameCountFor(widget.state)) {
      _syncLoop();
    }
  }

  Future<void> _decode() async {
    final bytes = widget.bytes;
    if (bytes.isEmpty) {
      _replaceImage(null, bytes);
      return;
    }
    try {
      final image = await _PetSheetCache.decode(bytes);
      _replaceImage(image, bytes);
    } catch (_) {
      _replaceImage(null, bytes);
    }
  }

  void _replaceImage(ui.Image? image, Uint8List from) {
    if (!mounted || !identical(from, widget.bytes)) {
      image?.dispose();
      return;
    }
    final previous = _image;
    setState(() {
      _image = image;
      _decodedFrom = from;
    });
    previous?.dispose();
  }

  /// Advances one spritesheet frame per step instead of rebuilding on every
  /// display vsync.
  ///
  /// The sheet only has `frameCountFor(state)` frames per `loopMs` (six frames
  /// over 1.1 s by default), so a vsync-driven loop rebuilds and repaints the
  /// page roughly ten times more often than the art changes. A periodic timer
  /// at the sheet's real frame rate keeps an idle mascot cheap on desktop and
  /// mobile alike.
  void _syncLoop() {
    _timer?.cancel();
    _timer = null;
    _restTimer?.cancel();
    _restTimer = null;
    _frame = 0;
    final frames = math.max(1, widget.info.frameCountFor(widget.state));
    final animate =
        (_tickerEnabled ?? true) && !(_reduceMotion ?? false) && frames > 1;
    if (!animate) return;
    final loopMs = math.max(1, widget.info.loopMs);
    final step = math.max(1, (loopMs / frames).round());
    _timer = Timer.periodic(Duration(milliseconds: step), (_) {
      if (!mounted) return;
      setState(() => _frame = (_frame + 1) % frames);
    });
    if (widget.state == HermesPetState.idle) {
      _restTimer = Timer(_idleBudget, _rest);
    }
  }

  void _rest() {
    if (!mounted) return;
    _timer?.cancel();
    _timer = null;
    if (_frame != 0) setState(() => _frame = 0);
  }

  @override
  void dispose() {
    _timer?.cancel();
    _restTimer?.cancel();
    _image?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final image = _image;
    final scale = (widget.scaleOverride ?? widget.info.scale)
        .clamp(0.1, 3.0)
        .toDouble();
    final width = widget.info.frameWidth * scale;
    final height = widget.info.frameHeight * scale;
    if (image == null || identical(_decodedFrom, widget.bytes) == false) {
      return SizedBox(width: width, height: height);
    }
    final columns = math.max(1, (image.width / widget.info.frameWidth).floor());
    final rowIndex = widget.info.rowIndexFor(widget.state);
    final frameCount = math.max(1, widget.info.frameCountFor(widget.state));

    // The mascot sits in a full-page Stack. Without its own layer every frame
    // would dirty the chat page (including glass backdrop filters) instead of
    // this small sprite.
    return RepaintBoundary(
      child: CustomPaint(
        size: Size(width, height),
        painter: _PetSheetPainter(
          image: image,
          frameIndex: _frame.clamp(0, frameCount - 1),
          rowIndex: rowIndex,
          columns: columns,
          frameWidth: widget.info.frameWidth,
          frameHeight: widget.info.frameHeight,
        ),
      ),
    );
  }
}

class _PetSheetPainter extends CustomPainter {
  const _PetSheetPainter({
    required this.image,
    required this.frameIndex,
    required this.rowIndex,
    required this.columns,
    required this.frameWidth,
    required this.frameHeight,
  });

  final ui.Image image;
  final int frameIndex;
  final int rowIndex;
  final int columns;
  final int frameWidth;
  final int frameHeight;

  @override
  void paint(Canvas canvas, Size size) {
    final x = (frameIndex % columns) * frameWidth;
    final y = rowIndex * frameHeight;
    final maxX = image.width - frameWidth;
    final maxY = image.height - frameHeight;
    if (maxX < 0 || maxY < 0) return;
    final src = Rect.fromLTWH(
      math.min(x, maxX).toDouble(),
      math.min(y, maxY).toDouble(),
      frameWidth.toDouble(),
      frameHeight.toDouble(),
    );
    canvas.drawImageRect(
      image,
      src,
      Offset.zero & size,
      Paint()..filterQuality = ui.FilterQuality.low,
    );
  }

  @override
  bool shouldRepaint(covariant _PetSheetPainter old) =>
      old.image != image ||
      old.frameIndex != frameIndex ||
      old.rowIndex != rowIndex ||
      old.columns != columns ||
      old.frameWidth != frameWidth ||
      old.frameHeight != frameHeight;
}
