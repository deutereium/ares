// Cross-chat artifact browser, the NextGen counterpart of Hermes Desktop's
// Artifacts view. There is no gateway listing RPC: the index is rebuilt from
// the most recent transcripts and cached between visits.
import 'dart:async';

import 'package:flutter/material.dart';

import '../../core/services/connection_manager.dart';
import '../../core/services/remote_files_client.dart';
import '../../core/utils/delivered_files.dart';
import '../../core/utils/media_tags.dart';
import '../../core/widgets/markdown_link_handler.dart';
import '../../core/widgets/media_artifact_card.dart';
import '../data/artifacts.dart';
import '../data/artifacts_index.dart';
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
  late final NgArtifactsController _index;
  _NgArtifactFilter _filter = _NgArtifactFilter.all;

  @override
  void initState() {
    super.initState();
    _index = widget.sessions.artifactsIndex;
    _index.addListener(_onIndexChanged);
    // Indexing is owned by the sessions model, so this run survives the page
    // being popped and the next visit can join it.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_index.refresh());
    });
  }

  @override
  void dispose() {
    _index.removeListener(_onIndexChanged);
    _search.dispose();
    // Deliberately not cancelling the index: it continues in the background.
    super.dispose();
  }

  void _onIndexChanged() {
    if (mounted) setState(() {});
  }

  /// Gateway files open in the same preview/download sheet as chat
  /// attachments; only genuine web links leave the app.
  Future<void> _openArtifact(NgArtifact artifact) async {
    if (artifact.kind == NgArtifactKind.link) {
      await openMarkdownWebLink(context, artifact.value);
      return;
    }
    final path = deliveredFilePathFromHref(artifact.value) ?? artifact.value;
    if (path.isEmpty) return;
    final scope = NgScope.of(context);
    final session = artifact.session;
    final profile =
        widget.sessions.profileOf(session) ?? scope.gateway.profile;
    await openMediaFilePreview(
      context: context,
      filesClient: () => RemoteFilesClient(
        dashboard: DashboardClient.fromConnection(scope.connection),
        profile: profile,
        sessionId: session.id,
        maxDownloadBytes: maxAttachmentDownloadBytes,
      ),
      ref: MediaTagRef(path: path),
      sourceIdentity: '${scope.connection.id}|${profile ?? ''}|${session.id}',
    );
  }

  List<NgArtifact> get _visible {
    final query = _search.text.trim().toLowerCase();
    return _index.artifacts.where((a) {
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
          onPressed: _index.loading ? null : _index.refresh,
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
          if (_index.error != null && _index.artifacts.isEmpty)
            NgEmpty(
              icon: Icons.auto_awesome_outlined,
              title: ngL.ng_couldn_t_load_insights,
              body: _index.error,
              action: FilledButton.tonal(
                onPressed: _index.refresh,
                child: Text(ngL.ng_try_again),
              ),
            )
          else
            Expanded(
              child: ListView(
                key: const Key('ng-artifacts-list'),
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 32),
                children: [
                  if (_index.loading)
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
                            _index.total > 0
                                ? 'Indexing chats $_index.done of $_index.total…'
                                : 'Indexing recent chats…',
                            style: NgType.caption.copyWith(color: c.text3),
                          ),
                        ],
                      ),
                    ),
                  if (visible.isEmpty && !_index.loading)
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
    return NgCard(
      key: ValueKey('ng-artifact-${artifact.id}'),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      onTap: () => unawaited(_openArtifact(artifact)),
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
          IconButton(
            key: ValueKey('ng-artifact-chat-${artifact.id}'),
            tooltip: ngL.assets_open_chat(artifact.sessionTitle),
            onPressed: () => widget.onOpenSession(artifact.session),
            icon: const Icon(Icons.chat_bubble_outline, size: 16),
            color: c.text3,
            visualDensity: VisualDensity.compact,
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
          ),
        ],
      ),
    );
  }
}
