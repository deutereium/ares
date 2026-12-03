// Capabilities: turn skills, toolsets and MCP servers on or off for the
// profile this gateway talks to.
import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';

import '../../core/services/dashboard_api_client.dart';
import '../data/ng_json_cache.dart';
import '../theme/nextgen_theme.dart';
import 'nextgen_scope.dart';
import 'profile_switcher.dart';
import 'widgets.dart';
import '../nextgen_l10n.dart';

class _Item {
  final String name;
  final String label;
  final String description;
  bool enabled;
  _Item(this.name, this.label, this.description, this.enabled);
}

enum _Kind { skills, toolsets, mcp }

class NgCapabilitiesPage extends StatefulWidget {
  const NgCapabilitiesPage({super.key});

  @override
  State<NgCapabilitiesPage> createState() => _NgCapabilitiesPageState();
}

class _NgCapabilitiesPageState extends State<NgCapabilitiesPage> {
  _Kind _kind = _Kind.skills;
  final Map<_Kind, List<_Item>> _items = {};
  final Map<_Kind, String> _errors = {};
  String _query = '';
  String? _profile;
  bool _profileReady = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load(_kind));
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_profileReady) {
      _profileReady = true;
      _profile = NgScope.of(context).gateway.profile;
    }
  }

  /// Skills/toolsets/MCP listings change rarely but cost a round trip each
  /// time a tab or profile is opened. Keep a short-lived per-profile copy.
  static const _cacheTtl = Duration(minutes: 5);

  NgJsonCache _cacheFor(NgScope scope) => NgJsonCache(
    scope.prefs,
    'nextgen_capabilities.${scope.connection.id}.'
    '${scope.gateway.url.display}.${_profile ?? 'default'}',
  );

  String _cacheKey(_Kind kind) => kind.name;

  List<_Item> _itemsFromJson(List<dynamic> rows) => [
    for (final row in rows.whereType<Map>())
      _Item(
        '${row['name'] ?? ''}',
        '${row['label'] ?? row['name'] ?? ''}',
        '${row['description'] ?? ''}',
        row['enabled'] != false,
      ),
  ]..sort((a, b) => a.label.toLowerCase().compareTo(b.label.toLowerCase()));

  List<Map<String, dynamic>> _jsonFromItems(List<_Item> items) => [
    for (final item in items)
      {
        'name': item.name,
        'label': item.label,
        'description': item.description,
        'enabled': item.enabled,
      },
  ];

  Map<String, String>? _profileQuery() =>
      _profile == null ? null : {'profile': _profile!};

  void _setProfile(String profile) {
    final next = profile == 'default' ? null : profile;
    if (next == _profile) return;
    setState(() {
      _profile = next;
      _items.clear();
      _errors.clear();
    });
    _load(_kind);
  }

  Future<void> _load(_Kind kind, {bool force = false}) async {
    final scope = NgScope.of(context);
    final g = scope.gateway;
    final cache = _cacheFor(scope);
    final key = _cacheKey(kind);
    if (!force) {
      final cached = cache.read<List<dynamic>>(key, maxAge: _cacheTtl);
      if (cached != null) {
        final items = _itemsFromJson(cached);
        if (mounted) {
          setState(() {
            _items[kind] = items;
            _errors.remove(kind);
          });
        }
        return;
      }
    }
    final endpoint = switch (kind) {
      _Kind.skills => 'skills',
      _Kind.toolsets => 'tools/toolsets',
      _Kind.mcp => 'mcp/servers',
    };
    try {
      final res = await g.dashboard.apiRequest(
        'GET',
        endpoint,
        queryParameters: _profileQuery(),
      );
      if (res.statusCode != 200) {
        throw DashboardRequestException(
          res.statusCode,
          dashboardErrorMessage(res),
        );
      }
      final decoded = jsonDecode(res.body);
      final rows = decoded is List
          ? decoded
          : decoded is Map
          ? (decoded['servers'] ?? decoded['skills'] ?? decoded['toolsets'])
                    as List? ??
                const []
          : const [];
      final items = <_Item>[
        for (final r in rows.whereType<Map>())
          _Item(
            '${r['name']}',
            '${r['label'] ?? r['name']}',
            '${r['description'] ?? r['url'] ?? r['command'] ?? ''}',
            r['enabled'] != false,
          ),
      ]..sort((a, b) => a.label.toLowerCase().compareTo(b.label.toLowerCase()));
      unawaited(cache.write(key, _jsonFromItems(items)));
      if (mounted) {
        setState(() {
          _items[kind] = items;
          _errors.remove(kind);
        });
      }
    } catch (e) {
      // A failed refresh must not blank a page that still has cached content.
      final stale = cache.peek<List<dynamic>>(key);
      if (stale != null && stale.isNotEmpty) {
        if (mounted) {
          setState(() {
            _items[kind] = _itemsFromJson(stale);
            _errors.remove(kind);
          });
        }
        return;
      }
      if (mounted) setState(() => _errors[kind] = '$e');
    }
  }

  Future<void> _toggle(_Kind kind, _Item item, bool enabled) async {
    final g = NgScope.of(context).gateway;
    setState(() => item.enabled = enabled);
    final (endpoint, body) = switch (kind) {
      _Kind.skills => (
        'skills/toggle',
        {'name': item.name, 'enabled': enabled},
      ),
      _Kind.toolsets => (
        'tools/toolsets/${Uri.encodeComponent(item.name)}',
        {'enabled': enabled},
      ),
      _Kind.mcp => (
        'mcp/servers/${Uri.encodeComponent(item.name)}/enabled',
        {'enabled': enabled},
      ),
    };
    try {
      final res = await g.dashboard.apiRequest(
        'PUT',
        endpoint,
        body: body,
        queryParameters: _profileQuery(),
      );
      if (res.statusCode < 200 || res.statusCode >= 300) {
        throw DashboardRequestException(
          res.statusCode,
          dashboardErrorMessage(res),
        );
      }
      if (mounted) {
        // Keep the cache's enabled flags in step with the toggle so the next
        // tab/profile visit does not briefly show the old state.
        unawaited(
          _cacheFor(
            NgScope.of(context),
          ).write(_cacheKey(kind), _jsonFromItems(_items[kind] ?? const [])),
        );
        if (kind != _Kind.skills) {
          ngToast(context, ngL.ng_applies_to_new_chats);
        }
      }
    } catch (e) {
      if (!mounted) return;
      setState(() => item.enabled = !enabled);
      ngToast(context, ngL.ng_couldn_t_change(item.label, e));
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = NgColors.of(context);
    final items = _items[_kind];
    final error = _errors[_kind];
    final q = _query.toLowerCase();
    final shown = items
        ?.where(
          (i) =>
              q.isEmpty ||
              i.label.toLowerCase().contains(q) ||
              i.description.toLowerCase().contains(q),
        )
        .toList();
    return NgPage(
      title: ngL.ng_capabilities,
      body: MediaQuery.sizeOf(context).width >= 1000
          ? _desktopBody(c, shown, error)
          : Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: NgProfileSelector(
                      value: _profile ?? 'default',
                      onChanged: _setProfile,
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                  child: NgSegmented<_Kind>(
                    values: _Kind.values,
                    selected: _kind,
                    labelOf: (k) => switch (k) {
                      _Kind.skills => ngL.ng_skills,
                      _Kind.toolsets => ngL.ng_toolsets,
                      _Kind.mcp => 'MCP',
                    },
                    onChanged: (k) {
                      setState(() => _kind = k);
                      if (_items[k] == null) _load(k);
                    },
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                  child: TextField(
                    onChanged: (v) => setState(() => _query = v.trim()),
                    decoration: InputDecoration(
                      isDense: true,
                      filled: true,
                      fillColor: c.input,
                      prefixIcon: const Icon(Icons.search, size: 20),
                      hintText: ngL.ng_search,
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(NgRadii.full),
                        borderSide: BorderSide.none,
                      ),
                    ),
                  ),
                ),
                Expanded(
                  child: error != null
                      ? NgEmpty(
                          icon: Icons.extension_off_outlined,
                          title: ngL.ng_couldn_t_load,
                          body: error,
                          action: TextButton(
                            onPressed: () => _load(_kind),
                            child: Text(ngL.ng_try_again),
                          ),
                        )
                      : shown == null
                      ? const Center(child: CircularProgressIndicator())
                      : shown.isEmpty
                      ? NgEmpty(
                          icon: Icons.extension_outlined,
                          title: switch (_kind) {
                            _Kind.skills => ngL.ng_no_skills,
                            _Kind.toolsets => ngL.ng_no_toolsets,
                            _Kind.mcp => ngL.ng_no_mcp_servers,
                          },
                        )
                      : RefreshIndicator(
                          onRefresh: () => _load(_kind, force: true),
                          child: ListView.builder(
                            padding: const EdgeInsets.fromLTRB(16, 0, 16, 32),
                            itemCount: shown.length,
                            itemBuilder: (context, i) {
                              final item = shown[i];
                              return Padding(
                                padding: const EdgeInsets.only(bottom: 8),
                                child: NgCard(
                                  padding: const EdgeInsets.fromLTRB(
                                    16,
                                    6,
                                    8,
                                    6,
                                  ),
                                  child: SwitchListTile(
                                    contentPadding: EdgeInsets.zero,
                                    title: Text(
                                      item.label,
                                      style: NgType.label.copyWith(
                                        color: c.text,
                                      ),
                                    ),
                                    subtitle: item.description.isEmpty
                                        ? null
                                        : Text(
                                            item.description,
                                            maxLines: 2,
                                            overflow: TextOverflow.ellipsis,
                                            style: NgType.caption.copyWith(
                                              color: c.text3,
                                            ),
                                          ),
                                    value: item.enabled,
                                    onChanged: (v) => _toggle(_kind, item, v),
                                  ),
                                ),
                              );
                            },
                          ),
                        ),
                ),
              ],
            ),
    );
  }

  Widget _desktopBody(NgColors c, List<_Item>? shown, String? error) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          width: 264,
          decoration: BoxDecoration(
            border: Border(right: BorderSide(color: c.stroke)),
          ),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Align(
                  alignment: Alignment.centerLeft,
                  child: NgProfileSelector(
                    value: _profile ?? 'default',
                    onChanged: _setProfile,
                  ),
                ),
                const SizedBox(height: 18),
                for (final kind in _Kind.values) _navTile(c, kind),
                const SizedBox(height: 16),
                TextField(
                  onChanged: (v) => setState(() => _query = v.trim()),
                  decoration: InputDecoration(
                    isDense: true,
                    filled: true,
                    fillColor: c.input,
                    prefixIcon: const Icon(Icons.search, size: 20),
                    hintText: ngL.ng_search,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(NgRadii.full),
                      borderSide: BorderSide.none,
                    ),
                  ),
                ),
                const Spacer(),
                Text(
                  '${shown?.length ?? 0}',
                  style: NgType.caption.copyWith(color: c.text3),
                ),
              ],
            ),
          ),
        ),
        Expanded(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(24, 12, 24, 0),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(switch (_kind) {
                        _Kind.skills => ngL.ng_skills,
                        _Kind.toolsets => ngL.ng_toolsets,
                        _Kind.mcp => 'MCP',
                      }, style: NgType.heading.copyWith(color: c.text)),
                    ),
                    IconButton(
                      tooltip: ngL.ng_try_again,
                      visualDensity: VisualDensity.compact,
                      onPressed: () => _load(_kind, force: true),
                      icon: const Icon(Icons.refresh, size: 18),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Expanded(
                  child: error != null
                      ? NgEmpty(
                          icon: Icons.extension_off_outlined,
                          title: ngL.ng_couldn_t_load,
                          body: error,
                          action: TextButton(
                            onPressed: () => _load(_kind),
                            child: Text(ngL.ng_try_again),
                          ),
                        )
                      : shown == null
                      ? const Center(child: CircularProgressIndicator())
                      : shown.isEmpty
                      ? NgEmpty(
                          icon: Icons.extension_outlined,
                          title: switch (_kind) {
                            _Kind.skills => ngL.ng_no_skills,
                            _Kind.toolsets => ngL.ng_no_toolsets,
                            _Kind.mcp => ngL.ng_no_mcp_servers,
                          },
                        )
                      : RefreshIndicator(
                          onRefresh: () => _load(_kind, force: true),
                          child: GridView.builder(
                            padding: const EdgeInsets.only(bottom: 24),
                            gridDelegate:
                                const SliverGridDelegateWithMaxCrossAxisExtent(
                                  maxCrossAxisExtent: 460,
                                  mainAxisExtent: 96,
                                  crossAxisSpacing: 10,
                                  mainAxisSpacing: 10,
                                ),
                            itemCount: shown.length,
                            itemBuilder: (context, i) {
                              final item = shown[i];
                              return NgCard(
                                padding: const EdgeInsets.fromLTRB(14, 4, 6, 4),
                                child: SwitchListTile(
                                  contentPadding: EdgeInsets.zero,
                                  title: Text(
                                    item.label,
                                    style: NgType.label.copyWith(color: c.text),
                                  ),
                                  subtitle: item.description.isEmpty
                                      ? null
                                      : Text(
                                          item.description,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: NgType.caption.copyWith(
                                            color: c.text3,
                                          ),
                                        ),
                                  value: item.enabled,
                                  onChanged: (v) => _toggle(_kind, item, v),
                                ),
                              );
                            },
                          ),
                        ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _navTile(NgColors c, _Kind kind) {
    final selected = _kind == kind;
    final icon = switch (kind) {
      _Kind.skills => Icons.auto_awesome_outlined,
      _Kind.toolsets => Icons.build_outlined,
      _Kind.mcp => Icons.hub_outlined,
    };
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Material(
        color: selected ? c.accent.withValues(alpha: 0.12) : Colors.transparent,
        borderRadius: BorderRadius.circular(10),
        child: InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: () {
            setState(() => _kind = kind);
            if (_items[kind] == null) _load(kind);
          },
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
            child: Row(
              children: [
                Icon(icon, size: 18, color: selected ? c.accentText : c.text3),
                const SizedBox(width: 10),
                Text(
                  switch (kind) {
                    _Kind.skills => ngL.ng_skills,
                    _Kind.toolsets => ngL.ng_toolsets,
                    _Kind.mcp => 'MCP',
                  },
                  style: NgType.label.copyWith(
                    color: selected ? c.accentText : c.text2,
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
