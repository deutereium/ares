// NextGen settings: the gateway you're signed in to (with Kyllene's staged
// connection check), saved gateways, appearance, and the NextGen switch.
import 'dart:convert';

import 'package:flutter/material.dart';

import '../../core/parked_automotive.dart';
import '../../core/models/connection.dart';
import '../../core/screens/settings_screen.dart';
import '../../core/services/app_licenses.dart';
import '../../core/services/background_work_prefs.dart';
import '../../core/services/notification_prefs.dart';
import '../../core/services/turn_notification_service.dart';
import '../../core/services/hermes_sign_in.dart';
import '../../core/services/legal_links.dart';
import '../data/connection_check.dart';
import '../nextgen_preferences.dart';
import '../theme/nextgen_theme.dart';
import 'models_page.dart';
import 'nextgen_scope.dart';
import 'widgets.dart';
import '../nextgen_l10n.dart';

class NgSettingsPage extends StatefulWidget {
  const NgSettingsPage({super.key, this.floating = false});

  /// Rendered inside a desktop floating window: no page chrome of its own.
  final bool floating;

  @override
  State<NgSettingsPage> createState() => _NgSettingsPageState();
}

class _NgSettingsPageState extends State<NgSettingsPage> {
  ConnectionReport? _report;
  bool _checking = false;
  String? _signedInAs;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _loadMe());
  }

  Future<void> _loadMe() async {
    final gateway = NgScope.of(context).gateway;
    try {
      final res = await gateway.dashboard.apiRequest('GET', 'auth/me');
      if (res.statusCode == 200 && mounted) {
        final user = AuthUser.fromJson(
          Map<String, dynamic>.from(jsonDecode(res.body) as Map),
        );
        setState(() => _signedInAs = user.label);
      }
    } catch (_) {
      // Shown as unknown.
    }
  }

  Future<void> _check() async {
    final conn = NgScope.of(context).connection;
    setState(() {
      _checking = true;
      _report = null;
    });
    final report = await runConnectionCheck(
      conn,
      onProgress: (r) {
        if (mounted) setState(() => _report = r);
      },
    );
    if (!mounted) return;
    setState(() {
      _checking = false;
      _report = report;
    });
  }

  /// The sidebar's row cap: how many chats show before Load more. Stepped by
  /// five so a few taps span the whole 5–50 range.
  Widget _sidebarRowsSetting(NgColors c, NgScope scope) {
    final rows = NextGenPreferences.sidebarRows(scope.prefs);
    Future<void> set(int value) async {
      await NextGenPreferences.setSidebarRows(scope.prefs, value);
      if (mounted) setState(() {});
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 8, 4, 8),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  ngL.ng_chats_in_sidebar,
                  style: NgType.body.copyWith(color: c.text),
                ),
                const SizedBox(height: 2),
                Text(
                  ngL.ng_how_many_chats_the_sidebar_lists_before_load_more,
                  style: NgType.caption.copyWith(color: c.text3),
                ),
              ],
            ),
          ),
          IconButton(
            key: const Key('ng-sidebar-rows-fewer'),
            tooltip: ngL.ng_fewer_chats,
            onPressed: rows > NextGenPreferences.minSidebarRows
                ? () => set(rows - 5)
                : null,
            icon: const Icon(Icons.remove_circle_outline),
            color: c.text2,
          ),
          SizedBox(
            width: 28,
            child: Text(
              '$rows',
              textAlign: TextAlign.center,
              style: NgType.label.copyWith(color: c.text),
            ),
          ),
          IconButton(
            key: const Key('ng-sidebar-rows-more'),
            tooltip: ngL.ng_more_chats,
            onPressed: rows < NextGenPreferences.maxSidebarRows
                ? () => set(rows + 5)
                : null,
            icon: const Icon(Icons.add_circle_outline),
            color: c.text2,
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = NgColors.of(context);
    final scope = NgScope.of(context);
    final conn = scope.connection;
    final look = NextGenLook.instance;
    final sections = <_NgSettingsSection>[
      _NgSettingsSection(
        icon: Icons.dns_outlined,
        label: ngL.ng_gateway_2,
        build: () => [_gatewayCard(c, scope, conn)],
      ),
      _NgSettingsSection(
        icon: Icons.lan_outlined,
        label: ngL.ng_saved_gateways,
        build: () => [_savedGatewaysCard(c, scope, conn)],
      ),
      _NgSettingsSection(
        icon: Icons.hub_outlined,
        label: ngL.ng_models_and_providers,
        build: () => [_modelsCard(scope, conn)],
      ),
      _NgSettingsSection(
        icon: Icons.palette_outlined,
        label: ngL.ng_appearance,
        build: () => [_appearanceCard(c, scope, look)],
      ),
      if (!isParkedAutomotive)
        _NgSettingsSection(
          icon: Icons.notifications_none,
          label: ngL.ng_notifications,
          build: () => [const NgNotificationSettings()],
        ),
      _NgSettingsSection(
        icon: Icons.tune,
        label: ngL.ng_interface,
        build: () => [_interfaceCard(c, scope, conn)],
      ),
    ];
    final content = ListenableBuilder(
      listenable: look,
      builder: (context, _) {
        if (widget.floating) {
          return _NgSettingsFloatingShell(sections: sections);
        }
        return _NgSettingsLayout(
          children: [
            for (final section in sections) ...[
              NgSectionLabel(section.label),
              ...section.build(),
            ],
          ],
        );
      },
    );
    if (widget.floating) return content;
    return NgPage(title: ngL.ng_settings, body: content);
  }

  Widget _gatewayCard(NgColors c, NgScope scope, SavedConnection conn) =>
      NgCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.dns_outlined, color: c.accentText),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        conn.label,
                        style: NgType.heading.copyWith(color: c.text),
                      ),
                      Text(
                        scope.gateway.url.display,
                        style: NgType.caption.copyWith(color: c.text3),
                      ),
                    ],
                  ),
                ),
                ListenableBuilder(
                  listenable: scope.gateway,
                  builder: (context, _) => NgPill(
                    scope.gateway.state.label,
                    tone: scope.gateway.state.isConnected
                        ? NgTone.success
                        : NgTone.warning,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            _kv(c, ngL.ng_signed_in, switch (conn) {
              _ when !conn.singleLogin => ngL.ng_classic_connection_2,
              _ when conn.usesBrowserSignIn =>
                _signedInAs == null
                    ? ngL.ng_in_the_browser
                    : ngL.ng_in_the_browser_as(_signedInAs!),
              _ when conn.signInMethod == 'none' => ngL.ng_not_required,
              _ => _signedInAs ?? conn.dashboardUsername ?? ngL.ng_password,
            }),
            if (_report != null) ...[
              const Divider(height: 24),
              for (final stage in CheckStage.values)
                _stage(c, stage, _report!.results[stage]!),
            ],
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              children: [
                TextButton.icon(
                  onPressed: _checking ? null : _check,
                  icon: const Icon(Icons.network_check, size: 18),
                  label: Text(
                    _checking ? ngL.ng_testing : ngL.ng_test_connection,
                  ),
                ),
                TextButton.icon(
                  onPressed: scope.signInAgain,
                  icon: const Icon(Icons.login, size: 18),
                  label: Text(ngL.ng_sign_in_again_2),
                ),
                TextButton.icon(
                  style: TextButton.styleFrom(foregroundColor: c.danger),
                  onPressed: () => _signOut(conn),
                  icon: const Icon(Icons.logout, size: 18),
                  label: Text(ngL.ng_sign_out),
                ),
              ],
            ),
          ],
        ),
      );

  Widget _savedGatewaysCard(NgColors c, NgScope scope, SavedConnection conn) =>
      NgCard(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
        child: Column(
          children: [
            for (final other in scope.connections)
              NgRow(
                icon: other.id == conn.id
                    ? Icons.radio_button_checked
                    : Icons.radio_button_off,
                title: other.label,
                subtitle: other.singleLogin
                    ? (other.singleLoginUrl ?? other.baseUrl)
                    : ngL.ng_classic_connection(other.baseUrl),
                trailing: other.id == conn.id
                    ? NgPill(ngL.ng_in_use, tone: NgTone.accent)
                    : null,
                onTap: other.id == conn.id
                    ? null
                    : () => scope.switchTo(other.id),
              ),
            NgRow(
              icon: Icons.add,
              title: ngL.ng_add_a_gateway,
              onTap: scope.addGateway,
            ),
          ],
        ),
      );

  Widget _modelsCard(NgScope scope, SavedConnection conn) => NgCard(
    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
    child: NgRow(
      key: const ValueKey('ng-settings-model-management'),
      icon: Icons.tune,
      title: ngL.ng_model_management,
      subtitle: ngL.ng_default_fallback_and_auxiliary_models,
      onTap: () => Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) =>
              NgModelsPage(connection: conn, client: scope.gateway.dashboard),
        ),
      ),
    ),
  );

  Widget _appearanceCard(NgColors c, NgScope scope, NextGenLook look) {
    final brightness = Theme.of(context).brightness;
    return NgCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(ngL.ng_theme, style: NgType.label.copyWith(color: c.text2)),
          const SizedBox(height: 8),
          NgSegmented<ThemeMode>(
            values: const [ThemeMode.system, ThemeMode.light, ThemeMode.dark],
            selected: look.themeMode,
            labelOf: (m) => switch (m) {
              ThemeMode.system => ngL.ng_system,
              ThemeMode.light => ngL.ng_light,
              ThemeMode.dark => ngL.ng_dark,
            },
            onChanged: (m) => NextGenPreferences.setThemeMode(scope.prefs, m),
          ),
          const SizedBox(height: 18),
          Text(
            ngL.ng_theme_style,
            style: NgType.label.copyWith(color: c.text2),
          ),
          const SizedBox(height: 8),
          NgSegmented<NgStyle>(
            values: const [NgStyle.graphite, NgStyle.glass],
            selected: look.style,
            labelOf: (s) => switch (s) {
              NgStyle.graphite => 'Graphite',
              NgStyle.glass => 'Glass',
            },
            onChanged: (s) => NextGenPreferences.setStyle(scope.prefs, s),
          ),
          const SizedBox(height: 18),
          Text(ngL.ng_accent, style: NgType.label.copyWith(color: c.text2)),
          const SizedBox(height: 10),
          Wrap(
            spacing: 12,
            runSpacing: 12,
            children: [
              for (final a in NgAccent.values)
                GestureDetector(
                  onTap: () => NextGenPreferences.setAccent(scope.prefs, a),
                  child: Container(
                    width: 36,
                    height: 36,
                    decoration: BoxDecoration(
                      color: ngAccentSwatch(a, brightness),
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: a == look.accent ? c.text : Colors.transparent,
                        width: 2.5,
                      ),
                    ),
                    child: a == look.accent
                        ? Icon(Icons.check, size: 18, color: c.onAccent)
                        : null,
                  ),
                ),
            ],
          ),
          const SizedBox(height: 8),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(ngL.ng_pure_black),
            subtitle: Text(ngL.ng_dark_theme_uses_true_black_oled),
            value: look.pureBlack,
            onChanged: (v) => NextGenPreferences.setPureBlack(scope.prefs, v),
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(ngL.ng_glow),
            subtitle: Text(ngL.ng_soft_accent_light_behind_each_screen),
            value: look.glow,
            onChanged: (v) => NextGenPreferences.setGlow(scope.prefs, v),
          ),
        ],
      ),
    );
  }

  Widget _interfaceCard(NgColors c, NgScope scope, SavedConnection conn) =>
      NgCard(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
        child: Column(
          children: [
            _sidebarRowsSetting(c, scope),
            NgRow(
              icon: Icons.tune,
              title: ngL.ng_more_settings,
              subtitle: isParkedAutomotive
                  ? null
                  : ngL.ng_voice_notifications_language_backups_and_the,
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => SettingsScreen(connection: conn),
                ),
              ),
            ),
            NgRow(
              key: const ValueKey('ng-privacy-policy-link'),
              icon: Icons.privacy_tip_outlined,
              title: ngL.privacy_policy,
              onTap: openAresPrivacyPolicy,
            ),
            NgRow(
              icon: Icons.description_outlined,
              title: ngL.ng_licences,
              onTap: () {
                registerAppLicenses();
                showLicensePage(
                  context: context,
                  applicationName: 'Ares - formerly Hermes Android',
                );
              },
            ),
          ],
        ),
      );

  Future<void> _signOut(SavedConnection conn) async {
    final ok = await ngConfirm(
      context,
      title: ngL.ng_sign_out_of(conn.label),
      body: ngL.ng_this_gateway_and_its_saved_sign,
      confirm: ngL.ng_sign_out,
    );
    if (!ok || !mounted) return;
    await NgScope.of(context).signOut(conn);
  }

  Widget _kv(NgColors c, String k, String v) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 4),
    child: Row(
      children: [
        Text(k, style: NgType.label.copyWith(color: c.text3)),
        const SizedBox(width: 16),
        Expanded(
          child: Text(
            v,
            textAlign: TextAlign.end,
            style: NgType.label.copyWith(color: c.text),
          ),
        ),
      ],
    ),
  );

  Widget _stage(NgColors c, CheckStage stage, StageResult r) {
    final (icon, color) = switch (r.outcome) {
      CheckOutcome.passed => (Icons.check_circle, c.success),
      CheckOutcome.failed => (Icons.cancel, c.danger),
      CheckOutcome.checking => (Icons.more_horiz, c.accent),
      CheckOutcome.skipped => (Icons.remove_circle_outline, c.text3),
    };
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 18, color: color),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(stage.label, style: NgType.label.copyWith(color: c.text)),
                Text(r.detail, style: NgType.caption.copyWith(color: c.text2)),
                if (r.fix != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(
                      r.fix!,
                      style: NgType.caption.copyWith(color: c.accentText),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Settings as a desktop panel: a readable single column on phones, two
/// balanced columns on wide windows. Section pairs stay together because the
/// children list alternates one label with its card.
class _NgSettingsLayout extends StatelessWidget {
  const _NgSettingsLayout({required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth < 1000) {
          return Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 720),
              child: ListView(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 32),
                children: children,
              ),
            ),
          );
        }

        final left = <Widget>[];
        final right = <Widget>[];
        for (var i = 0; i < children.length; i += 2) {
          final section = Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              children[i],
              if (i + 1 < children.length) children[i + 1],
            ],
          );
          final column = (i ~/ 2).isEven ? left : right;
          if (column.isNotEmpty) column.add(const SizedBox(height: 24));
          column.add(section);
        }

        return ListView(
          padding: const EdgeInsets.fromLTRB(32, 8, 32, 40),
          children: [
            Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 1120),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(child: Column(children: left)),
                    const SizedBox(width: 32),
                    Expanded(child: Column(children: right)),
                  ],
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

class _NgSettingsSection {
  const _NgSettingsSection({
    required this.icon,
    required this.label,
    required this.build,
  });

  final IconData icon;
  final String label;
  final List<Widget> Function() build;
}

class _NgSettingsFloatingShell extends StatefulWidget {
  const _NgSettingsFloatingShell({required this.sections});

  final List<_NgSettingsSection> sections;

  @override
  State<_NgSettingsFloatingShell> createState() =>
      _NgSettingsFloatingShellState();
}

class _NgSettingsFloatingShellState extends State<_NgSettingsFloatingShell> {
  int _index = 0;

  @override
  Widget build(BuildContext context) {
    final c = NgColors.of(context);
    final sections = widget.sections;
    if (_index >= sections.length) _index = 0;
    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth < 640) {
          return ListView(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 32),
            children: [
              for (final section in sections) ...[
                NgSectionLabel(section.label),
                ...section.build(),
              ],
            ],
          );
        }
        return Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Container(
              width: 216,
              decoration: BoxDecoration(
                color: c.surface2,
                border: Border(right: BorderSide(color: c.stroke)),
              ),
              child: ListView(
                padding: const EdgeInsets.fromLTRB(8, 12, 8, 12),
                children: [
                  for (var i = 0; i < sections.length; i++)
                    _navTile(c, sections[i], i),
                ],
              ),
            ),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(24, 24, 24, 32),
                children: [
                  Text(
                    sections[_index].label,
                    style: NgType.heading.copyWith(color: c.text),
                  ),
                  const SizedBox(height: 18),
                  ...sections[_index].build(),
                ],
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _navTile(NgColors c, _NgSettingsSection section, int i) {
    final selected = i == _index;
    final color = selected ? c.accentText : c.text2;
    return Padding(
      padding: const EdgeInsets.only(bottom: 2),
      child: Material(
        color: selected ? c.accentSoft : Colors.transparent,
        borderRadius: BorderRadius.circular(10),
        child: InkWell(
          key: ValueKey('ng-settings-nav-$i'),
          borderRadius: BorderRadius.circular(10),
          onTap: () => setState(() => _index = i),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
            child: Row(
              children: [
                Icon(section.icon, size: 19, color: color),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    section.label,
                    overflow: TextOverflow.ellipsis,
                    style: NgType.label.copyWith(
                      color: selected ? c.text : c.text2,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Kyllene's notification settings: replies and requests while the app is
/// out of sight, and keeping a running reply connected in the background.
class NgNotificationSettings extends StatelessWidget {
  const NgNotificationSettings({super.key});

  static const _replyKinds = [
    HermesNotificationKind.turnDone,
    HermesNotificationKind.turnError,
  ];
  static const _requestKinds = [
    HermesNotificationKind.approval,
    HermesNotificationKind.input,
  ];

  Future<void> _setKinds(List<HermesNotificationKind> kinds, bool on) async {
    for (final k in kinds) {
      await NotificationPrefsStore.setKind(k, on);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = NgColors.of(context);
    return NgCard(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      child: ListenableBuilder(
        listenable: Listenable.merge([
          notificationPrefs,
          backgroundWorkEnabled,
        ]),
        builder: (context, _) {
          final prefs = notificationPrefs.value;
          final on = prefs.enabled;
          bool all(List<HermesNotificationKind> kinds) =>
              kinds.every((k) => prefs.kinds[k] == true);
          return Column(
            children: [
              SwitchListTile(
                key: const ValueKey('ng-notify-enabled'),
                contentPadding: const EdgeInsets.symmetric(horizontal: 4),
                title: Text(ngL.ng_notifications),
                subtitle: Text(ngL.ng_notifications_hint),
                value: on,
                onChanged: (v) async {
                  await NotificationPrefsStore.setEnabled(v);
                  if (v) {
                    await TurnNotificationService.shared.ensureInitialized(
                      requestPermission: true,
                    );
                  }
                },
              ),
              SwitchListTile(
                key: const ValueKey('ng-notify-replies'),
                contentPadding: const EdgeInsets.symmetric(horizontal: 4),
                title: Text(ngL.ng_notify_replies),
                subtitle: Text(ngL.ng_notify_replies_hint),
                value: on && all(_replyKinds),
                onChanged: on ? (v) => _setKinds(_replyKinds, v) : null,
              ),
              SwitchListTile(
                key: const ValueKey('ng-notify-requests'),
                contentPadding: const EdgeInsets.symmetric(horizontal: 4),
                title: Text(ngL.ng_notify_requests),
                subtitle: Text(ngL.ng_notify_requests_hint),
                value: on && all(_requestKinds),
                onChanged: on ? (v) => _setKinds(_requestKinds, v) : null,
              ),
              SwitchListTile(
                key: const ValueKey('ng-keep-running'),
                contentPadding: const EdgeInsets.symmetric(horizontal: 4),
                title: Text(ngL.ng_keep_running),
                subtitle: Text(ngL.ng_keep_running_hint),
                value: backgroundWorkEnabled.value,
                onChanged: (v) =>
                    BackgroundWorkPrefsStore.setEnabled(v).catchError((_) {}),
              ),
              NgRow(
                icon: Icons.battery_saver_outlined,
                title: ngL.ng_battery_settings,
                subtitle: ngL.ng_battery_settings_hint,
                onTap: () => BackgroundWorkPlatform.openBatterySettings(),
              ),
              NgRow(
                key: const ValueKey('ng-recent-notifications'),
                icon: Icons.history,
                title: ngL.ng_recent_notifications,
                subtitle: ngL.ng_recent_notifications_hint,
                onTap: () => showNgSheet<void>(
                  context,
                  builder: (_) => const NgRecentNotificationsSheet(),
                ),
              ),
              NgRow(
                icon: Icons.notifications_active_outlined,
                title: ngL.ng_send_test_notification,
                onTap: () async {
                  final ok = await TurnNotificationService.shared
                      .sendTestNotification(
                        title: ngL.ng_test_notification_title,
                        body: ngL.ng_test_notification_body,
                      );
                  if (context.mounted) {
                    ngToast(
                      context,
                      ok
                          ? ngL.ng_test_notification_sent
                          : ngL.ng_notifications_blocked,
                    );
                  }
                },
              ),
              if (!on)
                Padding(
                  padding: const EdgeInsets.fromLTRB(4, 0, 4, 10),
                  child: Text(
                    ngL.ng_notifications_off_hint,
                    style: NgType.caption.copyWith(color: c.text3),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}

/// What Ares tried to post lately and what came of it, so a notification
/// that never showed can be explained on the phone.
class NgRecentNotificationsSheet extends StatelessWidget {
  const NgRecentNotificationsSheet({super.key});

  @override
  Widget build(BuildContext context) {
    final c = NgColors.of(context);
    final service = TurnNotificationService.shared;
    return SafeArea(
      child: ValueListenableBuilder<List<NotificationAttempt>>(
        valueListenable: TurnNotificationService.recentAttempts,
        builder: (context, attempts, _) => ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(context).height * 0.7,
          ),
          child: ListView(
            shrinkWrap: true,
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
            children: [
              Text(
                ngL.ng_recent_notifications,
                style: NgType.heading.copyWith(color: c.text),
              ),
              const SizedBox(height: 6),
              Text(
                [
                  service.permissionGranted
                      ? ngL.ng_notify_permission_granted
                      : ngL.ng_notify_permission_denied,
                  notificationPrefs.value.enabled
                      ? ngL.ng_notify_master_on
                      : ngL.ng_notify_master_off,
                ].join(' · '),
                style: NgType.bodySmall.copyWith(color: c.text2),
              ),
              const SizedBox(height: 12),
              if (attempts.isEmpty)
                Text(
                  ngL.ng_recent_notifications_empty,
                  style: NgType.bodySmall.copyWith(color: c.text3),
                ),
              for (final a in attempts)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(
                        switch (a.outcome) {
                          'posted' => Icons.check_circle_outline,
                          'skipped' => Icons.remove_circle_outline,
                          _ => Icons.error_outline,
                        },
                        size: 18,
                        color: switch (a.outcome) {
                          'posted' => c.success,
                          'skipped' => c.text3,
                          _ => c.danger,
                        },
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '${ngStamp(context, a.at, seconds: true)} · ${a.kind} · ${a.outcome}',
                              style: NgType.caption.copyWith(color: c.text3),
                            ),
                            Text(
                              a.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: NgType.bodySmall.copyWith(color: c.text),
                            ),
                            if (a.detail != null)
                              Text(
                                a.detail!,
                                maxLines: 3,
                                overflow: TextOverflow.ellipsis,
                                style: NgType.caption.copyWith(
                                  color: a.outcome == 'failed'
                                      ? c.danger
                                      : c.text2,
                                ),
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
