import 'package:flutter/material.dart';

import '../data/chat_controller.dart';
import '../data/process_info.dart';
import '../nextgen_l10n.dart';
import '../theme/nextgen_theme.dart';
import 'widgets.dart';

class NgProcessBadge extends StatelessWidget {
  const NgProcessBadge({super.key, required this.chat});

  final NgChatController chat;

  @override
  Widget build(BuildContext context) {
    final live = chat.liveProcesses;
    if (live.isEmpty) return const SizedBox.shrink();
    final c = NgColors.of(context);
    final radius = BorderRadius.circular(10);
    final label = ngL.ng_shell_count(live.length);
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Align(
        alignment: AlignmentDirectional.centerStart,
        child: SizedBox(
          height: 30,
          child: NgGlassPane(
            borderRadius: radius,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: c.glass ? null : c.input,
                gradient: c.glass
                    ? LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [c.glassTop, c.glassBottom],
                      )
                    : null,
                borderRadius: radius,
                border: Border.all(color: c.glass ? c.strokeStrong : c.stroke),
              ),
              child: Material(
                color: Colors.transparent,
                child: InkWell(
                  borderRadius: radius,
                  onTap: () => showNgProcessSheet(context, chat),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 9),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        _ProcessGlyph(color: c.text2, accent: c.accent),
                        const SizedBox(width: 7),
                        Text(
                          label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: NgType.label.copyWith(
                            color: c.text,
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _ProcessGlyph extends StatelessWidget {
  const _ProcessGlyph({required this.color, required this.accent});

  final Color color;
  final Color accent;

  @override
  Widget build(BuildContext context) => CustomPaint(
    size: const Size(13, 13),
    painter: _ProcessGlyphPainter(color: color, accent: accent),
  );
}

class _ProcessGlyphPainter extends CustomPainter {
  const _ProcessGlyphPainter({required this.color, required this.accent});

  final Color color;
  final Color accent;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint();
    const step = 3.1;
    const dot = 0.95;
    for (var row = 0; row < 4; row++) {
      for (var col = 0; col < 4; col++) {
        paint.color = col < 2 ? accent : color.withValues(alpha: 0.72);
        canvas.drawCircle(
          Offset(2.1 + col * step, 2.1 + row * step),
          dot,
          paint,
        );
      }
    }
  }

  @override
  bool shouldRepaint(_ProcessGlyphPainter old) =>
      old.color != color || old.accent != accent;
}

Future<void> showNgProcessSheet(BuildContext context, NgChatController chat) =>
    showNgSheet<void>(
      context,
      builder: (context) => SafeArea(
        child: AnimatedBuilder(
          animation: chat,
          builder: (context, _) {
            final c = NgColors.of(context);
            final live = chat.liveProcesses;
            return Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
                  child: Row(
                    children: [
                      _ProcessGlyph(color: c.text2, accent: c.accent),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          ngL.background_process_report,
                          style: NgType.title.copyWith(color: c.text),
                        ),
                      ),
                      if (live.isNotEmpty)
                        Text(
                          '${live.length}',
                          style: NgType.label.copyWith(color: c.text3),
                        ),
                    ],
                  ),
                ),
                for (final process in live)
                  _ProcessRow(
                    key: ValueKey('ng-process-${process.id}'),
                    process: process,
                    chat: chat,
                  ),
                const SizedBox(height: 8),
              ],
            );
          },
        ),
      ),
    );

class _ProcessRow extends StatelessWidget {
  const _ProcessRow({super.key, required this.process, required this.chat});

  final NgProcess process;
  final NgChatController chat;

  @override
  Widget build(BuildContext context) {
    final c = NgColors.of(context);
    final meta = [
      if (process.pid != null) 'PID ${process.pid}',
      if (process.uptimeSeconds > 0) _shortDuration(process.uptimeSeconds),
      if (process.cwd.isNotEmpty) process.cwd,
    ].join(' · ');
    return ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 24),
      leading: _ProcessGlyph(color: c.text2, accent: c.accent),
      title: Text(
        process.label,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: NgType.code.copyWith(color: c.text, fontSize: 12.5),
      ),
      subtitle: meta.isEmpty
          ? null
          : Text(
              meta,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: NgType.caption.copyWith(color: c.text3),
            ),
      trailing: IconButton(
        key: ValueKey('ng-process-stop-${process.id}'),
        tooltip: ngL.ng_stop,
        icon: Icon(Icons.stop_circle_outlined, color: c.danger),
        onPressed: () => _stop(context, process),
      ),
    );
  }

  Future<void> _stop(BuildContext context, NgProcess process) async {
    final ok = await ngConfirm(
      context,
      title: ngL.ng_stop,
      body: process.label,
      confirm: ngL.ng_stop,
    );
    if (!ok || !context.mounted) return;
    final stopped = await chat.stopProcess(process);
    if (!context.mounted || stopped) return;
    ngToast(context, ngL.ng_couldn_t_stop(process.label));
  }
}

String _shortDuration(int seconds) {
  if (seconds < 60) return '${seconds}s';
  final minutes = seconds ~/ 60;
  if (minutes < 60) return '${minutes}m';
  final hours = minutes ~/ 60;
  final rest = minutes % 60;
  return rest == 0 ? '${hours}h' : '${hours}h ${rest}m';
}
