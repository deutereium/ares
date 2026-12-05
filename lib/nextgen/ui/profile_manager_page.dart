// One manager for everything that belongs to a Hermes profile: the profile
// itself, its built-in memory files and its skills. This replaces the two
// separate read-only Memory and Skills screens under More -> Agent.
import 'dart:convert';

import 'package:flutter/material.dart';

import '../../core/services/connection_manager.dart';
import '../nextgen_l10n.dart';
import '../theme/nextgen_theme.dart';
import 'nextgen_scope.dart';
import 'widgets.dart';

class NgProfileManagerPage extends StatefulWidget {
  const NgProfileManagerPage({super.key});

  @override
  State<NgProfileManagerPage> createState() => _NgProfileManagerPageState();
}

class _NgProfileManagerPageState extends State<NgProfileManagerPage> {
  late final DashboardClient _client;
  List<_Profile> _profiles = const [];
  bool _loading = true;
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _client = NgScope.of(context).gateway.dashboard;
    _load();
  }

  Future<Map<String, dynamic>> _send(
    String method,
    String endpoint, {
    Map<String, dynamic>? body,
  }) => _sendRequest(_client, method, endpoint, body: body);

  Future<void> _load() async {
    if (mounted) setState(() => _loading = true);
    try {
      final data = await _client.apiGet('profiles');
      final rows = data['profiles'] as List? ?? const [];
      final profiles =
          [
            for (final row in rows)
              if (row is Map<String, dynamic>) _Profile.fromJson(row),
          ]..sort((a, b) {
            if (a.isDefault != b.isDefault) return a.isDefault ? -1 : 1;
            return a.label.toLowerCase().compareTo(b.label.toLowerCase());
          });
      if (!mounted) return;
      setState(() {
        _profiles = profiles;
        _error = null;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = _friendlyError(e);
        _loading = false;
      });
    }
  }

  Future<void> _createProfile() async {
    final request = await _askNewProfile();
    if (request == null || !mounted) return;
    setState(() => _busy = true);
    try {
      await _send(
        'POST',
        'profiles',
        body: {
          'name': request.name,
          'description': request.description,
          if (request.cloneFromDefault) 'clone_from': 'default',
        },
      );
      if (!mounted) return;
      ngToast(context, ngL.ng_profile_created);
      await _load();
    } catch (e) {
      if (mounted) ngToast(context, ngL.ng_failed_to_save(_friendlyError(e)));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _rename(_Profile profile) async {
    final name = await ngPromptText(
      context,
      title: ngL.ng_rename_profile,
      initial: profile.label,
    );
    if (name == null || name.trim().isEmpty || !mounted) return;
    setState(() => _busy = true);
    try {
      await _send(
        'PATCH',
        'profiles/${Uri.encodeComponent(profile.name)}',
        body: {'new_name': name.trim()},
      );
      if (!mounted) return;
      ngToast(context, ngL.ng_profile_saved);
      await _load();
    } catch (e) {
      if (mounted) ngToast(context, ngL.ng_failed_to_save(_friendlyError(e)));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _editDescription(_Profile profile) async {
    final description = await ngPromptText(
      context,
      title: ngL.ng_change_description,
      initial: profile.description,
      maxLines: 4,
    );
    if (description == null || !mounted) return;
    setState(() => _busy = true);
    try {
      await _send(
        'PUT',
        'profiles/${Uri.encodeComponent(profile.name)}/description',
        body: {'description': description.trim()},
      );
      if (!mounted) return;
      ngToast(context, ngL.ng_profile_saved);
      await _load();
    } catch (e) {
      if (mounted) ngToast(context, ngL.ng_failed_to_save(_friendlyError(e)));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _delete(_Profile profile) async {
    final ok = await ngConfirm(
      context,
      title: ngL.ng_delete_profile,
      body: ngL.ng_delete_profile_confirm(profile.label),
      confirm: ngL.ng_delete,
    );
    if (!ok || !mounted) return;
    setState(() => _busy = true);
    try {
      await _send('DELETE', 'profiles/${Uri.encodeComponent(profile.name)}');
      if (!mounted) return;
      ngToast(context, ngL.ng_profile_deleted);
      await _load();
    } catch (e) {
      if (mounted) ngToast(context, ngL.ng_failed_to_save(_friendlyError(e)));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _open(_Profile profile) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => _ProfileDetailPage(profile: profile, client: _client),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = NgColors.of(context);
    return NgPage(
      title: ngL.ng_profile_manager,
      actions: [
        IconButton(
          tooltip: ngL.ng_refresh,
          onPressed: _busy ? null : _load,
          icon: const Icon(Icons.refresh),
        ),
        IconButton(
          tooltip: ngL.ng_new_profile,
          onPressed: _busy ? null : _createProfile,
          icon: const Icon(Icons.add),
        ),
      ],
      body: Stack(
        children: [
          if (_loading && _profiles.isEmpty)
            Center(child: NgSpinner(color: c.accent))
          else if (_error != null && _profiles.isEmpty)
            NgEmpty(
              icon: Icons.cloud_off_outlined,
              title: ngL.ng_failed_to_load_profile,
              body: _error,
              action: NgSecondaryButton(label: ngL.ng_retry, onPressed: _load),
            )
          else
            RefreshIndicator(
              onRefresh: _load,
              child: ListView(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 32),
                children: [
                  NgSectionLabel(
                    ngL.ng_profiles_and_agent_data,
                    trailing: _busy
                        ? SizedBox(
                            width: 16,
                            height: 16,
                            child: NgSpinner(strokeWidth: 2, color: c.accent),
                          )
                        : null,
                  ),
                  if (_profiles.isEmpty)
                    NgCard(
                      child: Text(
                        ngL.ng_no_profiles,
                        style: NgType.body.copyWith(color: c.text2),
                      ),
                    ),
                  for (final profile in _profiles) ...[
                    _ProfileCard(
                      profile: profile,
                      onTap: () => _open(profile),
                      onRename: () => _rename(profile),
                      onEditDescription: () => _editDescription(profile),
                      onDelete: () => _delete(profile),
                    ),
                    const SizedBox(height: 10),
                  ],
                ],
              ),
            ),
          if (_busy)
            const Positioned.fill(
              child: IgnorePointer(child: SizedBox.shrink()),
            ),
        ],
      ),
    );
  }

  Future<_NewProfile?> _askNewProfile() async {
    final name = TextEditingController();
    final description = TextEditingController();
    var clone = true;
    final request = await showNgDialog<_NewProfile>(
      context,
      (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: Text(ngL.ng_new_profile),
          content: SizedBox(
            width: 380,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  NgField(
                    controller: name,
                    label: ngL.ng_profile_name,
                    hint: ngL.ng_create_profile_name_hint,
                    autofocus: true,
                  ),
                  const SizedBox(height: 12),
                  NgField(
                    controller: description,
                    label: ngL.ng_profile_description,
                  ),
                  const SizedBox(height: 8),
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    value: clone,
                    onChanged: (value) =>
                        setDialogState(() => clone = value ?? false),
                    title: Text(
                      ngL.ng_clone_from_default,
                      style: NgType.body.copyWith(
                        color: NgColors.of(context).text2,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: Text(ngL.ng_cancel),
            ),
            FilledButton(
              onPressed: () {
                final value = name.text.trim();
                if (value.isEmpty) return;
                Navigator.pop(
                  dialogContext,
                  _NewProfile(
                    name: value,
                    description: description.text.trim(),
                    cloneFromDefault: clone,
                  ),
                );
              },
              child: Text(ngL.ng_create),
            ),
          ],
        ),
      ),
    );
    name.dispose();
    description.dispose();
    return request;
  }
}

class _ProfileCard extends StatelessWidget {
  const _ProfileCard({
    required this.profile,
    required this.onTap,
    required this.onRename,
    required this.onEditDescription,
    required this.onDelete,
  });

  final _Profile profile;
  final VoidCallback onTap;
  final VoidCallback onRename;
  final VoidCallback onEditDescription;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final c = NgColors.of(context);
    final initial = profile.label.isEmpty
        ? '?'
        : profile.label.characters.first.toUpperCase();
    final subtitle = profile.description.isNotEmpty
        ? profile.description
        : (profile.model.isNotEmpty
              ? '${ngL.ng_profile_model_label}: ${profile.model}'
              : ngL.ng_manage_profiles);
    return NgCard(
      onTap: onTap,
      padding: const EdgeInsets.fromLTRB(14, 12, 6, 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          CircleAvatar(
            radius: 21,
            backgroundColor: c.accentSoft,
            child: Text(
              initial,
              style: NgType.label.copyWith(color: c.accentText),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Flexible(
                        child: Text(
                          profile.label,
                          overflow: TextOverflow.ellipsis,
                          style: NgType.body.copyWith(
                            fontWeight: FontWeight.w600,
                            color: c.text,
                          ),
                        ),
                      ),
                      if (profile.isDefault) ...[
                        const SizedBox(width: 8),
                        NgPill(ngL.ng_default_badge, tone: NgTone.accent),
                      ],
                    ],
                  ),
                  const SizedBox(height: 3),
                  Text(
                    subtitle,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: NgType.caption.copyWith(color: c.text3),
                  ),
                  const SizedBox(height: 7),
                  Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    children: [
                      NgPill(
                        ngL.ng_profile_skills_count(profile.skillCount),
                        icon: Icons.auto_awesome_outlined,
                      ),
                      if (profile.model.isNotEmpty)
                        NgPill(profile.model, icon: Icons.memory_outlined),
                    ],
                  ),
                ],
              ),
            ),
          ),
          PopupMenuButton<String>(
            tooltip: '',
            icon: Icon(Icons.more_vert, size: 20, color: c.text3),
            onSelected: (value) {
              switch (value) {
                case 'description':
                  onEditDescription();
                case 'rename':
                  onRename();
                case 'delete':
                  onDelete();
              }
            },
            itemBuilder: (_) => [
              PopupMenuItem(
                value: 'description',
                child: Text(ngL.ng_change_description),
              ),
              PopupMenuItem(
                value: 'rename',
                child: Text(ngL.ng_rename_profile),
              ),
              PopupMenuItem(
                value: 'delete',
                child: Text(
                  ngL.ng_delete_profile,
                  style: TextStyle(color: c.danger),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

enum _ProfileTab { memory, skills, about }

class _ProfileDetailPage extends StatefulWidget {
  const _ProfileDetailPage({required this.profile, required this.client});

  final _Profile profile;
  final DashboardClient client;

  @override
  State<_ProfileDetailPage> createState() => _ProfileDetailPageState();
}

class _ProfileDetailPageState extends State<_ProfileDetailPage> {
  DashboardClient get _client => widget.client;

  static const _memoryFiles = [
    ('USER.md', 'ng_about_you'),
    ('MEMORY.md', 'ng_agent_notes'),
  ];

  _ProfileTab _tab = _ProfileTab.memory;
  final Map<String, String> _memory = {};
  String _soul = '';
  List<_Skill> _skills = const [];
  bool _loading = true;
  String? _error;

  String get _profile => widget.profile.name;

  /// The gateway resolves relative fs paths against its own working directory,
  /// so memory files must be addressed from the profile's absolute home.
  String _memoryPath(String file) {
    final home = widget.profile.path.trim();
    if (home.isEmpty) return 'memories/$file';
    return '${home.replaceAll(RegExp(r'/+$'), '')}/memories/$file';
  }

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final results = await Future.wait([
        for (final file in _memoryFiles)
          _client
              .apiGet(
                'fs/read-text',
                queryParameters: {
                  'path': _memoryPath(file.$1),
                  'profile': _profile,
                },
              )
              .then((data) => data['text'] as String? ?? '')
              .catchError((Object e) {
                if (e is DashboardHttpException && e.statusCode == 404) {
                  return '';
                }
                throw e;
              }),
        _client
            .apiGet('profiles/${Uri.encodeComponent(_profile)}/soul')
            .then((data) => data['content'] as String? ?? '')
            .catchError((Object e) {
              if (e is DashboardHttpException && e.statusCode == 404) {
                return '';
              }
              throw e;
            }),
      ]);
      final rawSkills = await widget.client.apiRequest(
        'GET',
        'skills',
        queryParameters: {'profile': _profile},
      );
      if (rawSkills.statusCode != 200) {
        throw Exception(_responseError(rawSkills.body, rawSkills.statusCode));
      }
      final decoded = rawSkills.body.trim().isEmpty
          ? null
          : jsonDecode(rawSkills.body);
      final rows = decoded is List
          ? decoded
          : decoded is Map
          ? (decoded['skills'] as List? ?? const [])
          : const [];
      if (!mounted) return;
      setState(() {
        for (var i = 0; i < _memoryFiles.length; i++) {
          _memory[_memoryFiles[i].$1] = results[i];
        }
        _soul = results.last;
        _skills = [
          for (final row in rows)
            if (row is Map<String, dynamic>) _Skill.fromJson(row),
        ]..sort((a, b) => a.name.compareTo(b.name));
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = _friendlyError(e);
        _loading = false;
      });
    }
  }

  Future<void> _saveMemory(String file, String label) async {
    final text = await _openEditor(title: label, initial: _memory[file] ?? '');
    if (text == null || !mounted) return;
    try {
      await _client.apiPost(
        'fs/write-text',
        queryParameters: {'profile': _profile},
        body: {'path': _memoryPath(file), 'content': text},
      );
      if (!mounted) return;
      setState(() => _memory[file] = text);
      ngToast(context, ngL.ng_memory_saved);
    } catch (e) {
      if (mounted) ngToast(context, ngL.ng_failed_to_save(_friendlyError(e)));
    }
  }

  Future<void> _saveSoul() async {
    final text = await _openEditor(title: ngL.ng_soul, initial: _soul);
    if (text == null || !mounted) return;
    try {
      await _client.apiPut(
        'profiles/${Uri.encodeComponent(_profile)}/soul',
        body: {'content': text},
      );
      if (!mounted) return;
      setState(() => _soul = text);
      ngToast(context, ngL.ng_profile_saved);
    } catch (e) {
      if (mounted) ngToast(context, ngL.ng_failed_to_save(_friendlyError(e)));
    }
  }

  Future<void> _editSkill(_Skill skill) async {
    try {
      final data = await _client.apiGet(
        'skills/content',
        queryParameters: {'name': skill.name, 'profile': _profile},
      );
      final current = data['content'] as String? ?? '';
      if (!mounted) return;
      final text = await _openEditor(
        title: ngL.ng_edit_skill_content,
        initial: current,
      );
      if (text == null || !mounted) return;
      await _client.apiPut(
        'skills/content',
        body: {'name': skill.name, 'content': text, 'profile': _profile},
      );
      if (mounted) ngToast(context, ngL.ng_skill_saved);
    } catch (e) {
      if (mounted) ngToast(context, ngL.ng_failed_to_save(_friendlyError(e)));
    }
  }

  Future<void> _newSkill() async {
    final name = await ngPromptText(
      context,
      title: ngL.ng_new_skill_name,
      confirm: ngL.ng_create,
    );
    if (name == null || name.trim().isEmpty || !mounted) return;
    final clean = name.trim();
    final text = await _openEditor(
      title: ngL.ng_new_skill,
      initial:
          '---\nname: $clean\ndescription: TODO\n---\n\n'
          '# ${clean.replaceAll('-', ' ')}\n\n',
    );
    if (text == null || !mounted) return;
    try {
      await _client.apiPost(
        'skills',
        body: {'name': clean, 'content': text, 'profile': _profile},
      );
      if (!mounted) return;
      ngToast(context, ngL.ng_skill_created);
      await _load();
    } catch (e) {
      if (mounted) ngToast(context, ngL.ng_failed_to_save(_friendlyError(e)));
    }
  }

  Future<void> _toggleSkill(_Skill skill, bool enabled) async {
    setState(() {
      _skills = [
        for (final row in _skills)
          row.name == skill.name ? row.copyWith(enabled: enabled) : row,
      ];
    });
    try {
      await _client.apiPut(
        'skills/toggle',
        body: {'name': skill.name, 'enabled': enabled, 'profile': _profile},
      );
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _skills = [
          for (final row in _skills)
            row.name == skill.name ? row.copyWith(enabled: !enabled) : row,
        ];
      });
      ngToast(context, ngL.ng_failed_to_save(_friendlyError(e)));
    }
  }

  Future<String?> _openEditor({
    required String title,
    required String initial,
  }) {
    return Navigator.of(context).push<String>(
      MaterialPageRoute<String>(
        builder: (_) => _TextEditorPage(title: title, initial: initial),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = NgColors.of(context);
    return NgPage(
      title: widget.profile.label,
      actions: [
        IconButton(
          tooltip: ngL.ng_refresh,
          onPressed: _loading ? null : _load,
          icon: const Icon(Icons.refresh),
        ),
      ],
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
            child: NgSegmented<_ProfileTab>(
              values: _ProfileTab.values,
              selected: _tab,
              labelOf: (tab) => switch (tab) {
                _ProfileTab.memory => ngL.ng_memory,
                _ProfileTab.skills => ngL.ng_skills,
                _ProfileTab.about => ngL.ng_profile,
              },
              onChanged: (tab) => setState(() => _tab = tab),
            ),
          ),
          Expanded(
            child: _loading
                ? Center(child: NgSpinner(color: c.accent))
                : _error != null
                ? NgEmpty(
                    icon: Icons.cloud_off_outlined,
                    title: ngL.ng_failed_to_load_profile,
                    body: _error,
                    action: NgSecondaryButton(
                      label: ngL.ng_retry,
                      onPressed: _load,
                    ),
                  )
                : switch (_tab) {
                    _ProfileTab.memory => _memoryTab(c),
                    _ProfileTab.skills => _skillsTab(c),
                    _ProfileTab.about => _aboutTab(c),
                  },
          ),
        ],
      ),
    );
  }

  Widget _memoryTab(NgColors c) {
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 32),
      children: [
        for (final file in _memoryFiles) ...[
          _EditorCard(
            title: file.$1 == 'USER.md' ? ngL.ng_about_you : ngL.ng_agent_notes,
            subtitle: 'memories/${file.$1}',
            content: _memory[file.$1] ?? '',
            emptyLabel: ngL.ng_no_memory_yet,
            editLabel: ngL.ng_edit_memory_file,
            onEdit: () => _saveMemory(
              file.$1,
              file.$1 == 'USER.md' ? ngL.ng_about_you : ngL.ng_agent_notes,
            ),
          ),
          const SizedBox(height: 10),
        ],
        _EditorCard(
          title: ngL.ng_soul,
          subtitle: 'SOUL.md',
          content: _soul,
          emptyLabel: ngL.ng_no_memory_yet,
          editLabel: ngL.ng_edit,
          onEdit: _saveSoul,
        ),
      ],
    );
  }

  Widget _skillsTab(NgColors c) {
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 32),
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                ngL.ng_profile_skills_count(_skills.length),
                style: NgType.label.copyWith(color: c.text2),
              ),
            ),
            TextButton.icon(
              onPressed: _newSkill,
              icon: const Icon(Icons.add, size: 18),
              label: Text(ngL.ng_new_skill),
            ),
          ],
        ),
        const SizedBox(height: 4),
        if (_skills.isEmpty)
          NgCard(
            child: Text(
              ngL.ng_no_skills,
              style: NgType.body.copyWith(color: c.text2),
            ),
          ),
        for (final skill in _skills) ...[
          NgCard(
            padding: const EdgeInsets.fromLTRB(14, 8, 8, 8),
            child: Row(
              children: [
                Icon(
                  skill.locked
                      ? Icons.lock_outline
                      : Icons.auto_awesome_outlined,
                  size: 18,
                  color: skill.enabled ? c.accentText : c.text3,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: InkWell(
                    onTap: () => _editSkill(skill),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            skill.name,
                            overflow: TextOverflow.ellipsis,
                            style: NgType.body.copyWith(color: c.text),
                          ),
                          if (skill.description.isNotEmpty)
                            Text(
                              skill.description,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: NgType.caption.copyWith(color: c.text3),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
                Switch.adaptive(
                  value: skill.enabled,
                  onChanged: (value) => _toggleSkill(skill, value),
                ),
              ],
            ),
          ),
          const SizedBox(height: 8),
        ],
      ],
    );
  }

  Widget _aboutTab(NgColors c) {
    final profile = widget.profile;
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 32),
      children: [
        NgCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      profile.label,
                      style: NgType.heading.copyWith(color: c.text),
                    ),
                  ),
                  IconButton(
                    tooltip: ngL.ng_change_description,
                    onPressed: () => _editDescriptionFromAbout(),
                    icon: const Icon(Icons.edit_outlined, size: 18),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Text(
                profile.description.isEmpty
                    ? ngL.ng_manage_profiles
                    : profile.description,
                style: NgType.body.copyWith(color: c.text2),
              ),
              const SizedBox(height: 16),
              _InfoRow(label: ngL.ng_profile_name, value: profile.name),
              if (profile.model.isNotEmpty)
                _InfoRow(
                  label: ngL.ng_profile_model_label,
                  value: profile.model,
                ),
              if (profile.provider.isNotEmpty)
                _InfoRow(label: ngL.ng_provider, value: profile.provider),
              _InfoRow(
                label: ngL.ng_profile_skills_label,
                value: '${profile.skillCount}',
              ),
              if (profile.path.isNotEmpty)
                _InfoRow(
                  label: ngL.ng_profile_path_label,
                  value: profile.path,
                  selectable: true,
                ),
            ],
          ),
        ),
      ],
    );
  }

  Future<void> _editDescriptionFromAbout() async {
    final description = await ngPromptText(
      context,
      title: ngL.ng_change_description,
      initial: widget.profile.description,
      maxLines: 4,
    );
    if (description == null || !mounted) return;
    try {
      await _client.apiPut(
        'profiles/${Uri.encodeComponent(_profile)}/description',
        body: {'description': description.trim()},
      );
      if (mounted) ngToast(context, ngL.ng_profile_saved);
    } catch (e) {
      if (mounted) ngToast(context, ngL.ng_failed_to_save(_friendlyError(e)));
    }
  }
}

class _EditorCard extends StatelessWidget {
  const _EditorCard({
    required this.title,
    required this.subtitle,
    required this.content,
    required this.emptyLabel,
    required this.editLabel,
    required this.onEdit,
  });

  final String title;
  final String subtitle;
  final String content;
  final String emptyLabel;
  final String editLabel;
  final VoidCallback onEdit;

  @override
  Widget build(BuildContext context) {
    final c = NgColors.of(context);
    return NgCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: NgType.body.copyWith(
                        fontWeight: FontWeight.w600,
                        color: c.text,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      style: NgType.caption.copyWith(color: c.text3),
                    ),
                  ],
                ),
              ),
              TextButton.icon(
                onPressed: onEdit,
                icon: const Icon(Icons.edit_outlined, size: 16),
                label: Text(editLabel),
              ),
            ],
          ),
          const Divider(height: 18),
          if (content.trim().isEmpty)
            Text(emptyLabel, style: NgType.caption.copyWith(color: c.text3))
          else
            SelectableText(
              content.trim(),
              style: NgType.body.copyWith(color: c.text2, height: 1.45),
            ),
        ],
      ),
    );
  }
}

class _InfoRow extends StatelessWidget {
  const _InfoRow({
    required this.label,
    required this.value,
    this.selectable = false,
  });

  final String label;
  final String value;
  final bool selectable;

  @override
  Widget build(BuildContext context) {
    final c = NgColors.of(context);
    final textStyle = NgType.caption.copyWith(color: c.text2);
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 110,
            child: Text(label, style: NgType.caption.copyWith(color: c.text3)),
          ),
          Expanded(
            child: selectable
                ? SelectableText(value, style: textStyle)
                : Text(value, style: textStyle),
          ),
        ],
      ),
    );
  }
}

class _TextEditorPage extends StatefulWidget {
  const _TextEditorPage({required this.title, required this.initial});

  final String title;
  final String initial;

  @override
  State<_TextEditorPage> createState() => _TextEditorPageState();
}

class _TextEditorPageState extends State<_TextEditorPage> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.initial,
  );

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = NgColors.of(context);
    return NgPage(
      title: widget.title,
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, _controller.text),
          child: Text(ngL.ng_save),
        ),
      ],
      body: Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: c.input,
            borderRadius: BorderRadius.circular(NgRadii.md),
            border: Border.all(color: c.stroke),
          ),
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: TextField(
              controller: _controller,
              autofocus: true,
              expands: true,
              maxLines: null,
              minLines: null,
              textAlignVertical: TextAlignVertical.top,
              style: NgType.body.copyWith(
                color: c.text,
                fontFamily: 'monospace',
                fontFamilyFallback: const ['Menlo', 'Consolas'],
                height: 1.45,
              ),
              decoration: const InputDecoration(border: InputBorder.none),
            ),
          ),
        ),
      ),
    );
  }
}

class _Profile {
  const _Profile({
    required this.name,
    required this.path,
    required this.isDefault,
    required this.description,
    required this.displayName,
    required this.model,
    required this.provider,
    required this.skillCount,
  });

  factory _Profile.fromJson(Map<String, dynamic> json) => _Profile(
    name: json['name']?.toString() ?? '',
    path: json['path']?.toString() ?? '',
    isDefault: json['is_default'] == true,
    description: json['description']?.toString().trim() ?? '',
    displayName: json['display_name']?.toString().trim() ?? '',
    model: json['model']?.toString().trim() ?? '',
    provider: json['provider']?.toString().trim() ?? '',
    skillCount: (json['skill_count'] as num?)?.toInt() ?? 0,
  );

  final String name;
  final String path;
  final bool isDefault;
  final String description;
  final String displayName;
  final String model;
  final String provider;
  final int skillCount;

  String get label => displayName.isNotEmpty ? displayName : name;
}

class _Skill {
  const _Skill({
    required this.name,
    required this.description,
    required this.enabled,
    required this.locked,
  });

  factory _Skill.fromJson(Map<String, dynamic> json) => _Skill(
    name: json['name']?.toString() ?? '',
    description: json['description']?.toString().trim() ?? '',
    enabled: json['enabled'] != false,
    locked: json['locked'] == true,
  );

  final String name;
  final String description;
  final bool enabled;
  final bool locked;

  _Skill copyWith({bool? enabled}) => _Skill(
    name: name,
    description: description,
    enabled: enabled ?? this.enabled,
    locked: locked,
  );
}

class _NewProfile {
  const _NewProfile({
    required this.name,
    required this.description,
    required this.cloneFromDefault,
  });

  final String name;
  final String description;
  final bool cloneFromDefault;
}

Future<Map<String, dynamic>> _sendRequest(
  DashboardClient client,
  String method,
  String endpoint, {
  Map<String, dynamic>? body,
}) async {
  final res = await client.apiRequest(method, endpoint, body: body);
  if (res.statusCode < 200 || res.statusCode >= 300) {
    throw Exception(_responseError(res.body, res.statusCode));
  }
  if (res.body.trim().isEmpty) return const {};
  final decoded = jsonDecode(res.body);
  return decoded is Map<String, dynamic> ? decoded : const {};
}

String _responseError(String body, int status) {
  try {
    final decoded = jsonDecode(body);
    if (decoded is Map && decoded['detail'] != null) {
      return decoded['detail'].toString();
    }
  } catch (_) {}
  return 'HTTP $status';
}

String _friendlyError(Object error) {
  if (error is DashboardHttpException) {
    return 'HTTP ${error.statusCode}';
  }
  return error
      .toString()
      .replaceFirst('Exception: ', '')
      .replaceFirst('DashboardHttpException: ', '');
}
