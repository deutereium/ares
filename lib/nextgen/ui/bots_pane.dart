// Bots tab of the NextGen sidebar. Group chats live here, matching Hermes
// Desktop; Sessions remains the place for ordinary chats only.
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../data/nextgen_bots.dart';
import '../nextgen_l10n.dart';
import '../theme/nextgen_theme.dart';
import 'avatar.dart';
import 'bot_edit_sheet.dart';
import 'widgets.dart';

class NgBotsPane extends StatefulWidget {
  const NgBotsPane({
    super.key,
    required this.model,
    required this.onOpenBot,
    required this.onOpenGroup,
  });

  final NgBotsModel model;
  final ValueChanged<NgBot> onOpenBot;
  final ValueChanged<NgGroupChat> onOpenGroup;

  @override
  State<NgBotsPane> createState() => _NgBotsPaneState();
}

class _NgBotsPaneState extends State<NgBotsPane> {
  @override
  Widget build(BuildContext context) {
    final model = widget.model;
    return AnimatedBuilder(
      animation: model,
      builder: (context, _) {
        if (model.loading && model.bots.isEmpty && model.groups.isEmpty) {
          return const Center(child: CircularProgressIndicator());
        }
        if (model.error != null &&
            model.bots.isEmpty &&
            model.groups.isEmpty) {
          return NgEmpty(
            icon: Icons.cloud_off_outlined,
            title: ngL.ng_couldn_t_load_insights,
            body: model.error,
          );
        }
        final groups = model.filteredGroups;
        final sections = model.botSections;
        final empty = groups.isEmpty && sections.isEmpty;
        if (empty) {
          return ListView(
            key: const Key('ng-bots-list'),
            padding: const EdgeInsets.only(bottom: 96),
            children: [
              Padding(
                padding: const EdgeInsets.all(24),
                child: NgEmpty(
                  icon: Icons.smart_toy_outlined,
                  title: ngL.ng_no_bots,
                  body: ngL.ng_search_bots,
                ),
              ),
            ],
          );
        }

        final searching = model.query.isNotEmpty;
        final leading = (groups.isNotEmpty ? 1 : 0) + groups.length;
        final items = <Widget>[
          if (groups.isNotEmpty)
            KeyedSubtree(
              key: const ValueKey('ng-bots-groups-header'),
              child: _sectionHeader(
                Icons.groups_outlined,
                ngL.ng_group_chats,
                groups.length,
              ),
            ),
          for (final group in groups)
            KeyedSubtree(
              key: ValueKey('ng-bots-group-${group.id}'),
              child: _GroupRow(
                group: group,
                onTap: () => widget.onOpenGroup(group),
                onManage: () => _manageGroup(group),
              ),
            ),
          for (final (sectionIndex, entry) in sections.entries.indexed)
            KeyedSubtree(
              key: ValueKey('ng-bots-folder-item-${entry.key}'),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _folderHeader(
                    name: entry.key,
                    count: entry.value.length,
                    collapsed:
                        !searching && model.isSectionCollapsed(entry.key),
                    searching: searching,
                    itemIndex: leading + sectionIndex,
                  ),
                  if (searching || !model.isSectionCollapsed(entry.key))
                    for (final bot in entry.value)
                      _BotRow(
                        bot: bot,
                        bytes: model.avatarBytes(bot.name),
                        unread: model.isBotUnread(bot.name),
                        running: model.isRunning(bot),
                        onTap: () => widget.onOpenBot(bot),
                        onManage: () => _manageBot(bot),
                      ),
                ],
              ),
            ),
        ];
        if (sections.isEmpty) {
          return ListView(
            key: const Key('ng-bots-list'),
            padding: const EdgeInsets.only(bottom: 96),
            children: items,
          );
        }
        return ReorderableListView.builder(
          key: const Key('ng-bots-list'),
          padding: const EdgeInsets.only(bottom: 96),
          buildDefaultDragHandles: false,
          itemCount: items.length,
          onReorderItem: _reorderSections,
          itemBuilder: (context, index) => items[index],
        );
      },
    );
  }

  void _reorderSections(int oldIndex, int newIndex) {
    final model = widget.model;
    final groups = model.filteredGroups;
    final leading = (groups.isNotEmpty ? 1 : 0) + groups.length;
    final sections = model.botSections.keys.toList();
    final from = oldIndex - leading;
    if (from < 0 || from >= sections.length) return;
    if (sections[from] == 'unassigned') return;
    var to = newIndex - leading;
    if (to < 0) to = 0;
    model.reorderSection(from, to);
  }

  Widget _folderHeader({
    required String name,
    required int count,
    required bool collapsed,
    required bool searching,
    required int itemIndex,
  }) {
    final c = NgColors.of(context);
    final unassigned = name == 'unassigned';
    final label = unassigned ? ngL.ng_unassigned : name;
    final canReorder = !unassigned && !searching;
    return Semantics(
      button: true,
      expanded: !collapsed,
      child: InkWell(
        key: Key('ng-bots-folder-$name'),
        onTap: searching ? null : () => widget.model.toggleSection(name),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 12, 8, 6),
          child: Row(
            children: [
              Icon(
                collapsed ? Icons.chevron_right : Icons.expand_more,
                size: 16,
                color: c.text3,
              ),
              const SizedBox(width: 4),
              Icon(
                unassigned ? Icons.folder_off_outlined : Icons.folder_outlined,
                size: 15,
                color: c.text3,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  label.toUpperCase(),
                  style: NgType.caption.copyWith(color: c.text3),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              Text('$count', style: NgType.caption.copyWith(color: c.text3)),
              if (canReorder)
                ReorderableDragStartListener(
                  index: itemIndex,
                  child: Padding(
                    padding: const EdgeInsets.only(left: 4),
                    child: Icon(Icons.drag_handle, size: 16, color: c.text3),
                  ),
                )
              else
                const SizedBox(width: 16),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _manageBot(NgBot bot) async {
    await showNgBotEditSheet(
      context,
      model: widget.model,
      bot: bot,
      folders: widget.model.botSections.keys
          .where((key) => key != 'unassigned')
          .toList(growable: false),
    );
  }

  Future<void> _manageGroup(NgGroupChat group) async {
    final action = await showNgSheet<String>(
      context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.edit_outlined),
              title: Text(ngL.ng_rename),
              onTap: () => Navigator.of(ctx).pop('rename'),
            ),
            ListTile(
              leading: const Icon(Icons.delete_outline),
              title: Text(ngL.ng_delete),
              onTap: () => Navigator.of(ctx).pop('delete'),
            ),
          ],
        ),
      ),
    );
    if (!mounted || action == null) return;
    switch (action) {
      case 'rename':
        final name = await ngPromptText(
          context,
          title: ngL.ng_rename,
          initial: group.name,
          confirm: ngL.ng_save,
        );
        if (name == null || !mounted) return;
        await _run(
          () => widget.model.renameGroup(group, name),
          fail: ngL.ng_couldn_t_rename,
        );
        break;
      case 'delete':
        final ok = await ngConfirm(
          context,
          title: ngL.ng_delete,
          body: ngL.ng_it_is_removed_from_the_gateway,
          confirm: ngL.ng_delete,
        );
        if (!ok || !mounted) return;
        await _run(
          () => widget.model.deleteGroup(group),
          fail: ngL.ng_couldn_t_save,
        );
        break;
      default:
        break;
    }
  }

  Future<void> _run(Future<void> Function() action,
      {required String Function(Object) fail}) async {
    try {
      await action();
    } catch (e) {
      if (mounted) ngToast(context, fail('$e'));
    }
  }

  Widget _sectionHeader(IconData icon, String label, int count) {
    final c = NgColors.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 6),
      child: Row(
        children: [
          Icon(icon, size: 15, color: c.text3),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              label.toUpperCase(),
              style: NgType.caption.copyWith(color: c.text3),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          Text('$count', style: NgType.caption.copyWith(color: c.text3)),
        ],
      ),
    );
  }
}

class _BotRow extends StatelessWidget {
  const _BotRow({
    required this.bot,
    required this.bytes,
    required this.unread,
    required this.running,
    required this.onTap,
    required this.onManage,
  });

  final NgBot bot;
  final Uint8List? bytes;
  final bool unread;
  final bool running;
  final VoidCallback onTap;
  final VoidCallback onManage;

  @override
  Widget build(BuildContext context) {
    final c = NgColors.of(context);
    return ListTile(
      key: Key('ng-bot-${bot.name}'),
      tileColor: unread ? c.successSoft : null,
      onTap: onTap,
      onLongPress: onManage,
      leading: NgAvatar(name: bot.name, bytes: bytes),
      title: Row(
        children: [
          Expanded(
            child: Text(
              bot.title,
              style: NgType.body.copyWith(
                color: c.text,
                fontWeight: unread ? FontWeight.w700 : null,
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          if (running)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: SizedBox(
                key: Key('ng-bot-running-${bot.name}'),
                width: 10,
                height: 10,
                child: CircularProgressIndicator(
                  strokeWidth: 1.6,
                  color: c.accent,
                ),
              ),
            ),
          if (unread)
            Padding(
              padding: const EdgeInsets.only(right: 6),
              child: Semantics(
                label: ngL.ng_unread_finished,
                child: Container(
                  key: Key('ng-bot-unread-${bot.name}'),
                  width: 8,
                  height: 8,
                  decoration: BoxDecoration(
                    color: c.success,
                    shape: BoxShape.circle,
                  ),
                ),
              ),
            ),
          if (bot.lastActiveMs > 0)
            Text(
              ngAgo(DateTime.fromMillisecondsSinceEpoch(bot.lastActiveMs)),
              style: NgType.caption.copyWith(
                color: unread ? c.text2 : c.text3,
                fontWeight: unread ? FontWeight.w600 : null,
              ),
            ),
        ],
      ),
      subtitle: Text(
        bot.preview.isEmpty ? bot.description : bot.preview,
        style: NgType.caption.copyWith(
          color: unread ? c.text2 : c.text3,
          fontWeight: unread ? FontWeight.w600 : null,
        ),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      trailing: IconButton(
        key: Key('ng-bot-manage-${bot.name}'),
        tooltip: ngL.edit,
        icon: Icon(Icons.more_vert, size: 18, color: c.text3),
        padding: EdgeInsets.zero,
        style: IconButton.styleFrom(
          fixedSize: const Size(28, 32),
          padding: EdgeInsets.zero,
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        ),
        onPressed: onManage,
      ),
    );
  }
}

class _GroupRow extends StatelessWidget {
  const _GroupRow({
    required this.group,
    required this.onTap,
    required this.onManage,
  });

  final NgGroupChat group;
  final VoidCallback onTap;
  final VoidCallback onManage;

  @override
  Widget build(BuildContext context) {
    final c = NgColors.of(context);
    return ListTile(
      key: Key('ng-group-${group.id}'),
      onTap: onTap,
      onLongPress: onManage,
      leading: NgAvatarStack(names: group.members),
      title: Row(
        children: [
          Expanded(
            child: Text(
              group.name,
              style: NgType.body.copyWith(color: c.text),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          if (group.lastActiveMs > 0)
            Text(
              ngAgo(DateTime.fromMillisecondsSinceEpoch(group.lastActiveMs)),
              style: NgType.caption.copyWith(color: c.text3),
            ),
        ],
      ),
      subtitle: Text(
        group.preview,
        style: NgType.caption.copyWith(color: c.text3),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      trailing: IconButton(
        key: Key('ng-group-manage-${group.id}'),
        tooltip: ngL.ng_rename,
        icon: Icon(Icons.more_vert, size: 18, color: c.text3),
        padding: EdgeInsets.zero,
        style: IconButton.styleFrom(
          fixedSize: const Size(28, 32),
          padding: EdgeInsets.zero,
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        ),
        onPressed: onManage,
      ),
    );
  }
}

/// Read-only room detail until a full group chat composer is wired. Messages
/// and the roster come straight from the Desktop ui_meta mirror.
Future<void> showNgGroupChatSheet(
  BuildContext context, {
  required NgGroupChat group,
  required Map<String, Uint8List?> avatars,
}) =>
    showNgSheet(
      context,
      builder: (context) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(context).height * 0.72,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 12),
                child: Row(
                  children: [
                    NgAvatarStack(names: group.members),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        group.name,
                        style: NgType.heading,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),
              ),
              if (group.members.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 20),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: Text(
                      '${ngL.ng_members}: ${group.members.join(', ')}',
                      style: NgType.caption.copyWith(
                        color: NgColors.of(context).text3,
                      ),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
              Flexible(
                child: ListView.builder(
                  shrinkWrap: true,
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
                  itemCount: group.messages.length,
                  itemBuilder: (context, i) {
                    final m = group.messages[i];
                    return Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          NgAvatar(
                            name: m.isUser ? 'default' : m.author,
                            bytes: avatars[m.author],
                            size: 28,
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  m.isUser ? 'You' : m.author,
                                  style: NgType.caption.copyWith(
                                    color: NgColors.of(context).text3,
                                  ),
                                ),
                                Text(m.text, style: NgType.body),
                              ],
                            ),
                          ),
                        ],
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
