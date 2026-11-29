// A small origin mark on chat rows: where a session came from (Telegram,
// Discord, API, CLI, cron…). The gateway stores this in `Session.source`; the
// icon is deliberately compact so it never competes with the chat title.
import 'package:flutter/material.dart';

import '../theme/nextgen_theme.dart';

typedef _SourceStyle = ({IconData icon, Color color, String label});

_SourceStyle _style(IconData icon, Color color, String label) =>
    (icon: icon, color: color, label: label);

_SourceStyle _ngSessionSourceStyle(String source, NgColors c) {
  final s = source.trim().toLowerCase();
  if (s.contains('telegram')) {
    return _style(Icons.telegram, const Color(0xFF2AABEE), 'Telegram');
  }
  if (s.contains('discord')) {
    return _style(Icons.discord, const Color(0xFF5865F2), 'Discord');
  }
  if (s.contains('slack')) {
    return _style(Icons.chat_bubble, const Color(0xFF611F69), 'Slack');
  }
  if (s.contains('whatsapp')) {
    return _style(Icons.chat, const Color(0xFF25D366), 'WhatsApp');
  }
  if (s.contains('signal')) {
    return _style(Icons.message, const Color(0xFF3A76F0), 'Signal');
  }
  if (s.contains('webhook')) {
    return _style(Icons.webhook, c.accentText, 'Webhook');
  }
  if (s.contains('cron') || s.contains('schedule')) {
    return _style(Icons.schedule, c.warning, 'Scheduled');
  }
  if (s.contains('kanban')) {
    return _style(Icons.view_kanban_outlined, c.accentText, 'Kanban');
  }
  if (s.contains('oneshot') || s.contains('one_shot')) {
    return _style(Icons.bolt, c.text3, 'One-off run');
  }
  if (s.contains('subagent') || s.contains('agent')) {
    return _style(Icons.smart_toy, c.accentText, 'Subagent');
  }
  if (s.contains('tool')) {
    return _style(Icons.build_outlined, c.text3, 'Tool run');
  }
  if (s.contains('voice') || s.contains('speech')) {
    return _style(Icons.mic_none, c.accentText, 'Voice');
  }
  if (s.contains('email') || s.contains('mail')) {
    return _style(Icons.mail_outline, c.accentText, 'Email');
  }
  if (s.contains('mobile') || s.contains('android') || s.contains('ios')) {
    return _style(Icons.smartphone, c.text2, 'Mobile');
  }
  if (s.contains('tui') || s.contains('cli') || s.contains('shell') ||
      s.contains('terminal')) {
    return _style(Icons.terminal, c.text2, 'Terminal');
  }
  if (s.contains('api') || s.contains('http')) {
    return _style(Icons.api, c.accentText, 'API');
  }
  if (s.contains('web')) {
    return _style(Icons.language, c.accentText, 'Web');
  }
  if (s.contains('desktop') || s.contains('gui') || s.contains('local')) {
    return _style(Icons.computer_rounded, c.text2, 'This device');
  }
  if (s.isEmpty) {
    return _style(Icons.chat_bubble_outline, c.textMuted, 'Unknown');
  }
  return _style(Icons.chat_bubble_outline, c.text3, s);
}

class NgSessionSourceBadge extends StatelessWidget {
  const NgSessionSourceBadge({super.key, required this.source});

  final String source;

  @override
  Widget build(BuildContext context) {
    final c = NgColors.of(context);
    final style = _ngSessionSourceStyle(source, c);
    return Tooltip(
      message: style.label,
      child: Container(
        key: Key('ng-session-source-${source.trim().toLowerCase()}'),
        width: 18,
        height: 18,
        decoration: BoxDecoration(
          color: c.well,
          borderRadius: BorderRadius.circular(5),
        ),
        alignment: Alignment.center,
        child: Icon(style.icon, size: 12, color: style.color),
      ),
    );
  }
}
