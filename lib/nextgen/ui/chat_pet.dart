// The chat mascot: the same petdex sprite Hermes Desktop and the TUI animate,
// floating over the transcript. It reacts to live turns, can be dragged out of
// the way and tapped for a little affection without writing anything to chat.
import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/models/hermes_pet.dart';
import '../../core/widgets/hermes_pet_sprite.dart';
import '../data/chat_controller.dart';
import '../data/ng_pets.dart';
import '../nextgen_l10n.dart';
import '../theme/nextgen_theme.dart';

class NgChatPetOverlay extends StatefulWidget {
  const NgChatPetOverlay({
    super.key,
    required this.chat,
    required this.pets,
    required this.bottomInset,
  });

  final NgChatController chat;
  final NgPets pets;

  /// Height of the dock and composer, already reserved by the transcript.
  final double bottomInset;

  @override
  State<NgChatPetOverlay> createState() => _NgChatPetOverlayState();
}

class _NgChatPetOverlayState extends State<NgChatPetOverlay> {
  static const double _edge = 10;
  static const Duration _cheerFor = Duration(milliseconds: 1500);
  static const Duration _heartsFor = Duration(milliseconds: 1200);

  Offset? _position;
  Offset? _displayPosition;
  Offset? _dragOrigin;
  Offset? _dragStart;
  Size _viewport = Size.zero;
  DateTime? _cheerUntil;
  Timer? _cheerTimer;
  int _hearts = 0;

  @override
  void initState() {
    super.initState();
    widget.chat.addListener(_sync);
    widget.pets.addListener(_sync);
    widget.pets.gateway.addListener(_onGateway);
    final saved = widget.pets.prefsPosition();
    _position = saved;
    // A chat pet is opportunistic: probe only after the gateway is up, and
    // never make the chat wait on its sheet. Deferred to after the frame so
    // the first layout settles before metadata arrives.
    WidgetsBinding.instance.addPostFrameCallback((_) => _ensureLoaded());
  }

  void _ensureLoaded() {
    if (!mounted) return;
    if (!widget.pets.gateway.state.isConnected) return;
    if (!widget.pets.supported && widget.pets.error == null) {
      unawaited(widget.pets.load());
    }
  }

  void _onGateway() {
    _ensureLoaded();
    _sync();
  }

  @override
  void didUpdateWidget(covariant NgChatPetOverlay old) {
    super.didUpdateWidget(old);
    if (!identical(old.chat, widget.chat)) {
      old.chat.removeListener(_sync);
      widget.chat.addListener(_sync);
    }
    if (!identical(old.pets, widget.pets)) {
      old.pets.removeListener(_sync);
      old.pets.gateway.removeListener(_onGateway);
      widget.pets.addListener(_sync);
      widget.pets.gateway.addListener(_onGateway);
      _position = widget.pets.prefsPosition();
      WidgetsBinding.instance.addPostFrameCallback((_) => _ensureLoaded());
    }
  }

  @override
  void dispose() {
    widget.chat.removeListener(_sync);
    widget.pets.removeListener(_sync);
    widget.pets.gateway.removeListener(_onGateway);
    _cheerTimer?.cancel();
    super.dispose();
  }

  void _sync() {
    if (mounted) setState(() {});
  }

  void _cheer() {
    HapticFeedback.lightImpact();
    setState(() {
      _cheerUntil = DateTime.now().add(_cheerFor);
      _hearts++;
    });
    _cheerTimer?.cancel();
    _cheerTimer = Timer(_cheerFor, () {
      if (!mounted) return;
      setState(() => _cheerUntil = null);
    });
  }

  HermesPetState _state() {
    final pets = widget.pets;
    final chat = widget.chat;
    if (_cheerUntil != null && DateTime.now().isBefore(_cheerUntil!)) {
      return HermesPetState.jump;
    }
    if (chat.request != null) return HermesPetState.waiting;
    // `serverRequests` only announces arrivals, so a resolved request can
    // leave the controller waiting; the chat's live request set wins.
    if (pets.state == HermesPetState.waiting) {
      return chat.running ? HermesPetState.run : HermesPetState.idle;
    }
    if (pets.state == HermesPetState.idle && chat.running) {
      // Quiet stretches while the gateway thinks still read as work.
      return HermesPetState.run;
    }
    return pets.state;
  }

  String? _bubble() {
    final chat = widget.chat;
    if (chat.request != null) return ngL.hermes_is_waiting_for_input;
    if (chat.running) {
      final frame = chat.thinkingFrame ?? chat.status;
      return frame == null || frame.isEmpty ? ngL.ng_working : frame;
    }
    return null;
  }

  Offset _clamp(Offset value, Size pet, Size viewport) {
    final maxX = math.max(_edge, viewport.width - pet.width - _edge);
    final maxY = math.max(
      _edge,
      viewport.height - widget.bottomInset - pet.height - _edge,
    );
    return Offset(
      value.dx.clamp(_edge, maxX).toDouble(),
      value.dy.clamp(_edge, maxY).toDouble(),
    );
  }

  Offset _defaultPosition(Size pet, Size viewport) {
    return _clamp(
      Offset(_edge, viewport.height - widget.bottomInset - pet.height - 18),
      pet,
      viewport,
    );
  }

  void _dragStarted(DragStartDetails details) {
    final pet = _petSize();
    if (pet.isEmpty) return;
    _dragStart = _displayPosition ?? _defaultPosition(pet, _viewport);
    _dragOrigin = details.globalPosition;
  }

  void _dragged(DragUpdateDetails details) {
    final start = _dragStart;
    final origin = _dragOrigin;
    final pet = _petSize();
    if (start == null || origin == null || pet.isEmpty) return;
    final next = _clamp(
      start + (details.globalPosition - origin),
      pet,
      _viewport,
    );
    setState(() {
      _position = next;
      _displayPosition = next;
    });
  }

  void _dragEnded(DragEndDetails details) {
    _dragStart = null;
    _dragOrigin = null;
    final pos = _position;
    if (pos != null) widget.pets.savePrefsPosition(pos);
  }

  Size _petSize() {
    final info = widget.pets.info;
    if (info == null) return Size.zero;
    final scale = info.scale.clamp(0.1, 3.0).toDouble();
    return Size(info.frameWidth * scale, info.frameHeight * scale);
  }

  @override
  Widget build(BuildContext context) {
    final pets = widget.pets;
    if (!pets.hasSprite) return const SizedBox.shrink();
    final c = NgColors.of(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        final viewport = Size(constraints.maxWidth, constraints.maxHeight);
        if (viewport != _viewport) _viewport = viewport;
        final pet = _petSize();
        if (pet.isEmpty) return const SizedBox.shrink();
        final base = _position ?? _defaultPosition(pet, viewport);
        final pos = _clamp(base, pet, viewport);
        _displayPosition = pos;
        final state = _state();
        final bubble = _bubble();
        final above = pos.dy > 84;
        final bubbleWidth = math.min(
          196.0,
          math.max(120.0, viewport.width - 16),
        );
        final bubbleLeft = pos.dx
            .clamp(8.0, math.max(8.0, viewport.width - bubbleWidth - 8))
            .toDouble();
        return Stack(
          children: [
            Positioned(
              left: pos.dx,
              top: pos.dy,
              width: pet.width,
              height: pet.height,
              child: Stack(
                clipBehavior: Clip.none,
                children: [
                  GestureDetector(
                    key: const ValueKey('ng-chat-pet'),
                    behavior: HitTestBehavior.opaque,
                    onTap: _cheer,
                    onPanStart: _dragStarted,
                    onPanUpdate: _dragged,
                    onPanEnd: _dragEnded,
                    child: Semantics(
                      button: true,
                      label: ngL.ng_pets,
                      child: HermesPetSprite(
                        key: ValueKey(
                          'ng-chat-pet-${pets.info?.spritesheetRevision ?? 'pet'}',
                        ),
                        info: pets.info!,
                        bytes: pets.sheetBytes!,
                        state: state,
                      ),
                    ),
                  ),
                  if (_hearts > 0)
                    Positioned.fill(
                      child: IgnorePointer(
                        child: _PetHearts(
                          key: ValueKey('ng-chat-pet-hearts-$_hearts'),
                          color: c.accent,
                          duration: _heartsFor,
                        ),
                      ),
                    ),
                ],
              ),
            ),
            if (bubble != null)
              Positioned(
                left: bubbleLeft,
                width: bubbleWidth,
                top: above ? null : pos.dy + pet.height + 6,
                bottom: above ? viewport.height - pos.dy + 6 : null,
                child: IgnorePointer(
                  child: Container(
                    key: const ValueKey('ng-chat-pet-bubble'),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 7,
                    ),
                    decoration: BoxDecoration(
                      color: c.surface2,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: c.stroke),
                    ),
                    child: Text(
                      bubble,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: NgType.caption.copyWith(color: c.text2),
                    ),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}

class _PetHearts extends StatefulWidget {
  const _PetHearts({super.key, required this.color, required this.duration});

  final Color color;
  final Duration duration;

  @override
  State<_PetHearts> createState() => _PetHeartsState();
}

class _PetHeartsState extends State<_PetHearts>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: widget.duration,
  )..forward();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final hearts = List.generate(7, (i) => i);
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, _) {
        final t = Curves.easeOutCubic.transform(_controller.value);
        final fade = (1 - _controller.value).clamp(0.0, 1.0);
        return Stack(
          clipBehavior: Clip.none,
          alignment: Alignment.bottomCenter,
          children: [
            for (final i in hearts)
              Positioned(
                bottom: 2,
                child: Transform.translate(
                  offset: Offset(
                    math.sin(t * math.pi * 2 + i) * (10 + i * 2),
                    -t * (34 + i * 6),
                  ),
                  child: Opacity(
                    opacity: fade,
                    child: Icon(
                      Icons.favorite,
                      size: 9.0 + (i % 3) * 3,
                      color: widget.color,
                    ),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}
