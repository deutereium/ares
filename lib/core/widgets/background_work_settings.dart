import 'package:flutter/material.dart';

import '../l10n/l10n.dart';
import '../services/background_work_prefs.dart';
import '../../nextgen/theme/nextgen_theme.dart';
import '../../nextgen/ui/widgets.dart';

/// Device-local controls, intentionally independent of dashboard/model reads.
class BackgroundWorkSettings extends StatefulWidget {
  final Future<bool> Function()? openBatterySettings;

  const BackgroundWorkSettings({super.key, this.openBatterySettings});

  @override
  State<BackgroundWorkSettings> createState() => _BackgroundWorkSettingsState();
}

class _BackgroundWorkSettingsState extends State<BackgroundWorkSettings> {
  bool _saving = false;
  bool _opening = false;

  Future<void> _setEnabled(bool enabled) async {
    setState(() => _saving = true);
    try {
      await BackgroundWorkPrefsStore.setEnabled(enabled);
    } catch (_) {
      if (mounted) _showError(context.l10n.background_work_save_failed);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _openBatterySettings() async {
    setState(() => _opening = true);
    var opened = false;
    try {
      opened =
          await (widget.openBatterySettings ??
              BackgroundWorkPlatform.openBatterySettings)();
    } catch (_) {
      // Optional platform integration must not turn a tap into a crash.
    }
    if (!mounted) return;
    setState(() => _opening = false);
    if (!opened) _showError(context.l10n.battery_settings_unavailable);
  }

  void _showError(String message) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    final c = NgColors.of(context);
    return NgCard(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ValueListenableBuilder<bool>(
            valueListenable: backgroundWorkEnabled,
            builder: (context, enabled, _) => SwitchListTile(
              contentPadding: EdgeInsets.zero,
              secondary: const Icon(Icons.sync_outlined),
              title: Text(context.l10n.keep_chats_active_in_background),
              subtitle: Text(context.l10n.background_work_description),
              value: enabled,
              onChanged: _saving ? null : _setEnabled,
            ),
          ),
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  context.l10n.background_work_limits,
                  style: NgType.caption.copyWith(color: c.text3),
                ),
                const SizedBox(height: 6),
                Text(
                  context.l10n.background_work_disclosure,
                  style: NgType.caption.copyWith(color: c.text3),
                ),
              ],
            ),
          ),
          Divider(height: 1, color: c.stroke),
          NgRow(
            icon: Icons.battery_saver_outlined,
            title: context.l10n.battery_optimisation_settings,
            subtitle: context.l10n.battery_optimisation_description,
            trailing: Icon(Icons.open_in_new, size: 16, color: c.text3),
            onTap: _opening ? null : _openBatterySettings,
          ),
        ],
      ),
    );
  }
}
