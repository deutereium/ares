// Cross-chat artifact browser, the NextGen counterpart of Hermes Desktop's
// Artifacts view. There is no gateway listing RPC: the index is rebuilt from
// the most recent transcripts and cached between visits.
import 'dart:async';

import 'package:flutter/material.dart';

import '../../core/models/session.dart';
import '../../core/widgets/markdown_link_handler.dart';
import '../data/artifacts.dart';
import '../data/artifacts_cache.dart';
import '../data/history_rows.dart';
import '../theme/nextgen_theme.dart';
import '../nextgen_l10n.dart';
import 'nextgen_scope.dart';
import 'sessions_sidebar.dart';
import 'widgets.dart';

enum _NgArtifactFilter { all, image, file, link }

class NgArtifactsPage extends StatefulWidget {
  const NgArtifactsPage({
    super.key,
    required this.sessions,
    required this.onOpenSession,
  });

  final NgSessionsModel sessions;
  final ValueChanged<Session> onOpenSession;

  @override
  State<NgArtifactsPage> createState() => _NgArtifactsPageState();
}

class _NgArtifactsPageState extends State<NgArtifactsPage> {
  final _search = TextEditingController();
  List<NgArtifact> _artifacts = const [];
  _NgArtifactFilter _filter = _NgArtifactFilter.all;
  bool _loading = false;
  int _done = 0;
  int _total = 0;
  String? _error;
  int _generation = 0;
  NgArtifactsCache? _cache;

  @override
  void initState() {
    super.initState();
    final scope = NgScope.of(context);
    _cache = NgArtifactsCache(
      scope.prefs,
      NgArtifactsCache.keyFor(
        connectionId: scope.connection.id,
        profile: scope.gateway.profile,
        gateway: scope.gateway.url.display,
      ),
    );
    _artifacts = _cache!.read();
    WidgetsBinding.instance.addPostFrameCallback((_) => _refresh());
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  /// At most 30 recent chats, matching Desktop's artifact index window.
  static const _sessionLimit = 30;

  Future<void> _refresh() async {
    final generation = ++_generation;
    bool current() => mounted && generation == _generation;
    setState(() {
      _loading = true;
      _error = null;
      _done = 0;
      _total = 0;
    });
    try {
      // Opening Artifacts before the drawer has ever loaded means there is
      // nothing to index yet; ask for one session page first.
      if (widget.sessions.sessions.isEmpty) {
        await widget.sessions.refresh();
        if (!current()) return;
      }
      final sessions = widget.sessions.sessions
          .take(_sessionLimit)
          .toList(growable: false);
      final artifacts = await ngLoadArtifacts(
        sessions: sessions,
        loadPage: (session, {required limit, required offset}) async {
          final client = widget.sessions.apiFor(session);
          return ngDecodeHistory(
            await client.getMessagesBytes(
              session.id,
              limit: limit,
              offset: offset,
              profile: widget.sessions.profileOf(session),
            ),
          );
        },
        onProgress: (done, total) {
          if (current()) {
            setState(() {
              _done = done;
              _total = total;
            });
          }
        },
      );
      if (!current()) return;
      if (mounted) {
        // ignore: unawaited_futures
        _cache?.write(artifacts);
      }
      if (!mounted) return;
      setState(() => _artifacts = artifacts);
    } catch (e) {
      if (current()) setState(() => _error = '$e');
    } finally {
      if (current()) setState(() => _loading = false);
    }
  }

  List<NgArtifact> get _visible {
    final query = _search.text.trim().toLowerCase();
    return _artifacts.where((a) {
      if (_filter != _NgArtifactFilter.all &&
          a.kind.name != _filter.name) {
        return false;
      }
      if (query.isEmpty) return true;
      return a.label.toLowerCase().contains(query) ||
          a.value.toLowerCase().contains(query) ||
          a.sessionTitle.toLowerCase().contains(query);
    }).toList();
  }

  @override
  Widget build(BuildContext context) {
    final c = NgColors.of(context);
    final visible = _visible;
    return NgPage(
      title: 'Artifacts',
      actions: [
        IconButton(
          key: const Key('ng-artifacts-refresh'),
          tooltip: ngL.ng_try_again,
          onPressed: _loading ? null : _refresh,
          icon: const Icon(Icons.refresh),
          color: c.text2,
        ),
      ],
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 10),
            child: TextField(
              key: const Key('ng-artifacts-search'),
              controller: _search,
              onChanged: (_) => setState(() {}),
              style: NgType.bodySmall.copyWith(color: c.text),
              decoration: InputDecoration(
                hintText: 'Search artifacts',
                hintStyle: NgType.bodySmall.copyWith(color: c.text3),
                prefixIcon: Icon(Icons.search, size: 18, color: c.text3),
                filled: true,
                fillColor: c.surface,
                contentPadding: const EdgeInsets.symmetric(vertical: 10),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(NgRadii.md),
                  borderSide: BorderSide(color: c.stroke),
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(NgRadii.md),
                  borderSide: BorderSide(color: c.stroke),
                ),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: NgSegmented<_NgArtifactFilter>(
              values: _NgArtifactFilter.values,
              selected: _filter,
              labelOf: (f) => switch (f) {
                _NgArtifactFilter.all => 'All',
                _NgArtifactFilter.image => 'Images',
                _NgArtifactFilter.file => 'Files',
                _NgArtifactFilter.link => 'Links',
              },
              onChanged: (f) => setState(() => _filter = f),
            ),
          ),
          const SizedBox(height: 10),
          if (_error != null && _artifacts.isEmpty)
            NgEmpty(
              icon: Icons.auto_awesome_outlined,
              title: ngL.ng_couldn_t_load_insights,
              body: _error,
              action: FilledButton.tonal(
                onPressed: _refresh,
                child: Text(ngL.ng_try_again),
              ),
            )
          else
            Expanded(
              child: ListView(
                key: const Key('ng-artifacts-list'),
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 32),
                children: [
                  if (_loading)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: Row(
                        children: [
                          SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: c.accent,
                            ),
                          ),
                          const SizedBox(width: 10),
                          Text(
                            _total > 0
                                ? 'Indexing chats $_done of $_total…'
                                : 'Indexing recent chats…',
                            style: NgType.caption.copyWith(color: c.text3),
                          ),
                        ],
                      ),
                    ),
                  if (visible.isEmpty && !_loading)
                    NgEmpty(
                      icon: Icons.auto_awesome_outlined,
                      title: 'No artifacts yet',
                      body: 'Generated files, images and links from your '
                          'recent chats show up here.',
                    ),
                  for (final artifact in visible)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: _artifactCard(c, artifact),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _artifactCard(NgColors c, NgArtifact artifact) {
    final (IconData icon, Color tint) = switch (artifact.kind) {
      NgArtifactKind.image => (Icons.image_outlined, c.accent),
      NgArtifactKind.file => (Icons.insert_drive_file_outlined, c.success),
      NgArtifactKind.link => (Icons.link, c.warning),
    };
    final isLink = artifact.kind == NgArtifactKind.link;
    return NgCard(
      key: ValueKey('ng-artifact-${artifact.id}'),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      onTap: () => isLink
          ? unawaited(openMarkdownWebLink(context, artifact.value))
          : widget.onOpenSession(artifact.session),
      child: Row(
        children: [
          Container(
            width: 38,
            height: 38,
            decoration: BoxDecoration(
              color: tint.withValues(alpha: 0.14),
              borderRadius: BorderRadius.circular(NgRadii.sm),
            ),
            child: Icon(icon, size: 19, color: tint),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  artifact.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: NgType.label.copyWith(color: c.text),
                ),
                const SizedBox(height: 2),
                Text(
                  artifact.value,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: NgType.caption.copyWith(color: c.text3),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text(
                ngAgo(artifact.time),
                style: NgType.caption.copyWith(color: c.textMuted),
              ),
              const SizedBox(height: 2),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 110),
                child: Text(
                  artifact.sessionTitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: NgType.caption.copyWith(color: c.text3),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

}
