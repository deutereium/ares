// The NextGen chat: Kyllene's transcript (markdown replies with collapsible
// thinking and tool rows), status line, inline approval/question panel and the
// pill composer (model chip, dictation, send/stop, steer or queue while busy).
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:flutter_markdown/flutter_markdown.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/l10n/l10n.dart';
import '../../core/parked_automotive.dart';
import '../../core/models/attachment_draft.dart';
import '../../core/services/connection_manager.dart';
import '../../core/services/remote_files_client.dart';
import '../../core/services/legal_links.dart';
import '../../core/utils/delivered_files.dart';
import '../../core/utils/media_tags.dart';
import '../../core/widgets/markdown_code_block.dart';
import '../../core/widgets/media_artifact_card.dart';
import '../../core/widgets/slash_command_highlight.dart';
import '../../core/services/android_voice_composer_adapter.dart';
import '../../core/services/attachment_controller.dart' show attachmentMimeType;
import '../../core/services/attachment_draft_service.dart';
import '../../core/services/voice_composer_adapter.dart';
import '../data/chat_controller.dart';
import '../data/nextgen_bots.dart';
import '../data/nextgen_gateway.dart';
import '../data/read_aloud.dart';
import '../data/slash_catalog.dart';
import '../data/slash_exec.dart';
import '../theme/nextgen_theme.dart';
import 'avatar.dart';
import 'chat_pet.dart';
import 'model_sheet.dart';
import 'nextgen_scope.dart';
import 'os_intake.dart';
import 'process_badge.dart';
import 'profile_switcher.dart';
import 'project_greeting.dart';
import 'session_dock.dart';
import 'sessions_sidebar.dart';
import 'slash_command_info.dart';
import 'slash_suggestions.dart';
import 'widgets.dart';
import '../nextgen_l10n.dart';

Object _toolSignature(NgTool tool) => Object.hash(
  tool.id,
  tool.name,
  tool.detail,
  tool.running,
  tool.failed,
  tool.summary,
  tool.durationSeconds,
  tool.input?.length,
  tool.output?.length,
  tool.startedAt,
  tool.finishedAt,
);

bool get _isDesktopPlatform =>
    defaultTargetPlatform == TargetPlatform.linux ||
    defaultTargetPlatform == TargetPlatform.macOS ||
    defaultTargetPlatform == TargetPlatform.windows;

class NgChatView extends StatefulWidget {
  const NgChatView({
    super.key,
    required this.chat,
    required this.onOpenSidebar,
    this.onOpenDestinations,
    this.sessions,
    this.bots,
    required this.onNewChat,
    this.readAloudFactory,
  });

  final NgChatController chat;

  /// Opens the sessions drawer on narrow windows. Null on wide desktop
  /// windows, where the session list is permanently shown beside the chat.
  final VoidCallback? onOpenSidebar;

  /// Opens the right sidebar (destination shortcuts) from the top bar.
  final VoidCallback? onOpenDestinations;

  /// The sidebar's list, for a dot on its button while other chats are unread.
  final NgSessionsModel? sessions;

  /// Live bot roster. The chat header uses it so an avatar that arrives after
  /// the chat opened still replaces the generated face.
  final NgBotsModel? bots;

  final VoidCallback onNewChat;

  /// Test hook: supplies the read-aloud controller (e.g. a fake speaker).
  @visibleForTesting
  final NgReadAloud Function()? readAloudFactory;

  @override
  State<NgChatView> createState() => _NgChatViewState();
}

class _NgChatViewState extends State<NgChatView> {
  /// A fresh files client per card: cards close theirs when done, so they
  /// must not share the gateway's own dashboard connection.
  RemoteFilesDataSource _filesClient() {
    final scope = NgScope.of(context);
    return RemoteFilesClient(
      dashboard: DashboardClient.fromConnection(scope.connection),
      // Files belong to the chat's own profile, not the connection's default.
      profile: chat.sessionProfile ?? scope.gateway.profile,
      sessionId: chat.storedId,
      maxDownloadBytes: maxAttachmentDownloadBytes,
    );
  }

  final _input = SlashCommandHighlightController();

  /// The composer's command catalogue: it decides both the highlight and
  /// whether a sent `/command` runs on the gateway.
  final _slashCatalog = NgSlashCatalog();

  /// Whether the `/` suggestions box is showing (it keeps the command info
  /// card away).
  bool _suggestionsOpen = false;
  final _focus = FocusNode();
  final _scroll = ScrollController();
  Timer? _ticker;

  /// Height of the floating dock + composer, so the transcript can reserve
  /// room for it while still scrolling underneath.
  final _bottomPanelKey = GlobalKey();
  double _bottomInset = 0;

  /// Streamed reply text only rebuilds the transcript. The page around it
  /// (app bar, dock, composer) refreshes through [setState] when something it
  /// shows changes, which is rare during a turn.
  final ValueNotifier<int> _transcriptTick = ValueNotifier<int>(0);
  Object? _shellState;

  /// Rows unchanged since the last build keep their widget instance, so
  /// Flutter skips rebuilding their subtrees while one reply streams.
  final Map<String, Widget> _rowCache = {};
  final Map<String, Object> _rowSignatures = {};
  Object? _rowLook;

  void _syncBottomInset() {
    final box =
        _bottomPanelKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize || !mounted) return;
    final height = box.size.height;
    if ((height - _bottomInset).abs() <= 0.5) return;
    setState(() => _bottomInset = height);
  }

  /// Files picked for the next message.
  final List<AttachmentDraft> _drafts = [];
  bool _preparing = false;
  final _imagePicker = ImagePicker();

  /// OS intake (drops, clipboard files) runs one at a time so slot limits and
  /// the draft list stay consistent.
  final List<OsIntakeFile> _intake = [];
  bool _intakeRunning = false;

  VoiceComposerAdapter? _voice;
  bool _listening = false;
  String _beforeDictation = '';

  /// One read-aloud engine for this transcript: the reading reply's action
  /// row shows Stop, and starting another reply stops the current one.
  late final NgReadAloud _readAloud;

  NgChatController get chat => widget.chat;

  /// Tracks the socket so a failed load can retry itself on reconnect.
  bool _gatewayUp = false;

  @override
  void initState() {
    super.initState();
    chat.addListener(_onChat);
    _gatewayUp = chat.gateway.state.isConnected;
    chat.gateway.addListener(_onGateway);
    _readAloud = (widget.readAloudFactory ?? NgReadAloud.new)();
    _readAloud.addListener(_onReadAloud);
    _readAloud.onUnavailable = () {
      if (mounted) {
        ngToast(context, ngL.read_aloud_is_unavailable_on_this_device);
      }
    };
    _input.addListener(() => setState(() {}));
    _focus.onKeyEvent = _composerKeys;
    _scroll.addListener(_maybeLoadOlder);
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (chat.running && mounted) setState(() {});
    });
  }

  @override
  void didUpdateWidget(covariant NgChatView old) {
    super.didUpdateWidget(old);
    if (old.chat != chat) {
      old.chat.removeListener(_onChat);
      old.chat.gateway.removeListener(_onGateway);
      chat.addListener(_onChat);
      _gatewayUp = chat.gateway.state.isConnected;
      chat.gateway.addListener(_onGateway);
      _shellState = null;
      _rowLook = null;
      _rowCache.clear();
      _rowSignatures.clear();
      // A reply being read belongs to the chat we left.
      unawaited(_readAloud.stop());
    }
  }

  void _onReadAloud() {
    if (!mounted) return;
    // Classic settles dictation before reading a reply aloud; do not let
    // the mic keep listening to the engine's own playback.
    if (_readAloud.readingKey != null && _listening) {
      _listening = false;
      final voice = _voice;
      if (voice != null) unawaited(voice.stop());
    }
    setState(() {});
  }

  void _onChat() {
    if (!mounted) return;
    // A retry or history reload can remove the reply being read; do not
    // keep speaking a row that no longer has a Stop affordance.
    final reading = _readAloud.readingKey;
    if (reading != null && !chat.items.any((item) => item.key == reading)) {
      unawaited(_readAloud.stop());
    }
    final shell = _shellStateSignature();
    if (shell != _shellState) {
      _shellState = shell;
      setState(() {});
    } else {
      // Only the transcript changed: rebuild it without the app bar, dock
      // and composer above it.
      _transcriptTick.value++;
    }
  }

  /// What the page around the transcript shows. Reply text, tool progress
  /// and thinking frames are deliberately absent: those rebuild the
  /// transcript alone, through [_transcriptTick].
  Object _shellStateSignature() => Object.hash(
    chat.items,
    chat.items.length,
    chat.title,
    chat.isNew,
    chat.request,
    chat.queued,
    chat.queued.length,
    chat.usage,
    chat.error,
    chat.resumeError,
    chat.running,
    chat.model,
    chat.reasoningEffort,
    chat.control,
    chat.todos,
    chat.todosLive,
    _subagentSignature(),
    chat.storedId,
    chat.sessionProfile,
    chat.identity,
  );

  /// Subagents mutate in place, so their live fields are folded here rather
  /// than trusting the list identity.
  Object _subagentSignature() {
    var hash = 0;
    for (final agent in chat.subagents) {
      hash = Object.hash(
        hash,
        agent.id,
        agent.parentId,
        agent.goal,
        agent.status,
        agent.taskIndex,
        agent.model,
        agent.toolCount,
        agent.activity.length,
        agent.thinking,
        agent.summary,
        agent.durationSeconds,
        agent.finishedAt,
      );
    }
    return hash;
  }

  void _onGateway() {
    final up = chat.gateway.state.isConnected;
    final reconnected = up && !_gatewayUp;
    _gatewayUp = up;
    if (!mounted || !reconnected) return;
    if (chat.historyError != null && !chat.loadingHistory) {
      unawaited(chat.retryHistory());
    }
  }

  /// The transcript is reversed, so its top is the scroll's far end: fetch
  /// the page before when the reader gets near it.
  void _maybeLoadOlder() {
    if (!_scroll.hasClients || !chat.hasOlder || chat.loadingOlder) return;
    if (_scroll.position.extentAfter >= 800) return;
    unawaited(chat.loadOlder());
  }

  /// The transcript and composer are capped at 920px, leaving empty gutters on
  /// both sides in a wide window. A wheel over that blank space still scrolls
  /// the transcript instead of doing nothing.
  void _scrollFromGutter(PointerScrollEvent event, double width) {
    const transcriptWidth = 920.0;
    final gutter = (width - transcriptWidth) / 2;
    if (gutter <= 0) return;
    final x = event.localPosition.dx;
    if (x >= gutter && x <= width - gutter) return;
    if (!_scroll.hasClients) return;
    final position = _scroll.position;
    if (!position.hasContentDimensions) return;
    // The list is reversed: a wheel-down must move toward newer rows.
    final target = (position.pixels - event.scrollDelta.dy).clamp(
      position.minScrollExtent,
      position.maxScrollExtent,
    );
    if (target != position.pixels) _scroll.jumpTo(target);
  }

  @override
  void dispose() {
    chat.removeListener(_onChat);
    chat.gateway.removeListener(_onGateway);
    _readAloud.removeListener(_onReadAloud);
    _readAloud.dispose();
    _ticker?.cancel();
    _transcriptTick.dispose();
    _input.dispose();
    _slashCatalog.dispose();
    _focus.dispose();
    _scroll.dispose();
    _voice?.dispose();
    // Unsent picks only live in the app cache.
    if (_drafts.isNotEmpty) {
      unawaited(chat.attachmentService.removeAll(List.of(_drafts)));
    }
    super.dispose();
  }

  int get _slotsLeft => maxRemoteAttachmentDrafts - _drafts.length;

  Future<void> _attach() async {
    final c = NgColors.of(context);
    final choice = await showNgSheet<String>(
      context,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: Icon(Icons.photo_library_outlined, color: c.text2),
              title: Text(ngL.ng_photos),
              onTap: () => Navigator.pop(context, 'photos'),
            ),
            if (!_isDesktopPlatform)
              ListTile(
                leading: Icon(Icons.photo_camera_outlined, color: c.text2),
                title: Text(ngL.ng_camera),
                onTap: () => Navigator.pop(context, 'camera'),
              ),
            ListTile(
              leading: Icon(Icons.attach_file, color: c.text2),
              title: Text(ngL.ng_files),
              onTap: () => Navigator.pop(context, 'files'),
            ),
          ],
        ),
      ),
    );
    if (choice == null || !mounted) return;
    if (_slotsLeft <= 0) {
      ngToast(
        context,
        ngL.ng_you_can_attach_up_to_files(maxRemoteAttachmentDrafts),
      );
      return;
    }
    setState(() => _preparing = true);
    final errors = <String>[];
    try {
      switch (choice) {
        case 'photos' || 'camera':
          final images = choice == 'camera'
              ? [
                  ?await _imagePicker.pickImage(
                    source: ImageSource.camera,
                    imageQuality: 75,
                    maxWidth: 1600,
                    maxHeight: 1600,
                  ),
                ]
              : await _imagePicker.pickMultiImage(
                  imageQuality: 75,
                  maxWidth: 1600,
                  maxHeight: 1600,
                );
          for (final image in images.take(_slotsLeft)) {
            try {
              final draft = await chat.attachmentService.prepareImage(
                sourcePath: image.path,
                displayName: image.name,
                existingDrafts: _drafts,
                mode: AttachmentDraftMode.remoteGateway,
                maxTotalBytes: maxNextGenAttachmentDraftBytes,
              );
              if (mounted) setState(() => _drafts.add(draft));
            } on AttachmentDraftException catch (e) {
              errors.add(e.message);
            }
          }
        case 'files':
          final result = await FilePicker.platform.pickFiles(
            type: FileType.any,
            allowMultiple: true,
            withData: false,
          );
          for (final file in (result?.files ?? const []).take(_slotsLeft)) {
            final path = file.path;
            if (path == null) {
              errors.add(ngL.ng_couldn_t_read(file.name));
              continue;
            }
            try {
              final draft = await chat.attachmentService.prepareGenericFile(
                sourcePath: path,
                displayName: file.name,
                mediaType:
                    attachmentMimeType((file.extension ?? '').toLowerCase()) ??
                    'application/octet-stream',
                existingDrafts: _drafts,
                // Kyllene's limit: files past the inline size stream to the
                // gateway's upload, which takes up to 100 MB each.
                maxFileBytes: maxNextGenAttachmentBytes,
                maxTotalBytes: maxNextGenAttachmentDraftBytes,
              );
              if (mounted) setState(() => _drafts.add(draft));
            } on AttachmentDraftException catch (e) {
              errors.add(e.message);
            }
          }
      }
    } catch (e) {
      errors.add(ngL.ng_couldn_t_prepare_that_file(e));
    } finally {
      if (mounted) setState(() => _preparing = false);
    }
    if (errors.isNotEmpty && mounted) ngToast(context, errors.first);
  }

  String _extensionOf(String name) {
    final dot = name.lastIndexOf('.');
    return dot < 0 || dot == name.length - 1
        ? ''
        : name.substring(dot + 1).toLowerCase();
  }

  /// Queues OS files (dropped or pasted) and prepares them into drafts, one
  /// at a time, respecting the same slot and size limits as the picker.
  Future<void> _acceptOsFiles(List<OsIntakeFile> files) async {
    if (files.isEmpty) return;
    _intake.addAll(files);
    if (_intakeRunning) return;
    _intakeRunning = true;
    if (mounted) setState(() => _preparing = true);
    final errors = <String>[];
    try {
      while (_intake.isNotEmpty) {
        final file = _intake.removeAt(0);
        if (!mounted) return;
        if (_slotsLeft <= 0) {
          errors.add(
            ngL.ng_you_can_attach_up_to_files(maxRemoteAttachmentDrafts),
          );
          break;
        }
        await withDroppedFileAccess(file, () async {
          if (file.directory) {
            errors.add(ngL.ng_folders_can_t_be_attached);
            return;
          }
          try {
            final draft = await chat.attachmentService.prepareGenericFile(
              sourcePath: file.path,
              displayName: file.name,
              mediaType:
                  attachmentMimeType(_extensionOf(file.name)) ??
                  'application/octet-stream',
              existingDrafts: _drafts,
              maxFileBytes: maxNextGenAttachmentBytes,
              maxTotalBytes: maxNextGenAttachmentDraftBytes,
            );
            if (mounted) setState(() => _drafts.add(draft));
          } on AttachmentDraftException catch (e) {
            errors.add(e.message);
          } catch (e) {
            errors.add(ngL.ng_couldn_t_prepare_that_file(e));
          }
        });
      }
    } finally {
      _intakeRunning = false;
      if (mounted) setState(() => _preparing = false);
    }
    if (errors.isNotEmpty && mounted) ngToast(context, errors.first);
  }

  /// A pasted image or clipboard files become attachment drafts.
  Future<void> _acceptClipboardAttachment(ClipboardAttachment found) async {
    final image = found.image;
    if (image != null) {
      await _acceptImageBytes(image, 'image/png');
      return;
    }
    if (found.files.isNotEmpty) {
      await _acceptOsFiles(await osIntakeFilesFor(found.files));
    }
  }

  Future<void> _acceptImageBytes(Uint8List bytes, String mimeType) async {
    if (_slotsLeft <= 0) {
      ngToast(
        context,
        ngL.ng_you_can_attach_up_to_files(maxRemoteAttachmentDrafts),
      );
      return;
    }
    if (mounted) setState(() => _preparing = true);
    String? staged;
    try {
      staged = await stageComposerImageBytes(bytes, mimeType: mimeType);
      final extension = switch (mimeType) {
        'image/jpeg' => 'jpg',
        'image/webp' => 'webp',
        'image/gif' => 'gif',
        _ => 'png',
      };
      final draft = await chat.attachmentService.prepareImage(
        sourcePath: staged,
        displayName: 'pasted-image.$extension',
        existingDrafts: _drafts,
        mode: AttachmentDraftMode.remoteGateway,
        maxTotalBytes: maxNextGenAttachmentDraftBytes,
      );
      if (mounted) setState(() => _drafts.add(draft));
    } on AttachmentDraftException catch (e) {
      if (mounted) ngToast(context, e.message);
    } catch (e) {
      if (mounted) ngToast(context, ngL.ng_couldn_t_prepare_that_file(e));
    } finally {
      if (staged != null) await discardStagedComposerImage(staged);
      if (mounted && !_intakeRunning) setState(() => _preparing = false);
    }
  }

  Future<void> _removeDraft(AttachmentDraft draft) async {
    setState(() => _drafts.remove(draft));
    await chat.attachmentService.removeCachedFile(draft);
  }

  /// Set while a sent `/command` waits to learn whether the gateway runs it,
  /// so a second tap cannot run it twice.
  bool _decidingCommand = false;

  /// Desktop Enter sends; Shift/Ctrl/Alt+Enter keeps composing a newline.
  /// The slash menu installs its own handler on the same node and chains here.
  KeyEventResult _composerKeys(FocusNode node, KeyEvent event) {
    if (chat.readOnly) return KeyEventResult.ignored;
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (key != LogicalKeyboardKey.enter &&
        key != LogicalKeyboardKey.numpadEnter) {
      return KeyEventResult.ignored;
    }
    final keyboard = HardwareKeyboard.instance;
    if (keyboard.isShiftPressed ||
        keyboard.isControlPressed ||
        keyboard.isMetaPressed ||
        keyboard.isAltPressed ||
        _preparing) {
      return KeyEventResult.ignored;
    }
    final hasText = _input.text.trim().isNotEmpty;
    if (!hasText && _drafts.isEmpty) return KeyEventResult.ignored;
    if (_drafts.isNotEmpty && chat.running) return KeyEventResult.ignored;
    unawaited(_send());
    return KeyEventResult.handled;
  }

  Future<void> _send() async {
    if (chat.readOnly) return;
    if (_decidingCommand) return;
    final text = _input.text.trim();
    if (text.isEmpty && _drafts.isEmpty) return;
    // A command runs at once, mid-turn too; with files it is a prompt.
    final command = _drafts.isEmpty ? NgSlashLine.parse(text) : null;
    if (command != null) {
      if (await _runCommand(command, text)) return;
      // Not a command the gateway runs: it goes out as a prompt, exactly as
      // before, provided the draft is still the one that was decided on.
      if (!mounted || _input.text.trim() != text) return;
    }
    if (_drafts.isNotEmpty) {
      if (chat.running) {
        // Files cannot ride a steer or a queued prompt: keep them for after.
        ngToast(context, ngL.ng_hermes_is_still_working);
        return;
      }
      final drafts = List.of(_drafts);
      _input.clear();
      setState(_drafts.clear);
      // A refused prompt keeps its files on the message for Retry.
      await chat.send(text, attachments: drafts);
      return;
    }
    if (text.isEmpty) return;
    _input.clear();
    if (chat.running) {
      // A prompt typed during a live turn steers it at the next safe
      // boundary, the way Desktop does: sending never blocks on the turn.
      await chat.steer(text);
      return;
    }
    await chat.send(text);
  }

  /// Runs a typed `/command`, the way Kyllene does: NextGen's own `/new`,
  /// `/reset`, `/stop` and bare `/model` here, anything the gateway would
  /// run there (see [NgSlashCatalog.runsOnGateway]). Returns false when
  /// [text] is ordinary text to send as a prompt.
  Future<bool> _runCommand(NgSlashLine command, String text) async {
    switch (command.name) {
      case 'new' || 'reset':
        _input.clear();
        widget.onNewChat();
        return true;
      case 'stop':
        _input.clear();
        if (chat.running) {
          await chat.stop();
        } else {
          ngToast(context, ngL.ng_slash_command_nothing_running);
        }
        return true;
      case 'model' when command.arg.isEmpty:
        _input.clear();
        await showNgModelSheet(context, chat);
        return true;
    }
    final owner = chat;
    _decidingCommand = true;
    final bool runs;
    try {
      _slashCatalog.scopeTo(owner.gateway, sessionId: owner.runtimeId);
      runs = await _slashCatalog.runsOnGateway(command.name);
    } finally {
      _decidingCommand = false;
    }
    if (!runs) return false;
    // Edited or switched while deciding: run nothing; the new draft stays.
    if (!mounted ||
        !identical(owner, widget.chat) ||
        _input.text.trim() != text) {
      return true;
    }
    _input.clear();
    final outcome = await owner.runCommand(command);
    if (!mounted || !identical(owner, widget.chat)) return true;
    final composerFree = _input.text.trim().isEmpty;
    switch (outcome.result) {
      case NgCommandResult.unsupported:
        // An older gateway without `slash.exec`: nothing ran, so the line is
        // sent as the prompt it always was.
        if (composerFree) {
          _setComposer(text);
          return false;
        }
        if (owner.running) {
          owner.enqueue(text);
        } else {
          await owner.send(text);
        }
      case NgCommandResult.prefill:
        final card = outcome.item;
        if (composerFree) {
          _setComposer(outcome.text);
          if (card != null) owner.settleCommand(card);
        } else if (card != null) {
          // Never write over newer typing: the text stays on the card.
          owner.settleCommand(card, text: outcome.text);
        }
      case _ when outcome.keepsDraft:
        // Nothing ran, or it may not have: never resend, keep the line.
        if (composerFree) _setComposer(text);
      case _:
        break;
    }
    return true;
  }

  void _setComposer(String text) {
    _input.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
  }

  Future<void> _toggleDictation() async {
    if (isParkedAutomotive) return;
    if (_listening) {
      await _voice?.stop();
      setState(() => _listening = false);
      return;
    }
    final voice = _voice ??= createVoiceComposerAdapter();
    final ok = await voice.initialize(
      onStatus: (status) {
        if ((status == 'done' || status == 'notListening') && mounted) {
          setState(() => _listening = false);
        }
      },
      onError: (message) {
        if (!mounted) return;
        setState(() => _listening = false);
        ngToast(context, ngL.ng_dictation_stopped(message));
      },
    );
    if (!ok) {
      if (mounted) ngToast(context, ngL.ng_speech_recognition_isn_t_available);
      return;
    }
    _beforeDictation = _input.text.trim();
    setState(() => _listening = true);
    await voice.listen(
      onResult: ({required transcript, required isFinal}) {
        final joined = [
          if (_beforeDictation.isNotEmpty) _beforeDictation,
          transcript,
        ].join(' ');
        _input.value = TextEditingValue(
          text: joined,
          selection: TextSelection.collapsed(offset: joined.length),
        );
        if (isFinal && mounted) setState(() => _listening = false);
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = NgColors.of(context);
    final scope = NgScope.of(context);
    final gateway = scope.gateway;
    final bots = widget.bots;
    return ListenableBuilder(
      listenable: bots == null ? gateway : Listenable.merge([gateway, bots]),
      builder: (context, _) {
        final state = gateway.state;
        final storedIdentity = chat.identity;
        final profileName =
            storedIdentity?.profileName ??
            chat.sessionProfile ??
            gateway.profile ??
            'default';
        final canonicalBot = bots?.botForCanonical(profileName, chat.storedId);
        // A profile can own ordinary sessions beside its canonical Bot Chat.
        // Only that canonical chat gets the bot's header and picture. A bot
        // chat without a stored session yet still follows its roster entry.
        final liveBot =
            canonicalBot ??
            (storedIdentity?.isBot == true
                ? bots?.botNamed(profileName)
                : null);
        final isBot = storedIdentity?.isBot == true || canonicalBot != null;
        final botName = isBot
            ? (liveBot?.title.trim().isNotEmpty == true
                  ? liveBot!.title.trim()
                  : (storedIdentity?.botName?.trim() ?? ''))
            : '';
        final botDescription = isBot
            ? (liveBot?.description.trim().isNotEmpty == true
                  ? liveBot!.description.trim()
                  : (storedIdentity?.botDescription?.trim() ?? ''))
            : '';
        final avatarBytes = isBot
            ? (liveBot != null
                  ? bots?.avatarBytes(liveBot.name)
                  : storedIdentity?.avatarBytes)
            : null;
        final headerTitle = isBot
            ? botName
            : ngProfileDisplayName(scope, profileName);
        final headerSubtitle = isBot
            ? (botDescription.isEmpty ? ngL.ng_ready : botDescription)
            : (chat.title.isEmpty ? ngL.ng_new_chat : chat.title);
        WidgetsBinding.instance.addPostFrameCallback((_) => _syncBottomInset());
        return Scaffold(
          backgroundColor: c.background,
          appBar: AppBar(
            backgroundColor: c.background,
            surfaceTintColor: Colors.transparent,
            leading: widget.onOpenSidebar == null
                ? null
                : ListenableBuilder(
                    listenable: widget.sessions == null
                        ? const _NoListenable()
                        : Listenable.merge([widget.sessions, gateway]),
                    builder: (context, _) {
                      final unread = widget.sessions?.unreadCount ?? 0;
                      final dot = switch (widget.sessions?.topAttention) {
                        NgChatAttention.waiting => c.warning,
                        NgChatAttention.finished => c.success,
                        _ => c.accent,
                      };
                      return IconButton(
                        key: const ValueKey('ng-sidebar-button'),
                        tooltip: unread > 0
                            ? ngL.ng_chats_unread(unread)
                            : ngL.ng_chats,
                        icon: Badge(
                          isLabelVisible: unread > 0,
                          smallSize: 8,
                          backgroundColor: dot,
                          child: const Icon(Icons.menu),
                        ),
                        onPressed: widget.onOpenSidebar,
                      );
                    },
                  ),
            titleSpacing: widget.onOpenSidebar == null ? 16 : 0,
            title: GestureDetector(
              onTap: chat.isNew || isBot ? null : _rename,
              child: Row(
                children: [
                  if (isBot) ...[
                    NgAvatar(name: botName, bytes: avatarBytes, size: 36),
                    const SizedBox(width: 10),
                  ],
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          headerTitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: NgType.heading.copyWith(color: c.text),
                        ),
                        Text(
                          headerSubtitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: NgType.caption.copyWith(
                            color: state.isConnected ? c.text3 : c.warning,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            actions: [
              if (chat.usage != null)
                IconButton(
                  tooltip: ngL.ng_usage,
                  icon: const Icon(Icons.data_usage),
                  onPressed: _showUsage,
                ),
              if (widget.onOpenDestinations != null)
                IconButton(
                  key: const Key('ng-destinations-button-chat'),
                  tooltip: ngL.ng_destinations,
                  icon: const Icon(Icons.more_horiz),
                  onPressed: widget.onOpenDestinations,
                ),
              if (!chat.isNew && chat.items.isNotEmpty)
                PopupMenuButton<String>(
                  key: const ValueKey('ng-chat-actions-menu'),
                  tooltip: ngL.ng_chat_actions,
                  icon: const Icon(Icons.more_vert),
                  onSelected: (value) {
                    switch (value) {
                      case 'find':
                        unawaited(_findInChat());
                      case 'export':
                        unawaited(_exportChat());
                    }
                  },
                  itemBuilder: (context) => [
                    PopupMenuItem(
                      value: 'find',
                      child: ListTile(
                        contentPadding: EdgeInsets.zero,
                        leading: const Icon(Icons.search),
                        title: Text(ngL.ng_find_in_chat),
                      ),
                    ),
                    PopupMenuItem(
                      value: 'export',
                      child: ListTile(
                        contentPadding: EdgeInsets.zero,
                        leading: const Icon(Icons.ios_share),
                        title: Text(ngL.ng_export_chat),
                      ),
                    ),
                  ],
                ),
              IconButton(
                tooltip: ngL.ng_new_chat,
                icon: const Icon(Icons.edit_square),
                onPressed: widget.onNewChat,
              ),
            ],
          ),
          body: LayoutBuilder(
            builder: (context, constraints) => Listener(
              behavior: HitTestBehavior.translucent,
              onPointerSignal: (event) {
                if (event is PointerScrollEvent) {
                  _scrollFromGutter(event, constraints.maxWidth);
                }
              },
              child: Stack(
                children: [
                  Positioned.fill(
                    child: Column(
                      children: [
                        if (!state.isConnected) _connectionBanner(c, gateway),
                        Expanded(
                          child: ListenableBuilder(
                            listenable: _transcriptTick,
                            builder: (context, _) => Center(
                              child: ConstrainedBox(
                                constraints: const BoxConstraints(
                                  maxWidth: 920,
                                ),
                                child: _transcript(c, _bottomInset),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: 0,
                    child: NotificationListener<SizeChangedLayoutNotification>(
                      onNotification: (_) {
                        WidgetsBinding.instance.addPostFrameCallback(
                          (_) => _syncBottomInset(),
                        );
                        return true;
                      },
                      child: SizeChangedLayoutNotifier(
                        child: Center(
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 920),
                            child: Column(
                              key: _bottomPanelKey,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                NgSessionDock(chat: chat),
                                if (chat.error != null) _errorBar(c),
                                if (chat.queued.isNotEmpty) _queue(c),
                                if (chat.liveProcesses.isNotEmpty)
                                  NgProcessBadge(chat: chat),
                                if (chat.request != null)
                                  _InputPanel(
                                    chat: chat,
                                    request: chat.request!,
                                  )
                                else
                                  NgSlashCommandInfo(
                                    chat: chat,
                                    controller: _input,
                                    focusNode: _focus,
                                    catalog: _slashCatalog,
                                    // Commands run here now, so the card no longer
                                    // says they are sent as a message.
                                    showsSentAsMessageNote: false,
                                    suppressed: _suggestionsOpen,
                                    child: NgSlashSuggestions(
                                      chat: chat,
                                      controller: _input,
                                      focusNode: _focus,
                                      catalog: _slashCatalog,
                                      onOpenChanged: (open) {
                                        if (mounted) {
                                          setState(
                                            () => _suggestionsOpen = open,
                                          );
                                        }
                                      },
                                      child: _composer(c, state),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                  Positioned.fill(
                    child: NgChatPetOverlay(
                      chat: chat,
                      pets: gateway.pets(scope.prefs),
                      bottomInset: _bottomInset,
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Future<void> _rename() async {
    final title = await ngPromptText(
      context,
      title: ngL.ng_rename_chat,
      initial: chat.title,
    );
    if (title == null || title.trim().isEmpty) return;
    try {
      await chat.rename(title);
    } catch (e) {
      if (mounted) ngToast(context, ngL.ng_couldn_t_rename(e));
    }
  }

  Future<void> _editUserMessage(NgUserItem item) async {
    final text = await ngPromptText(
      context,
      title: ngL.ng_edit_and_resend,
      initial: item.text,
      maxLines: 8,
    );
    if (!mounted || text == null || text.trim().isEmpty) return;
    if (chat.running) {
      ngToast(context, ngL.ng_hermes_is_still_working);
      return;
    }
    try {
      await chat.rewindToUserMessage(item);
      if (!mounted) return;
      await chat.send(text.trim());
    } catch (e) {
      if (mounted) ngToast(context, _chatActionError(e));
    }
  }

  Future<void> _branchFrom(NgItem item) async {
    if (chat.running) {
      ngToast(context, ngL.ng_hermes_is_still_working);
      return;
    }
    try {
      await chat.branchFromItem(item);
      if (mounted) ngToast(context, ngL.ng_branch_created_in_hermes_history);
    } catch (e) {
      if (mounted) ngToast(context, _chatActionError(e));
    }
  }

  String _chatActionError(Object error) {
    final message = error is StateError ? error.message : error.toString();
    return message.replaceFirst(RegExp(r'^Bad state: '), '');
  }

  Future<void> _copyMessage(String text) async {
    await Clipboard.setData(ClipboardData(text: text));
    if (mounted) ngToast(context, ngL.ng_copied);
  }

  Future<void> _showMessageActions(NgItem item) async {
    final c = NgColors.of(context);
    final text = switch (item) {
      NgUserItem() => item.text,
      NgAssistantItem() => item.text,
      _ => '',
    };
    final canBranch =
        !chat.running &&
        switch (item) {
          NgUserItem() => item.storedRowId != null,
          NgAssistantItem() => item.storedRowId != null,
          _ => false,
        };
    final choice = await showNgSheet<String>(
      context,
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (text.isNotEmpty)
              ListTile(
                leading: const Icon(Icons.copy_rounded),
                title: Text(ngL.ng_copy),
                onTap: () => Navigator.pop(sheetContext, 'copy'),
              ),
            if (item is NgUserItem && item.storedRowId != null && !chat.running)
              ListTile(
                leading: const Icon(Icons.edit_outlined),
                title: Text(ngL.ng_edit_and_resend),
                enabled: !chat.running,
                onTap: () => Navigator.pop(sheetContext, 'edit'),
              ),
            if (canBranch)
              ListTile(
                leading: const Icon(Icons.call_split),
                title: Text(ngL.ng_branch_from_here),
                onTap: () => Navigator.pop(sheetContext, 'branch'),
              ),
            ListTile(
              leading: Icon(Icons.close, color: c.text3),
              title: Text(ngL.cancel),
              onTap: () => Navigator.pop(sheetContext),
            ),
          ],
        ),
      ),
    );
    if (!mounted || choice == null) return;
    switch (choice) {
      case 'copy':
        await _copyMessage(text);
      case 'edit':
        if (item is NgUserItem) await _editUserMessage(item);
      case 'branch':
        await _branchFrom(item);
    }
  }

  Future<void> _scrollToItem(NgItem target) async {
    final list = chat.items;
    final index = list.indexOf(target);
    if (index < 0 || !_scroll.hasClients) return;
    final position = _scroll.position;
    final fraction = list.length <= 1
        ? 0.0
        : (list.length - 1 - index) / (list.length - 1);
    await _scroll.animateTo(
      (position.maxScrollExtent * fraction).clamp(
        position.minScrollExtent,
        position.maxScrollExtent,
      ),
      duration: const Duration(milliseconds: 280),
      curve: Curves.easeOutCubic,
    );
  }

  Future<void> _findInChat() async {
    final items = List<NgItem>.of(chat.items);
    await showNgSheet<void>(
      context,
      builder: (sheetContext) {
        var query = '';
        return StatefulBuilder(
          builder: (context, setSheetState) {
            final needle = query.trim().toLowerCase();
            final matches = <({NgItem item, String snippet})>[];
            if (needle.isNotEmpty) {
              for (final item in items) {
                final text = switch (item) {
                  NgUserItem() => item.text,
                  NgAssistantItem() => item.text,
                  NgSystemItem() => item.body,
                  NgCommandItem() => item.output,
                  NgNoticeItem() => item.text,
                  _ => '',
                };
                final hit = text.toLowerCase().indexOf(needle);
                if (hit < 0) continue;
                final start = hit > 36 ? hit - 36 : 0;
                final end = hit + needle.length + 64 < text.length
                    ? hit + needle.length + 64
                    : text.length;
                final snippet = text
                    .substring(start, end)
                    .replaceAll(RegExp(r'\s+'), ' ')
                    .trim();
                matches.add((item: item, snippet: snippet));
              }
            }
            return SafeArea(
              child: SizedBox(
                height: 420,
                child: Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(20, 4, 20, 10),
                      child: TextField(
                        autofocus: true,
                        decoration: InputDecoration(
                          hintText: ngL.ng_find_in_chat,
                          prefixIcon: const Icon(Icons.search),
                        ),
                        onChanged: (value) =>
                            setSheetState(() => query = value),
                      ),
                    ),
                    Expanded(
                      child: needle.isEmpty
                          ? const SizedBox.shrink()
                          : matches.isEmpty
                          ? Center(
                              child: Text(
                                ngL.ng_no_matches,
                                style: NgType.bodySmall.copyWith(
                                  color: NgColors.of(context).text3,
                                ),
                              ),
                            )
                          : ListView.builder(
                              itemCount: matches.length,
                              itemBuilder: (context, index) {
                                final match = matches[index];
                                return ListTile(
                                  title: Text(
                                    match.snippet,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: NgType.bodySmall.copyWith(
                                      color: NgColors.of(context).text2,
                                    ),
                                  ),
                                  onTap: () {
                                    Navigator.pop(sheetContext);
                                    _scrollToItem(match.item);
                                  },
                                );
                              },
                            ),
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }

  Future<void> _exportChat() async {
    final buffer = StringBuffer()
      ..writeln('# ${chat.title.trim().isEmpty ? ngL.ng_new_chat : chat.title}')
      ..writeln()
      ..writeln('_${ngL.ng_exported_from_ares}_')
      ..writeln();
    for (final item in chat.items) {
      final text = switch (item) {
        NgUserItem() => item.text,
        NgAssistantItem() => item.text,
        NgSystemItem() => item.body,
        NgCommandItem() => '\$${item.command}\n\n```\n${item.output}\n```',
        NgNoticeItem() => item.text,
        _ => '',
      };
      if (text.trim().isEmpty) continue;
      final speaker = switch (item) {
        NgUserItem() => ngL.ng_you,
        NgAssistantItem() => ngL.ng_hermes,
        _ => ngL.ng_system_message,
      };
      buffer
        ..writeln('## $speaker')
        ..writeln()
        ..writeln(text.trim())
        ..writeln();
    }
    final stamp = DateTime.now()
        .toIso8601String()
        .replaceAll(':', '-')
        .split('.')
        .first;
    final safeTitle = (chat.title.trim().isEmpty ? 'chat' : chat.title)
        .replaceAll(RegExp(r'[^A-Za-z0-9._-]+'), '-')
        .replaceAll(RegExp(r'^-+|-+$'), '');
    try {
      final dir = await getTemporaryDirectory();
      final file = File(
        '${dir.path}/ares-chat-${safeTitle.isEmpty ? 'chat' : safeTitle}-$stamp.md',
      );
      await file.writeAsString(buffer.toString(), flush: true);
      await SharePlus.instance.share(
        ShareParams(
          subject: chat.title,
          files: <XFile>[XFile(file.path, mimeType: 'text/markdown')],
        ),
      );
    } catch (e) {
      if (mounted) ngToast(context, ngL.ng_export_failed(e.toString()));
    }
  }

  void _showUsage() {
    final u = chat.usage!;
    final c = NgColors.of(context);
    Widget row(String k, String v) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        children: [
          Expanded(
            child: Text(k, style: NgType.label.copyWith(color: c.text2)),
          ),
          Text(v, style: NgType.label.copyWith(color: c.text)),
        ],
      ),
    );
    showNgSheet<void>(
      context,
      builder: (_) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                ngL.ng_this_chat,
                style: NgType.title.copyWith(color: c.text),
              ),
              const SizedBox(height: 12),
              row(ngL.ng_input_tokens, ngCompactNumber(u.input)),
              row(ngL.ng_output_tokens, ngCompactNumber(u.output)),
              if (u.reasoning > 0)
                row(ngL.ng_reasoning_tokens, ngCompactNumber(u.reasoning)),
              if (u.cacheRead > 0)
                row(ngL.ng_cache_reads, ngCompactNumber(u.cacheRead)),
              if (u.calls > 0) row(ngL.ng_api_calls, '${u.calls}'),
              if (u.cost != null)
                row(ngL.ng_cost, '\$${u.cost!.toStringAsFixed(4)}'),
              if (u.contextUsed != null &&
                  u.contextMax != null &&
                  u.contextMax! > 0) ...[
                row(
                  ngL.ng_context,
                  '${ngCompactNumber(u.contextUsed!)} / '
                  '${ngCompactNumber(u.contextMax!)}',
                ),
                const SizedBox(height: 6),
                LinearProgressIndicator(
                  value: (u.contextUsed! / u.contextMax!).clamp(0, 1),
                  borderRadius: BorderRadius.circular(4),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _connectionBanner(NgColors c, NextGenGateway gateway) {
    final state = gateway.state;
    final expired = state.phase == NgConnectionPhase.sessionExpired;
    final failed = state.phase == NgConnectionPhase.failed;
    return Container(
      width: double.infinity,
      color: (expired || failed ? c.dangerSoft : c.warningSoft),
      padding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
      child: Row(
        children: [
          Expanded(
            child: Text(
              expired
                  ? ngL.ng_your_sign_in_expired
                  : state.reason == null
                  ? state.label
                  : '${state.label} ${state.reason}',
              style: NgType.bodySmall.copyWith(color: c.text),
            ),
          ),
          if (expired)
            TextButton(
              onPressed: NgScope.of(context).signInAgain,
              child: Text(ngL.ng_sign_in_2),
            )
          else
            TextButton(onPressed: gateway.retry, child: Text(ngL.ng_retry)),
        ],
      ),
    );
  }

  Widget _errorBar(NgColors c) => Padding(
    padding: const EdgeInsets.fromLTRB(12, 0, 12, 6),
    child: NgGlassPane(
      borderRadius: BorderRadius.circular(NgRadii.md),
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.fromLTRB(14, 8, 4, 8),
        decoration: BoxDecoration(
          color: c.dangerSoft,
          borderRadius: BorderRadius.circular(NgRadii.md),
        ),
        child: Row(
          children: [
            Expanded(
              child: Text(
                chat.error!,
                style: NgType.bodySmall.copyWith(color: c.text),
              ),
            ),
            if (chat.resumeError != null)
              TextButton(
                onPressed: () => unawaited(chat.retryResume()),
                child: Text(ngL.ng_retry),
              ),
            IconButton(
              icon: const Icon(Icons.close, size: 18),
              onPressed: () => setState(() => chat.error = null),
            ),
          ],
        ),
      ),
    ),
  );

  Widget _queue(NgColors c) => Padding(
    padding: const EdgeInsets.fromLTRB(12, 0, 12, 6),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final q in chat.queued)
          Padding(
            padding: const EdgeInsets.only(bottom: 4),
            child: NgGlassPane(
              borderRadius: BorderRadius.circular(NgRadii.md),
              child: Container(
                padding: const EdgeInsets.fromLTRB(12, 6, 4, 6),
                decoration: BoxDecoration(
                  color: c.surface2,
                  borderRadius: BorderRadius.circular(NgRadii.md),
                ),
                child: Row(
                  children: [
                    Icon(Icons.schedule_send, size: 16, color: c.text3),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        q.display ?? q.text,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: NgType.bodySmall.copyWith(color: c.text2),
                      ),
                    ),
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      icon: const Icon(Icons.close, size: 16),
                      onPressed: () => chat.unqueue(q),
                    ),
                  ],
                ),
              ),
            ),
          ),
      ],
    ),
  );

  Widget _transcript(NgColors c, double bottomInset) {
    if (chat.loadingHistory && chat.items.isEmpty) {
      return ListView(
        physics: const NeverScrollableScrollPhysics(),
        padding: EdgeInsets.fromLTRB(18, 28, 18, 18 + bottomInset),
        children: const [
          NgSkeleton(width: 118, height: 12),
          SizedBox(height: 14),
          NgSkeleton(height: 62, radius: NgRadii.md),
          SizedBox(height: 20),
          Align(
            alignment: Alignment.centerRight,
            child: NgSkeleton(width: 188, height: 44, radius: NgRadii.md),
          ),
          SizedBox(height: 20),
          NgSkeleton(width: 92, height: 12),
          SizedBox(height: 12),
          NgSkeleton(height: 78, radius: NgRadii.md),
        ],
      );
    }
    if (chat.items.isEmpty) {
      final error = chat.historyError;
      return Padding(
        padding: EdgeInsets.only(bottom: bottomInset),
        child: NgGlow(
          child: NgEmpty(
            icon: error == null ? Icons.auto_awesome : Icons.cloud_off_outlined,
            title: error ?? ngL.ng_what_should_we_work_on,
            titleWidget: chat.canPickProject && error == null
                ? NgProjectGreeting(chat: chat)
                : null,
            body: error == null
                ? ngL.ng_ask_hermes_anything_it_can_run
                : ngL.check_the_connection_and_try_again,
            action: error == null
                ? null
                : FilledButton.icon(
                    onPressed: chat.loadingHistory
                        ? null
                        : () => unawaited(chat.retryHistory()),
                    icon: const Icon(Icons.refresh, size: 18),
                    label: Text(ngL.retry),
                  ),
          ),
        ),
      );
    }
    final items = chat.items;
    final lastUserIndex = items.lastIndexWhere((i) => i is NgUserItem);
    // Keeping the status slot always present means ending a turn swaps it for
    // an empty box instead of shifting every keyed row's index by one. That
    // remap ran while the transcript was still laid out and could fail a build
    // with an out-of-range item index, blanking the whole chat.
    const lead = 1;
    final older = chat.hasOlder || chat.loadingOlder ? 1 : 0;
    final count = items.length + lead + older;
    // Stable keys let rows keep their state (open tool rows, thinking) and
    // their place when a reply grows or an earlier page arrives.
    final indexOf = <Object, int>{
      for (var i = 0; i < items.length; i++)
        ValueKey(items[i].key): items.length - 1 - i + lead,
    };
    return ListView.builder(
      key: const ValueKey('ng-transcript'),
      controller: _scroll,
      reverse: true,
      padding: EdgeInsets.fromLTRB(14, 12, 14, 12 + bottomInset),
      itemCount: count,
      findChildIndexCallback: (key) {
        final index = indexOf[key];
        if (index == null || index < 0 || index >= count) return null;
        return index;
      },
      itemBuilder: (context, index) {
        if (index == 0) {
          return chat.running ? _statusLine(c) : const SizedBox.shrink();
        }
        if (older == 1 && index == items.length + lead) {
          return _olderRow();
        }
        final i = items.length - 1 - (index - lead);
        if (i < 0 || i >= items.length) return const SizedBox.shrink();
        final item = items[i];
        return KeyedSubtree(
          key: ValueKey(item.key),
          child: _cachedRow(c, item, i, lastUserIndex),
        );
      },
    );
  }

  /// The top of the reversed transcript: an explicit page-back control, so a
  /// short first page that cannot scroll still reaches older messages.
  Widget _olderRow() {
    if (chat.loadingOlder) {
      return const Padding(
        key: ValueKey('ng-loading-older'),
        padding: EdgeInsets.symmetric(vertical: 16),
        child: Center(
          child: SizedBox(
            width: 18,
            height: 18,
            child: NgSpinner(strokeWidth: 2),
          ),
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Center(
        child: TextButton.icon(
          key: const ValueKey('ng-load-older'),
          onPressed: () => unawaited(chat.loadOlder()),
          icon: const Icon(Icons.expand_less, size: 18),
          label: Text(ngL.load_more),
        ),
      ),
    );
  }

  Widget _row(NgColors c, NgItem item, int i, int lastUserIndex) {
    final items = chat.items;
    return switch (item) {
      NgUserItem() => _UserBubble(
        item: item,
        onRetry: i == lastUserIndex && !chat.running ? chat.retryLast : null,
        onActions: () => _showMessageActions(item),
        onEdit: item.storedRowId != null && !chat.running
            ? () => _editUserMessage(item)
            : null,
        onBranch: item.storedRowId != null && !chat.running
            ? () => _branchFrom(item)
            : null,
      ),
      NgAssistantItem() => _AssistantBlock(
        item: item,
        files: _filesClient,
        filesIdentity: (NgScope.of(context).connection.id, chat.storedId),
        last: i == items.length - 1,
        onRetry: i == items.length - 1 && !chat.running ? chat.retryLast : null,
        onBranch: item.storedRowId != null && !chat.running
            ? () => _branchFrom(item)
            : null,
        readAloud: _readAloud,
      ),
      NgSystemItem() => _SystemCard(item: item),
      NgReviewItem() => _ReviewRow(item: item),
      NgCommandItem() => _CommandCard(item: item),
      NgNoticeItem() => Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Text(
          item.time == null
              ? item.text
              : '${item.text} · ${ngStamp(context, item.time!)}',
          textAlign: TextAlign.center,
          style: NgType.caption.copyWith(
            color: item.error ? c.danger : c.text3,
          ),
        ),
      ),
    };
  }

  /// Reuses the row widget while [item] and everything the row shows are
  /// unchanged. Streaming appends text and flips tool flags, so lengths and
  /// identities detect changes without hashing a growing reply every tick.
  Widget _cachedRow(NgColors c, NgItem item, int i, int lastUserIndex) {
    final look = Object.hash(c, ngL, chat.storedId, chat.gateway.connection.id);
    if (look != _rowLook) {
      _rowLook = look;
      _rowCache.clear();
      _rowSignatures.clear();
    }
    final signature = _rowSignature(item, i, lastUserIndex);
    final cached = _rowCache[item.key];
    if (cached != null && _rowSignatures[item.key] == signature) {
      return cached;
    }
    final row = _row(c, item, i, lastUserIndex);
    _rowCache[item.key] = row;
    _rowSignatures[item.key] = signature;
    if (_rowCache.length > chat.items.length + 16) {
      final live = {for (final item in chat.items) item.key};
      _rowCache.removeWhere((key, _) => !live.contains(key));
      _rowSignatures.removeWhere((key, _) => !live.contains(key));
    }
    return row;
  }

  Object _rowSignature(NgItem item, int i, int lastUserIndex) {
    final running = chat.running;
    final last = i == chat.items.length - 1;
    if (item is NgUserItem) {
      return Object.hash(
        item.text,
        item.pending,
        item.failure,
        item.steered,
        item.attachments.length,
        item.files.length,
        item.storedRowId,
        i == lastUserIndex && !running,
        item.time,
      );
    }
    if (item is NgAssistantItem) {
      return Object.hashAll([
        item.open,
        item.time,
        item.inputTokens,
        item.outputTokens,
        item.text.length,
        item.reasoning.length,
        item.storedRowId,
        last,
        last && !running,
        _readAloud.isReading(item.key),
        chat.storedId,
        for (final part in item.parts) ...[
          part.kind,
          part.text.length,
          if (part.tool != null) _toolSignature(part.tool!),
        ],
        for (final tool in item.tools) _toolSignature(tool),
      ]);
    }
    if (item is NgSystemItem) {
      return Object.hash(
        item.kind,
        item.body,
        item.summary,
        item.hasIssues,
        item.expanded,
        item.time,
      );
    }
    if (item is NgReviewItem) {
      return Object.hash(item.label, item.detail, item.time);
    }
    if (item is NgCommandItem) {
      return Object.hash(
        item.command,
        item.output,
        item.running,
        item.failed,
        item.expanded,
        item.time,
      );
    }
    if (item is NgNoticeItem) {
      return Object.hash(item.text, item.error, item.time);
    }
    return Object.hash(item.key, i);
  }

  Widget _statusLine(NgColors c) {
    final frame = chat.thinkingFrame ?? chat.status;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Row(
        children: [
          NgRunningIndicator(size: 14, color: c.accent),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              frame == null || frame.isEmpty
                  ? ngL.ng_working
                  : ngL.ng_working_2(frame),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: NgType.bodySmall.copyWith(color: c.text3),
            ),
          ),
        ],
      ),
    );
  }

  Widget _readOnlyComposer(NgColors c) {
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 4, 12, 10),
        child: NgGlassPane(
          borderRadius: BorderRadius.circular(NgRadii.xl),
          child: Container(
            decoration: BoxDecoration(
              color: c.glass ? null : c.input,
              gradient: c.glass
                  ? LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [c.glassTop, c.glassBottom],
                    )
                  : null,
              borderRadius: BorderRadius.circular(NgRadii.xl),
              border: Border.all(color: c.glass ? c.strokeStrong : c.stroke),
            ),
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
            child: Row(
              children: [
                Icon(Icons.lock_outline, size: 18, color: c.text3),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    ngL.ng_read_only_kanban,
                    style: NgType.body.copyWith(color: c.text2),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _composer(NgColors c, NgConnectionState state) {
    if (chat.readOnly) return _readOnlyComposer(c);
    final hasText = _input.text.trim().isNotEmpty;
    final canSend = hasText || (_drafts.isNotEmpty && !chat.running);
    final modelLabel = [
      chat.model == null ? ngL.ng_default_model : _shortModel(chat.model!),
      if (chat.reasoningEffort != null && chat.reasoningEffort!.isNotEmpty)
        ngEffortLabel(chat.reasoningEffort),
    ].join(' · ');
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 4, 12, 10),
        child: OsFileDropTarget(
          onFiles: _acceptOsFiles,
          child: NgGlassPane(
            borderRadius: BorderRadius.circular(NgRadii.xl),
            child: Container(
              decoration: BoxDecoration(
                color: c.glass ? null : c.input,
                gradient: c.glass
                    ? LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [c.glassTop, c.glassBottom],
                      )
                    : null,
                borderRadius: BorderRadius.circular(NgRadii.xl),
                border: Border.all(color: c.glass ? c.strokeStrong : c.stroke),
              ),
              padding: const EdgeInsets.fromLTRB(6, 4, 6, 6),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (_drafts.isNotEmpty || _preparing)
                    SizedBox(
                      height: 44,
                      child: ListView(
                        scrollDirection: Axis.horizontal,
                        padding: const EdgeInsets.fromLTRB(6, 6, 6, 0),
                        children: [
                          for (final d in _drafts)
                            Padding(
                              padding: const EdgeInsets.only(right: 6),
                              child: InputChip(
                                avatar: Icon(
                                  d.kind == AttachmentDraftKind.image
                                      ? Icons.image_outlined
                                      : Icons.insert_drive_file_outlined,
                                  size: 16,
                                ),
                                label: ConstrainedBox(
                                  constraints: const BoxConstraints(
                                    maxWidth: 160,
                                  ),
                                  child: Text(
                                    d.name,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                                onDeleted: () => _removeDraft(d),
                              ),
                            ),
                          if (_preparing)
                            const Padding(
                              padding: EdgeInsets.all(10),
                              child: SizedBox(
                                width: 18,
                                height: 18,
                                child: NgSpinner(
                                  strokeWidth: 2,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ClipboardAttachmentPaste(
                    owner: widget.chat,
                    onAttachment: _acceptClipboardAttachment,
                    child: TextField(
                      key: const ValueKey('ng-composer-field'),
                      controller: _input,
                      focusNode: _focus,
                      contextMenuBuilder:
                          ClipboardAttachmentPaste.contextMenuBuilder,
                      contentInsertionConfiguration: composerImageInsertion(
                        _acceptImageBytes,
                      ),
                      onTap: () {
                        // Android can hide the keyboard with Back while this node
                        // retains focus. Explicitly show it on every composer tap.
                        _focus.requestFocus();
                        unawaited(
                          SystemChannels.textInput.invokeMethod<void>(
                            'TextInput.show',
                          ),
                        );
                      },
                      minLines: 1,
                      maxLines: 8,
                      textCapitalization: TextCapitalization.sentences,
                      style: NgType.body.copyWith(color: c.text),
                      decoration: InputDecoration(
                        filled: false,
                        hintText: _listening
                            ? ngL.ng_listening
                            : chat.running
                            ? ngL.ng_steer_or_queue_a_message
                            : ngL.ng_message_hermes,
                        hintStyle: NgType.body.copyWith(color: c.textMuted),
                        border: InputBorder.none,
                        enabledBorder: InputBorder.none,
                        focusedBorder: InputBorder.none,
                        disabledBorder: InputBorder.none,
                        errorBorder: InputBorder.none,
                        focusedErrorBorder: InputBorder.none,
                        contentPadding: const EdgeInsets.fromLTRB(
                          12,
                          12,
                          12,
                          6,
                        ),
                      ),
                    ),
                  ),
                  Row(
                    children: [
                      IconButton(
                        tooltip: ngL.ng_attach,
                        icon: Icon(Icons.add_circle_outline, color: c.text2),
                        onPressed: _preparing ? null : _attach,
                      ),
                      // Expanded + Spacer split the free width evenly, so the
                      // pill keeps its half-width cap while the row is always
                      // filled and mic/send end flush right. A loose Flexible
                      // left its unused share after the send button instead,
                      // which on wide desktop windows put both buttons mid-row.
                      Expanded(
                        child: Align(
                          alignment: AlignmentDirectional.centerStart,
                          child: NgPill(
                            key: const ValueKey('ng-model-picker'),
                            modelLabel,
                            icon: Icons.auto_awesome,
                            onTap: () => showNgModelSheet(context, chat),
                          ),
                        ),
                      ),
                      const Spacer(),
                      if (!isParkedAutomotive)
                        IconButton(
                          tooltip: _listening
                              ? ngL.ng_stop_dictation
                              : ngL.ng_dictate,
                          icon: Icon(
                            _listening ? Icons.mic : Icons.mic_none,
                            color: _listening ? c.accent : c.text2,
                          ),
                          onPressed: _toggleDictation,
                        ),
                      if (chat.running && !hasText)
                        IconButton.filled(
                          tooltip: ngL.ng_stop,
                          style: IconButton.styleFrom(
                            backgroundColor: c.inverse,
                            foregroundColor: c.onInverse,
                          ),
                          icon: const Icon(Icons.stop_rounded),
                          onPressed: chat.stop,
                        )
                      else
                        IconButton.filled(
                          tooltip: ngL.ng_send,
                          style: IconButton.styleFrom(
                            backgroundColor: c.accent,
                            foregroundColor: c.onAccent,
                            disabledBackgroundColor: c.surface3,
                          ),
                          icon: const Icon(Icons.arrow_upward_rounded),
                          onPressed: canSend ? _send : null,
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  static String _shortModel(String model) {
    final slash = model.lastIndexOf('/');
    return slash >= 0 ? model.substring(slash + 1) : model;
  }
}

/// A landed self-improvement review: Desktop's legendary memory row. The
/// label gets a gold→purple sweep when it lands, the brain glyph glows purple,
/// and the saved detail sits beside it.
class _ReviewRow extends StatefulWidget {
  const _ReviewRow({required this.item});

  final NgReviewItem item;

  @override
  State<_ReviewRow> createState() => _ReviewRowState();
}

class _ReviewRowState extends State<_ReviewRow>
    with SingleTickerProviderStateMixin {
  late final AnimationController _shine = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 3400),
  );

  /// A review row stays in the transcript for the life of the chat, so a
  /// looping shine would rebuild and repaint it on every frame forever (a
  /// steady ~30% of a core on desktop). Sweep once when the row lands, then
  /// rest on the static gradient.
  bool _shone = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      _shine.stop();
      _shine.value = 0.5;
      return;
    }
    if (_shone) return;
    _shone = true;
    _shine.addStatusListener(_settle);
    _shine.forward();
  }

  /// Ease the sweep back to the gradient's resting position once it is done,
  /// so the label settles on its gold look instead of stopping mid-shift.
  void _settle(AnimationStatus status) {
    if (status == AnimationStatus.completed && mounted) {
      _shine.animateBack(0, duration: const Duration(milliseconds: 1400));
    }
  }

  @override
  void dispose() {
    _shine.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = NgColors.of(context);
    final item = widget.item;
    final labelStyle = NgType.label.copyWith(
      fontSize: 12.5,
      fontWeight: FontWeight.w600,
      height: 1.25,
      color: c.reviewGold,
    );
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Semantics(
        container: true,
        label: item.detail.isEmpty
            ? item.label
            : '${item.label}: ${item.detail}',
        child: AnimatedBuilder(
          animation: _shine,
          builder: (context, _) {
            final t = Curves.easeInOut.transform(_shine.value);
            final glow = c.reviewGlow.withValues(alpha: 0.32 + 0.4 * t);
            return Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.only(top: 1),
                  child: Icon(
                    Icons.psychology,
                    size: 15,
                    color: c.reviewIcon,
                    shadows: [
                      Shadow(color: glow, blurRadius: 8 + 4 * t),
                      Shadow(color: glow, blurRadius: 3 + 2 * t),
                    ],
                  ),
                ),
                const SizedBox(width: 7),
                Expanded(
                  child: Wrap(
                    spacing: 6,
                    runSpacing: 2,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      ShaderMask(
                        blendMode: BlendMode.srcIn,
                        shaderCallback: (rect) => LinearGradient(
                          begin: Alignment(-1.6 + 1.2 * t, 0),
                          end: Alignment(1.6 + 1.2 * t, 0),
                          colors: [c.reviewGold, c.reviewMid, c.reviewPurple],
                        ).createShader(rect),
                        child: Text(item.label, style: labelStyle),
                      ),
                      if (item.detail.isNotEmpty)
                        Text(
                          item.detail,
                          style: NgType.caption.copyWith(
                            color: c.reviewMeta,
                            height: 1.35,
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

/// A background result or runtime notice, collapsed to one line. Tap to
/// read the whole message; long-press copies it.
class _SystemCard extends StatefulWidget {
  const _SystemCard({required this.item});

  final NgSystemItem item;

  @override
  State<_SystemCard> createState() => _SystemCardState();
}

class _SystemCardState extends State<_SystemCard> {
  @override
  Widget build(BuildContext context) {
    final c = NgColors.of(context);
    final item = widget.item;
    final (icon, title) = switch (item.kind) {
      NgSystemKind.task => (Icons.task_alt, ngL.ng_background_task_finished),
      NgSystemKind.process => (
        Icons.terminal,
        ngL.ng_background_process_finished,
      ),
      NgSystemKind.note => (Icons.info_outline, ngL.ng_system_message),
      NgSystemKind.summary => (Icons.summarize_outlined, ngL.ng_summary),
      NgSystemKind.memory => (Icons.memory, ngL.ng_memory),
    };
    final tint = item.hasIssues ? c.warning : c.text3;
    final preview = item.preview;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Material(
        color: c.surface2,
        borderRadius: BorderRadius.circular(NgRadii.md),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => setState(() => item.expanded = !item.expanded),
          onLongPress: () {
            Clipboard.setData(ClipboardData(text: item.body));
            ngToast(context, ngL.ng_copied);
          },
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(icon, size: 16, color: tint),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: NgType.label.copyWith(color: c.text2),
                      ),
                    ),
                    if (item.time != null)
                      Padding(
                        padding: const EdgeInsets.only(left: 8),
                        child: Text(
                          ngStamp(context, item.time!),
                          style: NgType.caption.copyWith(color: c.textMuted),
                        ),
                      ),
                    Icon(
                      item.expanded ? Icons.expand_less : Icons.expand_more,
                      size: 18,
                      color: c.text3,
                    ),
                  ],
                ),
                if (!item.expanded && preview.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Padding(
                    padding: const EdgeInsets.only(left: 24, right: 8),
                    child: Text(
                      preview,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: NgType.caption.copyWith(color: c.text3),
                    ),
                  ),
                ],
                if (item.expanded) ...[
                  const SizedBox(height: 8),
                  SelectableText(
                    ngCapShown(item.body),
                    style: NgType.caption.copyWith(
                      color: c.text2,
                      fontFamily: NgType.mono,
                      height: 1.45,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// A `/command` run on the gateway: the command, then its output (or why it
/// failed). Open when it arrives; tap folds it, long-press copies the output.
class _CommandCard extends StatefulWidget {
  const _CommandCard({required this.item});

  final NgCommandItem item;

  @override
  State<_CommandCard> createState() => _CommandCardState();
}

class _CommandCardState extends State<_CommandCard> {
  @override
  Widget build(BuildContext context) {
    final c = NgColors.of(context);
    final item = widget.item;
    final output = item.output;
    final hasOutput = output.isNotEmpty;
    final tint = item.failed ? c.danger : c.text3;
    final bodyStyle = NgType.caption.copyWith(
      color: item.failed ? c.danger : c.text2,
      fontFamily: NgType.mono,
      height: 1.45,
    );
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Semantics(
        container: true,
        label: ngL.ng_slash_command_output,
        child: Material(
          key: const ValueKey('ng-command-card'),
          color: c.surface2,
          borderRadius: BorderRadius.circular(NgRadii.md),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: hasOutput
                ? () => setState(() => item.expanded = !item.expanded)
                : null,
            onLongPress: hasOutput
                ? () {
                    Clipboard.setData(ClipboardData(text: output));
                    ngToast(context, ngL.ng_copied);
                  }
                : null,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(
                        item.failed ? Icons.error_outline : Icons.terminal,
                        size: 16,
                        color: tint,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          item.command,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: NgType.label.copyWith(
                            color: c.text2,
                            fontFamily: NgType.mono,
                          ),
                        ),
                      ),
                      if (item.running)
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 4),
                          child: Semantics(
                            label: ngL.ng_slash_command_running,
                            child: NgRunningIndicator(size: 14, color: c.accent),
                          ),
                        )
                      else
                        Padding(
                          padding: const EdgeInsets.only(left: 8),
                          child: Text(
                            ngStamp(context, item.time),
                            style: NgType.caption.copyWith(color: c.textMuted),
                          ),
                        ),
                      if (hasOutput)
                        Icon(
                          item.expanded ? Icons.expand_less : Icons.expand_more,
                          size: 18,
                          color: c.text3,
                        ),
                    ],
                  ),
                  if (hasOutput && item.expanded) ...[
                    const SizedBox(height: 8),
                    SelectableText(ngCapShown(output), style: bodyStyle),
                  ] else if (hasOutput) ...[
                    const SizedBox(height: 4),
                    Padding(
                      padding: const EdgeInsets.only(left: 24, right: 8),
                      child: Text(
                        output,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: bodyStyle,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _UserBubble extends StatelessWidget {
  const _UserBubble({
    required this.item,
    this.onRetry,
    this.onActions,
    this.onEdit,
    this.onBranch,
  });
  final NgUserItem item;
  final VoidCallback? onRetry;
  final VoidCallback? onActions;
  final VoidCallback? onEdit;
  final VoidCallback? onBranch;

  @override
  Widget build(BuildContext context) {
    final c = NgColors.of(context);
    return Padding(
      padding: const EdgeInsets.only(top: 14, bottom: 4, left: 48),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          if (item.steered)
            Padding(
              padding: const EdgeInsets.only(bottom: 4, right: 4),
              child: Text(
                ngL.ng_steered,
                style: NgType.caption.copyWith(color: c.text3),
              ),
            ),
          if (item.attachments.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Wrap(
                spacing: 6,
                runSpacing: 6,
                alignment: WrapAlignment.end,
                children: [
                  for (final a in item.attachments)
                    _UserAttachmentTile(key: ValueKey(a.id), draft: a),
                ],
              ),
            ),
          if (item.text.isNotEmpty)
            GestureDetector(
              onLongPress: () {
                Clipboard.setData(ClipboardData(text: item.text));
                ngToast(context, ngL.ng_copied);
              },
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 10,
                ),
                decoration: BoxDecoration(
                  color: c.userBubble,
                  borderRadius: BorderRadius.circular(NgRadii.lg),
                  border: c.glass ? Border.all(color: c.stroke) : null,
                ),
                child: SelectableText(
                  ngCapShown(item.text),
                  style: NgType.body.copyWith(
                    color: c.onUserBubble.withValues(
                      alpha: item.pending ? 0.6 : 1,
                    ),
                  ),
                ),
              ),
            ),
          if (item.attachments.isEmpty && item.files.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Wrap(
                spacing: 6,
                runSpacing: 6,
                alignment: WrapAlignment.end,
                children: [
                  for (final f in item.files)
                    NgPill(f, icon: Icons.attach_file),
                ],
              ),
            ),
          if (item.time != null && !item.pending)
            Padding(
              padding: const EdgeInsets.only(top: 2, right: 2),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    ngStamp(context, item.time!),
                    key: const ValueKey('ng-user-time'),
                    style: NgType.caption.copyWith(color: c.textMuted),
                  ),
                  if (onActions != null)
                    PopupMenuButton<String>(
                      key: const ValueKey('ng-user-message-actions'),
                      tooltip: ngL.ng_message_actions,
                      padding: EdgeInsets.zero,
                      iconSize: 16,
                      icon: Icon(Icons.more_horiz, color: c.text3),
                      onSelected: (value) {
                        switch (value) {
                          case 'copy':
                            Clipboard.setData(ClipboardData(text: item.text));
                            ngToast(context, ngL.ng_copied);
                          case 'edit':
                            onEdit?.call();
                          case 'branch':
                            onBranch?.call();
                        }
                      },
                      itemBuilder: (context) => [
                        if (item.text.isNotEmpty)
                          PopupMenuItem(
                            value: 'copy',
                            child: Text(ngL.ng_copy),
                          ),
                        if (onEdit != null)
                          PopupMenuItem(
                            value: 'edit',
                            child: Text(ngL.ng_edit_and_resend),
                          ),
                        if (onBranch != null)
                          PopupMenuItem(
                            value: 'branch',
                            child: Text(ngL.ng_branch_from_here),
                          ),
                      ],
                    ),
                ],
              ),
            ),
          if (item.failure != null)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Flexible(
                    child: Text(
                      ngL.ng_not_sent(item.failure ?? ''),
                      style: NgType.caption.copyWith(color: c.danger),
                    ),
                  ),
                  if (onRetry != null)
                    TextButton(onPressed: onRetry, child: Text(ngL.ng_retry)),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

/// A file the user sent, shown above their message. Tapping opens the same
/// preview the agent's deliveries use; the bytes come from the draft cache.
class _UserAttachmentTile extends StatelessWidget {
  const _UserAttachmentTile({super.key, required this.draft});

  final AttachmentDraft draft;

  bool get _isImage => draft.kind == AttachmentDraftKind.image;
  bool get _uploading => draft.status == AttachmentDraftStatus.uploading;
  bool get _failed => draft.status == AttachmentDraftStatus.failed;

  Future<void> _open(BuildContext context) async {
    if (draft.byteLength > maxAttachmentDownloadBytes) {
      ngToast(context, context.l10n.attachment_preview_too_large);
      return;
    }
    await openMediaFilePreview(
      context: context,
      filesClient: () => _LocalAttachmentSource(draft.cachedPath),
      ref: MediaTagRef(path: draft.cachedPath, suggestedFilename: draft.name),
      sourceIdentity: ('draft', draft.id),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = NgColors.of(context);
    final tile = _isImage ? _image(c) : _file(c);
    return Material(
      color: c.surface2,
      borderRadius: BorderRadius.circular(NgRadii.md),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: _uploading ? null : () => unawaited(_open(context)),
        child: Opacity(opacity: _uploading ? 0.65 : 1, child: tile),
      ),
    );
  }

  Widget _image(NgColors c) => SizedBox(
    width: 148,
    height: 108,
    child: Stack(
      fit: StackFit.expand,
      children: [
        Image.file(
          File(draft.cachedPath),
          fit: BoxFit.cover,
          cacheWidth: 480,
          errorBuilder: (context, _, _) => ColoredBox(
            color: c.well,
            child: Icon(Icons.broken_image_outlined, color: c.text3),
          ),
        ),
        if (_uploading)
          ColoredBox(
            color: c.scrim,
            child: Center(
              child: SizedBox(
                width: 22,
                height: 22,
                child: NgSpinner(
                  strokeWidth: 2,
                  value: draft.uploadProgress,
                  color: c.onScrim,
                ),
              ),
            ),
          ),
        if (_failed)
          ColoredBox(
            color: c.scrim,
            child: Center(child: Icon(Icons.error_outline, color: c.onScrim)),
          ),
      ],
    ),
  );

  Widget _file(NgColors c) => ConstrainedBox(
    constraints: const BoxConstraints(maxWidth: 240),
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            _failed ? Icons.error_outline : Icons.attach_file,
            size: 17,
            color: _failed ? c.danger : c.text3,
          ),
          const SizedBox(width: 8),
          Flexible(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  draft.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: NgType.label.copyWith(color: c.text),
                ),
                if (_uploading)
                  Text(
                    ngL.ng_uploading_percent(
                      ((draft.uploadProgress ?? 0) * 100).round(),
                    ),
                    style: NgType.caption.copyWith(color: c.text3),
                  ),
              ],
            ),
          ),
        ],
      ),
    ),
  );
}

/// Serves a composer draft's local cache file through the remote-file preview
/// contract, so the chat bubble can reuse the full attachment viewer.
class _LocalAttachmentSource implements RemoteFilesDataSource {
  _LocalAttachmentSource(this.path);

  final String path;

  @override
  Future<RemoteFileDownload> download(String path) async {
    final bytes = await File(path).readAsBytes();
    return RemoteFileDownload(
      filename: path.split(Platform.pathSeparator).last,
      bytes: bytes,
    );
  }

  @override
  Future<RemoteDirectory> defaultDirectory() =>
      throw UnimplementedError('local attachment source');

  @override
  Future<List<RemoteFileEntry>> listDirectory(String path) =>
      throw UnimplementedError('local attachment source');

  @override
  Future<RemoteTextPreview> readText(String path) =>
      throw UnimplementedError('local attachment source');
}

/// Splits Markdown into (text, isCode) runs on fenced code blocks, keeping
/// each fence verbatim. An unclosed fence runs to the end, as Markdown does.
@visibleForTesting
List<(String, bool)> ngSplitCodeFences(String text) {
  final out = <(String, bool)>[];
  final buffer = StringBuffer();
  String? fence;
  void flush(bool code) {
    if (buffer.isEmpty) return;
    out.add((buffer.toString(), code));
    buffer.clear();
  }

  final lines = text.split('\n');
  for (var i = 0; i < lines.length; i++) {
    final line = lines[i];
    final eol = i == lines.length - 1 ? '' : '\n';
    final marker = RegExp(r'^\s{0,3}(`{3,}|~{3,})').firstMatch(line)?.group(1);
    if (fence == null && marker != null) {
      flush(false);
      fence = marker;
      buffer.write('$line$eol');
    } else if (fence != null &&
        marker != null &&
        marker[0] == fence[0] &&
        marker.length >= fence.length &&
        line.trim() == marker) {
      buffer.write('$line$eol');
      flush(true);
      fence = null;
    } else {
      buffer.write('$line$eol');
    }
  }
  flush(fence != null);
  return out;
}

/// Extracts the selectable source and optional language from one run produced
/// by [ngSplitCodeFences]. Open fences are supported too, so a reply keeps its
/// copy control while Hermes is still streaming the code.
@visibleForTesting
({String code, String? language}) ngCodeFenceParts(String block) {
  final firstBreak = block.indexOf('\n');
  if (firstBreak < 0) return (code: '', language: null);
  final firstLine = block
      .substring(0, firstBreak)
      .replaceFirst(RegExp(r'\r$'), '');
  final opening = RegExp(r'^\s{0,3}(`{3,}|~{3,})(.*)$').firstMatch(firstLine);
  if (opening == null) return (code: block, language: null);
  final fence = opening.group(1)!;
  final info = opening.group(2)!.trim();
  final language = info.isEmpty ? null : info.split(RegExp(r'\s+')).first;
  final contentStart = firstBreak + 1;

  // A closing fence is the final non-empty line of a split code run. Keep the
  // line break before it in the copied source, matching Classic's renderer.
  var lastLineEnd = block.length;
  if (block.endsWith('\n')) lastLineEnd--;
  if (lastLineEnd > contentStart && block[lastLineEnd - 1] == '\r') {
    lastLineEnd--;
  }
  if (lastLineEnd >= contentStart) {
    final lastLineStart = block.lastIndexOf('\n', lastLineEnd - 1) + 1;
    final lastLine = block.substring(lastLineStart, lastLineEnd);
    final closing = RegExp(
      r'^\s{0,3}(`{3,}|~{3,})',
    ).firstMatch(lastLine)?.group(1);
    if (closing != null &&
        closing[0] == fence[0] &&
        closing.length >= fence.length &&
        lastLine.trim() == closing) {
      return (
        code: block.substring(contentStart, lastLineStart),
        language: language,
      );
    }
  }
  return (code: block.substring(contentStart), language: language);
}

/// Characters of a prompt or system body shown inline; long-press copy
/// still takes the whole text.
const ngShownChars = 20000;

String ngCapShown(String text) => text.length <= ngShownChars
    ? text
    : '${text.substring(0, ngShownChars)}\n…';

/// Splits long Markdown prose at paragraph breaks into chunks of roughly
/// [target] characters, so a long reply lays out and re-parses piecewise.
/// It only breaks before an unindented line, keeping list continuations
/// and indented code with their item. Short text stays whole.
@visibleForTesting
List<String> ngMarkdownChunks(String text, {int target = 1500}) {
  if (text.length <= target * 2) return [text];
  final out = <String>[];
  final parts = text.split('\n\n');
  final buffer = StringBuffer();
  for (final part in parts) {
    final breakable =
        buffer.length >= target &&
        part.isNotEmpty &&
        !part.startsWith(' ') &&
        !part.startsWith('\t');
    if (breakable) {
      out.add(buffer.toString());
      buffer.clear();
    }
    if (buffer.isNotEmpty) buffer.write('\n\n');
    buffer.write(part);
  }
  if (buffer.isNotEmpty) out.add(buffer.toString());
  return out;
}

class _AssistantBlock extends StatefulWidget {
  const _AssistantBlock({
    required this.item,
    required this.last,
    required this.files,
    required this.filesIdentity,
    required this.readAloud,
    this.onRetry,
    this.onBranch,
  });
  final NgAssistantItem item;

  /// Opens a files client for this chat, for `MEDIA:` deliveries.
  final RemoteFilesDataSource Function() files;
  final Object filesIdentity;
  final bool last;
  final VoidCallback? onRetry;
  final VoidCallback? onBranch;

  /// Shared transcript playback: this reply's row shows Stop while it reads.
  final NgReadAloud readAloud;

  @override
  State<_AssistantBlock> createState() => _AssistantBlockState();
}

class _AssistantBlockState extends State<_AssistantBlock> {
  final Set<int> _openThinking = {};
  final Set<int> _openTools = {};
  final Map<int, bool> _openActivity = {};

  /// Rendered content by source text. Returning the same widget lets Flutter
  /// skip it, so typing, the turn timer and streamed tokens re-parse only
  /// the block that changed instead of the whole transcript.
  final Map<String, Widget> _prose = {};
  int? _proseLook;

  /// Whole thought/tool runs by their first part, so appending answer text
  /// does not rebuild every earlier tool row on each streamed token.
  final Map<NgAssistantPart, Widget> _activityCache = {};
  final Map<NgAssistantPart, Object> _activitySignatures = {};

  /// The reply text with the agent's `MEDIA:/path` deliveries as file cards
  /// (download, open, share), like the classic chat. Mid-line refs and
  /// Markdown links to delivered files stay links that open the same card.
  List<Widget> _content(
    NgColors c,
    NgAssistantItem item, {
    String? textOverride,
  }) {
    final isFinal = !item.open;
    // Theme.of can hand back an equal but new ThemeData on each build, so
    // the cache keys on what the style sheet below reads.
    final theme = Theme.of(context);
    final look = Object.hash(
      theme.brightness,
      theme.textTheme.bodyMedium,
      c.text,
      c.accentText,
      c.well,
      c.stroke,
      c.strokeStrong,
    );
    if (look != _proseLook) {
      _prose.clear();
      _proseLook = look;
    }
    final used = <String>{};
    Widget parse(String text) => MarkdownBody(
      data: text,
      // Plain text inside the reply's one SelectionArea so a drag can run
      // across paragraphs and code fences; a SelectableText here would be
      // its own island and confine the selection to a single block.
      selectable: false,
      onTapLink: (_, href, _) {
        if (_openDelivered(href)) return;
        final uri = href == null ? null : Uri.tryParse(href);
        if (uri != null) {
          launchUrl(uri, mode: LaunchMode.externalApplication);
        }
      },
      styleSheet: MarkdownStyleSheet.fromTheme(theme).copyWith(
        p: NgType.body.copyWith(color: c.text),
        listBullet: NgType.body.copyWith(color: c.text),
        h1: NgType.title.copyWith(color: c.text),
        h2: NgType.heading.copyWith(color: c.text, fontSize: 18),
        h3: NgType.heading.copyWith(color: c.text),
        code: NgType.code.copyWith(color: c.text, backgroundColor: c.well),
        codeblockDecoration: BoxDecoration(
          color: c.well,
          borderRadius: BorderRadius.circular(NgRadii.md),
          border: Border.all(color: c.stroke),
        ),
        codeblockPadding: const EdgeInsets.all(12),
        blockquoteDecoration: BoxDecoration(
          border: Border(left: BorderSide(color: c.strokeStrong, width: 3)),
        ),
        a: NgType.body.copyWith(color: c.accentText),
        tableBorder: TableBorder.all(color: c.stroke),
      ),
    );
    Widget cached(String text) {
      used.add(text);
      return _prose.putIfAbsent(text, () => parse(text));
    }

    Widget codeBlock(String text) {
      used.add(text);
      return _prose.putIfAbsent(text, () {
        final fence = ngCodeFenceParts(text);
        return MarkdownCodeBlock(
          code: fence.code,
          language: fence.language,
          selectable: false,
          // A labelled Copy button: one obvious tap on a phone, no need to
          // discover the icon or drag a selection across the fence (#288).
          showCopyLabel: true,
        );
      });
    }

    Widget prose(String text) {
      final chunks = ngMarkdownChunks(text);
      if (chunks.length == 1) return cached(text);
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [for (final chunk in chunks) cached(chunk)],
      );
    }

    Widget card(MediaTagRef ref, Object slot) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: MediaArtifactCard(
        key: ValueKey((widget.filesIdentity, ref.path, slot)),
        ref: ref,
        filesClient: widget.files,
        sourceIdentity: widget.filesIdentity,
      ),
    );

    final text = textOverride ?? item.text;
    final out = <Widget>[];
    final cardPaths = <String>{};
    final seen = <String, int>{};
    for (final (block, code) in ngSplitCodeFences(text)) {
      if (code) {
        // Code is documentation, never a delivery; a fence stays whole and
        // exposes the same copy/wrap controls as Classic.
        out.add(codeBlock(block));
        continue;
      }
      final segments = splitMediaTags(block, isFinal: isFinal);
      if (!segments.any((s) => s.isMedia)) {
        out.add(prose(inlineMediaTagsAsLinks(block, isFinal: isFinal)));
        continue;
      }
      for (final segment in segments) {
        final media = segment.media;
        if (media != null) {
          cardPaths.add(media.path);
          final n = seen.update(media.path, (v) => v + 1, ifAbsent: () => 0);
          out.add(card(media, n));
        } else if (segment.text.trim().isNotEmpty) {
          out.add(
            prose(inlineMediaTagsAsLinks(segment.text, isFinal: isFinal)),
          );
        }
      }
    }
    // Markdown links to host files the agent delivered, once each.
    for (final ref in extractMarkdownFileRefs(text, isFinal: isFinal)) {
      if (cardPaths.add(ref.path)) out.add(card(ref, 'link'));
    }
    _prose.removeWhere((key, _) => !used.contains(key));
    return out;
  }

  /// A tapped link to a delivered file opens its card in a sheet.
  bool _openDelivered(String? href) {
    final path = href == null ? null : deliveredFilePathFromHref(href);
    if (path == null) return false;
    showNgSheet<void>(
      context,
      builder: (_) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: MediaArtifactCard(
            ref: MediaTagRef(path: path),
            filesClient: widget.files,
            sourceIdentity: widget.filesIdentity,
          ),
        ),
      ),
    );
    return true;
  }

  void _toggle(Set<int> set, int index) {
    if (!set.remove(index)) set.add(index);
  }

  Widget _reasoningBody(NgColors c, String text) => Container(
    width: double.infinity,
    decoration: BoxDecoration(
      color: c.well,
      borderRadius: BorderRadius.circular(NgRadii.sm),
    ),
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxHeight: 240),
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(10),
        child: Text(
          text.trim(),
          style: NgType.bodySmall.copyWith(color: c.text3),
        ),
      ),
    ),
  );

  Widget _reasoningRow(
    NgColors c,
    int index,
    NgAssistantPart part, {
    bool active = false,
    bool animate = true,
  }) {
    return _Disclosure(
      icon: Icons.psychology_outlined,
      label: active ? ngL.ng_thinking : ngL.ng_thought,
      animate: animate,
      open: _openThinking.contains(index),
      onTap: () => setState(() => _toggle(_openThinking, index)),
      child: _reasoningBody(c, part.text),
    );
  }

  Widget _toolRowFor(int index, NgAssistantPart part, {bool animate = true}) {
    final tool = part.tool!;
    final busy = tool.running;
    final identity = _toolIdentity(tool.name);
    final subtitle = _toolSubtitle(tool);
    return _Disclosure(
      icon: identity.icon,
      animate: animate,
      label: busy
          ? (subtitle == null || subtitle.isEmpty
                ? identity.label
                : '${identity.label} · $subtitle')
          : ngL.ng_used(identity.label),
      busy: busy,
      open: _openTools.contains(index),
      onTap: () => setState(() => _toggle(_openTools, index)),
      child: _ToolRow(tool: tool),
    );
  }

  /// One foldable box around a run of thoughts and tool calls. The answer
  /// text stays outside it, so folding the work never hides the reply.
  Widget _activityGroup(
    NgColors c,
    NgAssistantItem item,
    int start,
    List<int> indexes,
  ) {
    if (indexes.length == 1) {
      final i = indexes.first;
      final part = item.parts[i];
      if (part.kind == NgPartKind.reasoning) {
        return _reasoningRow(
          c,
          i,
          part,
          active: item.open && i == item.parts.length - 1,
        );
      }
      return _toolRowFor(i, part);
    }
    final tools = [
      for (final i in indexes)
        if (item.parts[i].kind == NgPartKind.tool) item.parts[i].tool!,
    ];
    final running = tools.any((t) => t.running);
    final active = item.open && indexes.last == item.parts.length - 1;
    final open = _openActivity[start] ?? active;
    final label = running || active
        ? ngL.ng_working
        : tools.isEmpty
        ? ngL.ng_thought
        : ngL.ng_used_tools(tools.length);
    return _Disclosure(
      icon: running ? Icons.bolt_outlined : Icons.psychology_outlined,
      label: label,
      busy: running || active,
      open: open,
      onTap: () => setState(() => _openActivity[start] = !open),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final i in indexes)
            item.parts[i].kind == NgPartKind.reasoning
                ? _reasoningRow(c, i, item.parts[i], animate: false)
                : _toolRowFor(i, item.parts[i], animate: false),
        ],
      ),
    );
  }

  /// Reuses a whole thought/tool run while nothing in it changed. The run's
  /// first part is stable across appends, so this survives a reply growing
  /// one token at a time.
  Widget _cachedActivityGroup(
    NgColors c,
    NgAssistantItem item,
    int start,
    List<int> indexes,
  ) {
    final first = item.parts[start];
    final signature = Object.hashAll([
      c,
      ngL,
      start,
      indexes.length,
      item.open,
      indexes.last == item.parts.length - 1,
      _openActivity[start],
      for (final i in indexes) ...[
        item.parts[i].kind,
        item.parts[i].text.length,
        item.parts[i].kind == NgPartKind.reasoning
            ? _openThinking.contains(i)
            : _openTools.contains(i),
        if (item.parts[i].tool != null) _toolSignature(item.parts[i].tool!),
      ],
    ]);
    final cached = _activityCache[first];
    if (cached != null && _activitySignatures[first] == signature) {
      return cached;
    }
    final group = _activityGroup(c, item, start, indexes);
    _activityCache[first] = group;
    _activitySignatures[first] = signature;
    return group;
  }

  /// Thoughts, tool calls and answer chunks in the order the gateway sent
  /// them. Items without ordered parts keep the old grouped layout.
  List<Widget> _orderedContent(NgColors c, NgAssistantItem item) {
    final parts = item.parts;
    if (parts.isEmpty) {
      final legacy = <Widget>[];
      if (item.reasoning.trim().isNotEmpty) {
        legacy.add(
          _Disclosure(
            icon: Icons.psychology_outlined,
            label: item.open && item.text.isEmpty
                ? ngL.ng_thinking
                : ngL.ng_thought,
            open: _openThinking.contains(0),
            onTap: () => setState(() => _toggle(_openThinking, 0)),
            child: _reasoningBody(c, item.reasoning),
          ),
        );
      }
      if (item.tools.isNotEmpty) {
        final runningTool = item.tools.where((t) => t.running).lastOrNull;
        legacy.add(
          _Disclosure(
            icon: Icons.build_outlined,
            label: runningTool != null
                ? '${runningTool.name}${runningTool.detail == null ? '' : ' · ${runningTool.detail}'}'
                : item.tools.length == 1
                ? ngL.ng_used(item.tools.first.name)
                : ngL.ng_used_tools(item.tools.length),
            busy: runningTool != null,
            open: _openTools.contains(0),
            onTap: () => setState(() => _toggle(_openTools, 0)),
            child: Column(
              children: [for (final t in item.tools) _ToolRow(tool: t)],
            ),
          ),
        );
      }
      if (item.text.isNotEmpty) {
        legacy.add(
          SelectionArea(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: _content(c, item),
            ),
          ),
        );
      }
      return legacy;
    }

    final out = <Widget>[];
    var i = 0;
    while (i < parts.length) {
      final part = parts[i];
      if (part.kind == NgPartKind.text) {
        if (part.text.isNotEmpty) {
          out.add(
            SelectionArea(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: _content(c, item, textOverride: part.text),
              ),
            ),
          );
        }
        i++;
        continue;
      }
      final start = i;
      final run = <int>[];
      while (i < parts.length && parts[i].kind != NgPartKind.text) {
        run.add(i);
        i++;
      }
      out.add(_cachedActivityGroup(c, item, start, run));
    }
    return out;
  }

  @override
  Widget build(BuildContext context) {
    final c = NgColors.of(context);
    final item = widget.item;
    final reading = widget.readAloud.isReading(item.key);
    return Padding(
      padding: const EdgeInsets.only(top: 12, bottom: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ..._orderedContent(c, item),
          if (!item.open && item.text.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Wrap(
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  _ActionIcon(
                    icon: Icons.copy_rounded,
                    tooltip: ngL.ng_copy,
                    onTap: () {
                      Clipboard.setData(ClipboardData(text: item.text));
                      ngToast(context, ngL.ng_copied);
                    },
                  ),
                  if (!isParkedAutomotive)
                    _ActionIcon(
                      icon: reading
                          ? Icons.stop_circle_outlined
                          : Icons.volume_up_outlined,
                      tooltip: reading ? ngL.ng_stop : ngL.ng_read_aloud,
                      onTap: () {
                        if (reading) {
                          unawaited(widget.readAloud.stop());
                        } else {
                          unawaited(widget.readAloud.read(item.key, item.text));
                        }
                      },
                    ),
                  _ActionIcon(
                    icon: Icons.flag_outlined,
                    tooltip: ngL.report_ai_output,
                    onTap: reportAresAiOutput,
                  ),
                  if (widget.onBranch != null)
                    _ActionIcon(
                      icon: Icons.call_split,
                      tooltip: ngL.ng_branch_from_here,
                      onTap: widget.onBranch!,
                    ),
                  if (widget.onRetry != null)
                    _ActionIcon(
                      icon: Icons.refresh_rounded,
                      tooltip: ngL.ng_retry,
                      onTap: widget.onRetry!,
                    ),
                  if (item.outputTokens != null && item.outputTokens! > 0)
                    Padding(
                      padding: const EdgeInsets.only(left: 6),
                      child: Text(
                        '${ngCompactNumber(item.outputTokens!)} tokens',
                        style: NgType.caption.copyWith(color: c.textMuted),
                      ),
                    ),
                  if (item.time != null)
                    Padding(
                      padding: const EdgeInsets.only(left: 6),
                      child: Text(
                        ngStamp(context, item.time!),
                        key: const ValueKey('ng-reply-time'),
                        style: NgType.caption.copyWith(color: c.textMuted),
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

class _ActionIcon extends StatelessWidget {
  const _ActionIcon({
    required this.icon,
    required this.tooltip,
    required this.onTap,
  });
  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = NgColors.of(context);
    return IconButton(
      tooltip: tooltip,
      visualDensity: VisualDensity.compact,
      iconSize: 17,
      color: c.text3,
      icon: Icon(icon),
      onPressed: onTap,
    );
  }
}

class _Disclosure extends StatefulWidget {
  const _Disclosure({
    required this.icon,
    required this.label,
    required this.open,
    required this.onTap,
    required this.child,
    this.busy = false,
    this.animate = true,
  });

  final IconData icon;
  final String label;
  final bool open;
  final bool busy;
  final bool animate;
  final VoidCallback onTap;
  final Widget child;

  @override
  State<_Disclosure> createState() => _DisclosureState();
}

class _DisclosureState extends State<_Disclosure>
    with SingleTickerProviderStateMixin {
  late final AnimationController _size = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 180),
    value: widget.open ? 1 : 0,
  );

  /// The transcript is reversed, so shrinking a row moves its top (the label)
  /// down while its bottom stays put. Remember where the label was and shift
  /// the scroll by the same amount each frame, keeping the label still while
  /// the body collapses upward from the bottom.
  final GlobalKey _headerKey = GlobalKey();
  double? _anchorY;

  @override
  void initState() {
    super.initState();
    _size.addListener(_keepHeaderStill);
    _size.addStatusListener(_clearAnchor);
  }

  double? _headerY() {
    final box = _headerKey.currentContext?.findRenderObject();
    return box is RenderBox && box.hasSize
        ? box.localToGlobal(Offset.zero).dy
        : null;
  }

  /// The anchor only matters while a disclosure is animating; keeping it
  /// afterwards makes every later rebuild re-apply a stale scroll correction.
  void _clearAnchor(AnimationStatus status) {
    if (status == AnimationStatus.completed ||
        status == AnimationStatus.dismissed) {
      _anchorY = null;
    }
  }

  void _keepHeaderStill() {
    if (!widget.animate) return;
    final anchor = _anchorY;
    if (anchor == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final y = _headerY();
      final position = Scrollable.maybeOf(context)?.position;
      if (y == null || position == null || !position.hasPixels) return;
      final delta = y - anchor;
      if (delta.abs() < 0.5) return;
      final target = (position.pixels - delta).clamp(
        0.0,
        position.maxScrollExtent,
      );
      if ((target - position.pixels).abs() > 0.01) position.jumpTo(target);
    });
  }

  @override
  void didUpdateWidget(covariant _Disclosure oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.animate) {
      final target = widget.open ? 1.0 : 0.0;
      if (_size.value != target) _size.value = target;
      return;
    }
    if (widget.open != oldWidget.open) {
      _anchorY = _headerY();
      if (widget.open) {
        _size.forward();
      } else {
        _size.reverse();
      }
    }
  }

  @override
  void dispose() {
    _size.dispose();
    super.dispose();
  }

  void _toggle() {
    if (widget.animate) _anchorY = _headerY();
    widget.onTap();
    // A shrink can leave the reversed transcript scrolled past its new end;
    // clamp it so the bottom cannot stay blank until the next scroll.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final position = Scrollable.maybeOf(context)?.position;
      if (position == null || !position.hasPixels) return;
      final max = position.maxScrollExtent;
      if (position.pixels > max) position.jumpTo(max);
    });
  }

  Widget _body(NgColors c) => Container(
    width: double.infinity,
    margin: const EdgeInsets.only(top: 4),
    padding: const EdgeInsets.all(12),
    decoration: BoxDecoration(
      color: c.surface,
      borderRadius: BorderRadius.circular(NgRadii.md),
      border: Border.all(color: c.stroke),
    ),
    child: widget.child,
  );

  @override
  Widget build(BuildContext context) {
    final c = NgColors.of(context);
    // Keep the real content laid out while it collapses and clip it away,
    // instead of swapping in an empty box: a tall thought/tool run would
    // otherwise show a huge blank area at the bottom of the transcript.
    final showBody = widget.animate
        ? widget.open || !_size.isDismissed
        : widget.open;
    final body = showBody ? _body(c) : null;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          InkWell(
            key: _headerKey,
            borderRadius: BorderRadius.circular(NgRadii.sm),
            onTap: _toggle,
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (widget.busy)
                    NgRunningIndicator(size: 14, color: c.accent)
                  else
                    Icon(widget.icon, size: 16, color: c.text3),
                  const SizedBox(width: 8),
                  Flexible(
                    child: Text(
                      widget.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: NgType.label.copyWith(color: c.text3),
                    ),
                  ),
                  AnimatedRotation(
                    turns: widget.open ? 0.5 : 0,
                    duration: const Duration(milliseconds: 180),
                    curve: Curves.easeInOutCubic,
                    child: Icon(Icons.expand_more, size: 16, color: c.text3),
                  ),
                ],
              ),
            ),
          ),
          if (widget.animate)
            AnimatedBuilder(
              animation: _size,
              child: body,
              builder: (context, child) {
                if (_size.isDismissed || child == null) {
                  return const SizedBox(width: double.infinity);
                }
                return ClipRect(
                  child: Align(
                    alignment: Alignment.topLeft,
                    heightFactor: Curves.easeInOutCubic.transform(_size.value),
                    child: child,
                  ),
                );
              },
            )
          else
            body ?? const SizedBox(width: double.infinity),
        ],
      ),
    );
  }
}

class _ToolRow extends StatefulWidget {
  const _ToolRow({required this.tool});
  final NgTool tool;

  @override
  State<_ToolRow> createState() => _ToolRowState();
}

class _ToolRowState extends State<_ToolRow>
    with SingleTickerProviderStateMixin {
  bool _open = false;
  late final AnimationController _size = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 180),
  );

  @override
  void dispose() {
    _size.dispose();
    super.dispose();
  }

  void _toggle() {
    setState(() => _open = !_open);
    if (_open) {
      _size.forward();
    } else {
      _size.reverse();
    }
    // Collapsing shrinks the transcript; clamp a reversed scroll so the
    // bottom cannot stay blank until the next drag.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final position = Scrollable.maybeOf(context)?.position;
      if (position == null || !position.hasPixels) return;
      final max = position.maxScrollExtent;
      if (position.pixels > max) position.jumpTo(max);
    });
  }

  @override
  Widget build(BuildContext context) {
    final c = NgColors.of(context);
    final t = widget.tool;
    final identity = _toolIdentity(t.name);
    final subtitle = _toolSubtitle(t);
    final args = _toolArgs(t.input);
    final hasBody =
        (args?.isNotEmpty ?? false) ||
        (t.input?.isNotEmpty ?? false) ||
        (t.output?.isNotEmpty ?? false);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        InkWell(
          onTap: hasBody ? _toggle : null,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Row(
              children: [
                Icon(
                  identity.icon,
                  size: 16,
                  color: t.failed
                      ? c.danger
                      : t.running
                      ? c.accent
                      : c.text3,
                ),
                const SizedBox(width: 8),
                Flexible(
                  flex: 2,
                  child: Text(
                    identity.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: NgType.label.copyWith(color: c.text2),
                  ),
                ),
                if (subtitle != null && subtitle.isNotEmpty) ...[
                  const SizedBox(width: 8),
                  Expanded(
                    flex: 3,
                    child: Text(
                      subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: NgType.caption.copyWith(color: c.text3),
                    ),
                  ),
                ] else
                  const Spacer(),
                if (t.running)
                  const Padding(
                    padding: EdgeInsets.only(left: 8),
                    child: NgRunningIndicator(size: 12),
                  ),
                if (t.failed)
                  Padding(
                    padding: const EdgeInsets.only(left: 8),
                    child: Icon(Icons.error_outline, size: 14, color: c.danger),
                  ),
                if (t.startedAt != null)
                  Padding(
                    padding: const EdgeInsets.only(left: 8),
                    child: Text(
                      ngStamp(context, t.startedAt!, seconds: true),
                      key: const ValueKey('ng-tool-time'),
                      style: NgType.caption.copyWith(color: c.textMuted),
                    ),
                  ),
                if (t.durationSeconds != null)
                  Padding(
                    padding: const EdgeInsets.only(left: 6),
                    child: Text(
                      '${t.durationSeconds!.toStringAsFixed(1)}s',
                      style: NgType.caption.copyWith(color: c.textMuted),
                    ),
                  )
                else if (t.startedAt != null &&
                    t.finishedAt != null &&
                    t.finishedAt!.isAfter(t.startedAt!))
                  Padding(
                    padding: const EdgeInsets.only(left: 6),
                    child: Text(
                      '${(t.finishedAt!.difference(t.startedAt!).inMilliseconds / 1000).toStringAsFixed(1)}s',
                      style: NgType.caption.copyWith(color: c.textMuted),
                    ),
                  ),
                if (hasBody)
                  Padding(
                    padding: const EdgeInsets.only(left: 4),
                    child: AnimatedRotation(
                      turns: _open ? 0.5 : 0,
                      duration: const Duration(milliseconds: 180),
                      curve: Curves.easeInOutCubic,
                      child: Icon(Icons.expand_more, size: 16, color: c.text3),
                    ),
                  ),
              ],
            ),
          ),
        ),
        if (hasBody)
          AnimatedBuilder(
            animation: _size,
            child: _details(c, t, args),
            builder: (context, child) {
              if (_size.isDismissed || child == null) {
                return const SizedBox(width: double.infinity);
              }
              return ClipRect(
                child: Align(
                  alignment: Alignment.topLeft,
                  heightFactor: Curves.easeInOutCubic.transform(_size.value),
                  child: child,
                ),
              );
            },
          ),
      ],
    );
  }

  Widget _details(NgColors c, NgTool t, Map<String, dynamic>? args) {
    final name = t.name.toLowerCase();
    final result = _toolResultMap(t.output);
    if (_isPatchTool(name)) return _patchDetails(c, t, args, result);
    if (_isWriteTool(name)) return _writeDetails(c, t, args, result);
    if (_isTerminalTool(name)) return _terminalDetails(c, t, args, result);
    if (_isMemoryTool(name)) return _memoryDetails(c, t, args, result);
    if (_isSkillTool(name)) return _skillDetails(c, t, args, result);
    if (_isReadTool(name)) return _readDetails(c, t, args, result);
    return _genericDetails(c, t, args, result);
  }

  Widget _patchDetails(
    NgColors c,
    NgTool t,
    Map<String, dynamic>? args,
    Map<String, dynamic>? result,
  ) {
    final diff = _patchDiff(args, result);
    final children = <Widget>[];
    if (diff != null && diff.trim().isNotEmpty) {
      children.add(_diffPanel(c, diff));
    } else {
      final message = _toolMessage(result) ?? _toolMessage(args);
      children.add(
        _plainPanel(
          c,
          message?.isNotEmpty == true ? message! : 'No changes',
          muted: true,
        ),
      );
    }
    final meta = _resultMeta(c, result);
    if (meta != null) children.add(meta);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: children,
    );
  }

  Widget _writeDetails(
    NgColors c,
    NgTool t,
    Map<String, dynamic>? args,
    Map<String, dynamic>? result,
  ) {
    final children = <Widget>[];
    final diff = _patchDiff(args, result);
    if (diff != null && diff.trim().isNotEmpty) {
      children.add(_diffPanel(c, diff));
    } else {
      final content = args?['content'];
      if (content is String && content.isNotEmpty) {
        final buffer = StringBuffer();
        final path = args?['path']?.toString();
        if (path != null && path.isNotEmpty) {
          buffer.writeln('*** Update File: $path');
        }
        for (final line in content.split('\n')) {
          buffer.writeln('+$line');
        }
        children.add(_diffPanel(c, buffer.toString()));
      } else {
        final message = _toolMessage(result) ?? _toolMessage(args);
        children.add(
          _plainPanel(c, message ?? 'Saved', muted: message == null),
        );
      }
    }
    final meta = _resultMeta(c, result);
    if (meta != null) children.add(meta);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: children,
    );
  }

  Widget _terminalDetails(
    NgColors c,
    NgTool t,
    Map<String, dynamic>? args,
    Map<String, dynamic>? result,
  ) {
    final command = (args?['command'] ?? args?['cmd'] ?? args?['script'])
        ?.toString()
        .trim();
    final output = _terminalOutput(t, result);
    final exitCode = result?['exit_code'];
    final children = <Widget>[
      if (command != null && command.isNotEmpty) _commandPanel(c, command),
      if (output != null && output.trim().isNotEmpty) _textPanel(c, output),
      if (exitCode is int && exitCode != 0)
        Padding(
          padding: const EdgeInsets.only(bottom: 4),
          child: Text(
            'Exit $exitCode',
            style: NgType.caption.copyWith(color: c.danger),
          ),
        ),
    ];
    if (children.isEmpty) {
      final message = _toolMessage(result);
      return _plainPanel(c, message ?? 'Done', muted: message == null);
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: children,
    );
  }

  Widget _memoryDetails(
    NgColors c,
    NgTool t,
    Map<String, dynamic>? args,
    Map<String, dynamic>? result,
  ) {
    final saved = result?['success'] != false && !t.failed;
    final message = _toolMessage(result);
    final count = result?['entry_count'];
    final purple = c.memory;
    final orange = c.warning;
    if (saved) {
      return Container(
        width: double.infinity,
        margin: const EdgeInsets.only(bottom: 6),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(NgRadii.sm),
          gradient: LinearGradient(
            colors: [
              orange.withValues(alpha: 0.14),
              purple.withValues(alpha: 0.14),
            ],
          ),
          border: Border.all(color: purple.withValues(alpha: 0.28)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.psychology, size: 16, color: orange),
                const SizedBox(width: 8),
                Text(
                  'Saved to memory',
                  style: NgType.label.copyWith(
                    color: orange,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const Spacer(),
                if (count is int)
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: purple.withValues(alpha: 0.16),
                      borderRadius: BorderRadius.circular(NgRadii.sm),
                    ),
                    child: Text(
                      '$count ${count == 1 ? 'entry' : 'entries'}',
                      style: NgType.caption.copyWith(
                        color: purple,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
              ],
            ),
            if (message != null && message.isNotEmpty) ...[
              const SizedBox(height: 6),
              Text(message, style: NgType.bodySmall.copyWith(color: c.text2)),
            ],
          ],
        ),
      );
    }
    return _plainPanel(
      c,
      message ?? (t.failed ? 'Memory write failed' : 'Memory not saved'),
      warning: true,
    );
  }

  Widget _skillDetails(
    NgColors c,
    NgTool t,
    Map<String, dynamic>? args,
    Map<String, dynamic>? result,
  ) {
    final name = (result?['name'] ?? args?['name'] ?? args?['skill'])
        ?.toString()
        .trim();
    final description = (result?['description'] ?? args?['description'])
        ?.toString()
        .trim();
    final content = result?['content']?.toString();
    final skills = result?['skills'];
    final children = <Widget>[];
    if (name != null && name.isNotEmpty) {
      children.add(
        Padding(
          padding: const EdgeInsets.only(bottom: 6),
          child: Row(
            children: [
              Icon(Icons.auto_awesome, size: 15, color: c.warning),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: NgType.label.copyWith(
                    color: c.warning,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    }
    if (description != null && description.isNotEmpty) {
      children.add(
        Padding(
          padding: const EdgeInsets.only(bottom: 6),
          child: Text(
            description,
            style: NgType.bodySmall.copyWith(color: c.text2),
          ),
        ),
      );
    }
    if (skills is List && skills.isNotEmpty) {
      children.add(
        _scrollPanel(
          c,
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (final row in skills)
                if (row is Map)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Padding(
                          padding: const EdgeInsets.only(top: 2),
                          child: Icon(Icons.check, size: 12, color: c.success),
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                (row['name'] ?? '').toString(),
                                style: NgType.label.copyWith(color: c.text2),
                              ),
                              if ((row['description'] ?? '')
                                  .toString()
                                  .isNotEmpty)
                                Text(
                                  row['description'].toString(),
                                  style: NgType.caption.copyWith(
                                    color: c.text3,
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
      );
    } else if (content != null && content.isNotEmpty) {
      children.add(_textPanel(c, content));
    } else {
      final message = _toolMessage(result);
      if (message != null && message.isNotEmpty) {
        children.add(_plainPanel(c, message, muted: true));
      } else if (result == null && (t.output?.trim().isNotEmpty ?? false)) {
        children.add(_textPanel(c, t.output!.trim()));
      }
    }
    if (children.isEmpty) {
      children.add(
        _plainPanel(c, t.failed ? 'Skill failed' : 'Done', muted: !t.failed),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: children,
    );
  }

  Widget _readDetails(
    NgColors c,
    NgTool t,
    Map<String, dynamic>? args,
    Map<String, dynamic>? result,
  ) {
    final path = (args?['path'] ?? args?['file'] ?? args?['filename'])
        ?.toString();
    final content = (result?['content'] ?? result?['text'] ?? result?['data'])
        ?.toString();
    final children = <Widget>[];
    if (path != null && path.isNotEmpty) {
      children.add(
        Padding(
          padding: const EdgeInsets.only(bottom: 6),
          child: Text(
            path,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: NgType.caption.copyWith(color: c.textMuted),
          ),
        ),
      );
    }
    if (content != null && content.isNotEmpty) {
      children.add(_textPanel(c, content));
    } else {
      final message = _toolMessage(result);
      if (message != null && message.isNotEmpty) {
        children.add(_plainPanel(c, message, muted: true));
      } else if (result == null && (t.output?.trim().isNotEmpty ?? false)) {
        children.add(_textPanel(c, t.output!.trim()));
      }
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: children,
    );
  }

  Widget _genericDetails(
    NgColors c,
    NgTool t,
    Map<String, dynamic>? args,
    Map<String, dynamic>? result,
  ) {
    final children = <Widget>[];
    if (args != null && args.isNotEmpty) {
      children.add(_keyValuePanel(c, args));
    } else if (t.input?.isNotEmpty ?? false) {
      children.add(_textPanel(c, t.input!));
    }
    if (t.output?.isNotEmpty ?? false) {
      if (result != null) {
        final visible = <String, dynamic>{};
        for (final entry in result.entries) {
          if (_hiddenResultKeys.contains(entry.key)) continue;
          if (_isEmptyValue(entry.value)) continue;
          visible[entry.key] = entry.value;
        }
        if (visible.isNotEmpty) {
          children.add(_keyValuePanel(c, visible));
        } else {
          final message = _toolMessage(result);
          if (message != null && message.isNotEmpty) {
            children.add(_plainPanel(c, message, muted: true));
          }
        }
      } else {
        children.add(_textPanel(c, t.output!));
      }
    }
    if (children.isEmpty) {
      final message = _toolMessage(result) ?? t.summary ?? t.detail;
      children.add(_plainPanel(c, message ?? 'Done', muted: true));
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: children,
    );
  }

  Widget _diffPanel(NgColors c, String diff) =>
      _scrollPanel(c, _DiffLines(diff: diff, colors: c));

  Widget _textPanel(NgColors c, String text) => _scrollPanel(
    c,
    SelectionArea(
      child: Text(
        _clipToolText(text),
        style: NgType.code.copyWith(color: c.text2, fontSize: 11.5),
      ),
    ),
  );

  Widget _plainPanel(
    NgColors c,
    String text, {
    bool muted = false,
    bool warning = false,
  }) => Container(
    width: double.infinity,
    margin: const EdgeInsets.only(bottom: 6),
    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
    decoration: BoxDecoration(
      color: warning ? c.warningSoft : c.well,
      borderRadius: BorderRadius.circular(NgRadii.sm),
    ),
    child: Text(
      text,
      style: NgType.bodySmall.copyWith(
        color: warning ? c.warning : (muted ? c.text3 : c.text2),
      ),
    ),
  );

  Widget _keyValuePanel(NgColors c, Map<String, dynamic> values) =>
      _scrollPanel(
        c,
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (final entry in values.entries)
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      _toolHumanize(entry.key),
                      style: NgType.caption.copyWith(color: c.textMuted),
                    ),
                    const SizedBox(height: 2),
                    SelectionArea(
                      child: Text(
                        _clipToolText(_toolValueText(entry.value)),
                        style: NgType.code.copyWith(
                          color: c.text2,
                          fontSize: 11.5,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),
      );

  Widget _commandPanel(NgColors c, String command) => Container(
    width: double.infinity,
    margin: const EdgeInsets.only(bottom: 6),
    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
    decoration: BoxDecoration(
      color: c.well,
      borderRadius: BorderRadius.circular(NgRadii.sm),
    ),
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxHeight: 240),
      child: SingleChildScrollView(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              r'$',
              style: NgType.code.copyWith(
                color: c.success,
                fontSize: 12,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: SelectionArea(
                child: Text(
                  _clipToolText(command),
                  style: NgType.code.copyWith(color: c.text, fontSize: 12),
                ),
              ),
            ),
          ],
        ),
      ),
    ),
  );

  Widget _scrollPanel(NgColors c, Widget child, {double maxHeight = 240}) =>
      Container(
        width: double.infinity,
        margin: const EdgeInsets.only(bottom: 6),
        decoration: BoxDecoration(
          color: c.well,
          borderRadius: BorderRadius.circular(NgRadii.sm),
        ),
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: maxHeight),
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(10),
            child: child,
          ),
        ),
      );

  Widget? _resultMeta(NgColors c, Map<String, dynamic>? result) {
    if (result == null) return null;
    final parts = <String>[];
    final modified = result['files_modified'];
    if (modified is List && modified.isNotEmpty) {
      parts.add(
        modified.length == 1
            ? modified.first.toString()
            : '${modified.length} files',
      );
    }
    final created = result['files_created'];
    if (created is List) {
      for (final file in created) {
        parts.add('created ${file.toString()}');
      }
    }
    final bytes = result['bytes_written'];
    if (bytes is int) parts.add('$bytes bytes');
    if (parts.isEmpty) return null;
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Text(
        parts.join(' · '),
        style: NgType.caption.copyWith(color: c.textMuted),
      ),
    );
  }
}

Map<String, dynamic>? _toolResultMap(String? output) {
  final text = output?.trim();
  if (text == null || text.isEmpty) return null;
  try {
    final decoded = jsonDecode(text);
    if (decoded is Map) return decoded.cast<String, dynamic>();
  } catch (_) {
    // Plain-text results are rendered as text.
  }
  return null;
}

String? _toolMessage(Map<String, dynamic>? result) {
  if (result == null) return null;
  for (final key in const ['message', 'error', 'detail', 'summary']) {
    final value = result[key];
    if (value is String && value.trim().isNotEmpty) return value.trim();
  }
  return null;
}

String? _patchDiff(Map<String, dynamic>? args, Map<String, dynamic>? result) {
  if (result != null) {
    for (final key in const ['diff', 'inline_diff']) {
      final value = result[key];
      if (value is String && value.trim().isNotEmpty) return value;
    }
  }
  if (args != null) {
    final patch = args['patch'];
    if (patch is String && patch.trim().isNotEmpty) return patch;
    final oldText = args['old_string'];
    final newText = args['new_string'];
    if (oldText is String || newText is String) {
      final buffer = StringBuffer();
      final path = args['path']?.toString();
      if (path != null && path.isNotEmpty) {
        buffer.writeln('*** Update File: $path');
      }
      for (final line in (oldText is String ? oldText : '').split('\n')) {
        buffer.writeln('-$line');
      }
      for (final line in (newText is String ? newText : '').split('\n')) {
        buffer.writeln('+$line');
      }
      return buffer.toString();
    }
  }
  return null;
}

String? _terminalOutput(NgTool t, Map<String, dynamic>? result) {
  if (result != null) {
    final parts = <String>[];
    for (final key in const ['output', 'stdout', 'stderr']) {
      final value = result[key];
      if (value is String && value.trim().isNotEmpty) {
        parts.add(value.trimRight());
      }
    }
    final lines = result['lines'];
    if (lines is List && lines.isNotEmpty) {
      parts.add(lines.whereType<String>().join('\n'));
    }
    if (parts.isNotEmpty) return parts.join('\n');
    final message = _toolMessage(result);
    if (message != null) return message;
    if (result['success'] == true) return null;
  }
  final raw = t.output?.trim();
  if (raw == null || raw.isEmpty) return null;
  if (raw.startsWith('{') || raw.startsWith('[')) return null;
  return raw;
}

bool _isPatchTool(String name) =>
    name == 'patch' || name.contains('apply_patch') || name.contains('diff');

bool _isWriteTool(String name) =>
    name == 'write_file' ||
    name == 'write' ||
    name == 'edit_file' ||
    name == 'edit' ||
    name.contains('write_file') ||
    name.contains('edit_file');

bool _isTerminalTool(String name) =>
    name == 'terminal' ||
    name == 'shell' ||
    name == 'bash' ||
    name == 'execute_code' ||
    name.contains('terminal');

bool _isMemoryTool(String name) => name == 'memory' || name.contains('memory');

bool _isSkillTool(String name) =>
    name.startsWith('skill') || name.contains('skill_');

bool _isReadTool(String name) =>
    name == 'read_file' || name == 'read' || name.contains('read_file');

bool _isEmptyValue(Object? value) {
  if (value == null) return true;
  if (value is String) return value.trim().isEmpty;
  if (value is Map) return value.isEmpty;
  if (value is List) return value.isEmpty;
  return false;
}

const Set<String> _hiddenResultKeys = {
  'success',
  'done',
  'note',
  'verified',
  '_source_path',
  'path',
  'resolved_path',
  'hint',
  'usage_hint',
};

enum _DiffKind { add, remove, context, meta }

class _DiffRow {
  const _DiffRow(this.kind, this.text);
  final _DiffKind kind;
  final String text;
}

List<_DiffRow> _diffRows(String diff) {
  final rows = <_DiffRow>[];
  for (final raw in diff.split('\n')) {
    if (rows.length >= 800) {
      rows.add(const _DiffRow(_DiffKind.meta, '… diff truncated'));
      break;
    }
    if (raw.startsWith('diff --git') ||
        raw.startsWith('index ') ||
        raw.startsWith('--- ') ||
        raw.startsWith('+++ ')) {
      continue;
    }
    if (raw.startsWith('*** Begin Patch') || raw.startsWith('*** End Patch')) {
      continue;
    }
    if (raw.startsWith('*** Update File:') ||
        raw.startsWith('*** Add File:') ||
        raw.startsWith('*** Delete File:')) {
      rows.add(_DiffRow(_DiffKind.meta, raw.replaceFirst('*** ', '')));
      continue;
    }
    if (raw.startsWith('@@')) {
      rows.add(_DiffRow(_DiffKind.meta, raw));
      continue;
    }
    if (raw.startsWith('+')) {
      rows.add(_DiffRow(_DiffKind.add, raw.substring(1)));
    } else if (raw.startsWith('-')) {
      rows.add(_DiffRow(_DiffKind.remove, raw.substring(1)));
    } else {
      rows.add(_DiffRow(_DiffKind.context, raw));
    }
  }
  return rows;
}

class _DiffLines extends StatelessWidget {
  const _DiffLines({required this.diff, required this.colors});

  final String diff;
  final NgColors colors;

  @override
  Widget build(BuildContext context) {
    final rows = _diffRows(diff);
    return SelectionArea(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final row in rows)
            Container(
              decoration: switch (row.kind) {
                _DiffKind.add => BoxDecoration(
                  color: colors.success.withValues(alpha: 0.12),
                ),
                _DiffKind.remove => BoxDecoration(
                  color: colors.danger.withValues(alpha: 0.12),
                ),
                _ => null,
              },
              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    width: 12,
                    child: Text(
                      switch (row.kind) {
                        _DiffKind.add => '+',
                        _DiffKind.remove => '-',
                        _ => ' ',
                      },
                      style: NgType.code.copyWith(
                        fontSize: 11.5,
                        height: 1.35,
                        color: switch (row.kind) {
                          _DiffKind.add => colors.success,
                          _DiffKind.remove => colors.danger,
                          _ => colors.textMuted,
                        },
                      ),
                    ),
                  ),
                  Expanded(
                    child: Text(
                      row.text.isEmpty ? ' ' : row.text,
                      style: NgType.code.copyWith(
                        fontSize: 11.5,
                        height: 1.35,
                        color: row.kind == _DiffKind.meta
                            ? colors.textMuted
                            : colors.text2,
                      ),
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

String _clipToolText(String text) =>
    text.length > 4000 ? '${text.substring(0, 4000)}…' : text;

String _toolHumanize(String name) {
  final words = name
      .replaceAll(RegExp(r'[^A-Za-z0-9]+'), ' ')
      .trim()
      .split(RegExp(r'\s+'))
      .where((word) => word.isNotEmpty);
  if (words.isEmpty) return name;
  return words
      .map(
        (word) => word.length == 1
            ? word.toUpperCase()
            : '${word.substring(0, 1).toUpperCase()}${word.substring(1)}',
      )
      .join(' ');
}

({IconData icon, String label}) _toolIdentity(String name) {
  final n = name.toLowerCase();
  if (n.contains('patch') || n.contains('diff')) {
    return (icon: Icons.edit_note, label: 'Patch');
  }
  if (n.contains('terminal') ||
      n.contains('shell') ||
      n.contains('bash') ||
      n.contains('exec') ||
      n.contains('command')) {
    return (icon: Icons.terminal, label: 'Terminal');
  }
  if (n.contains('memory')) {
    return (icon: Icons.psychology, label: 'Memory');
  }
  if (n.contains('skill')) {
    return (icon: Icons.auto_awesome, label: 'Skill');
  }
  if (n.contains('read')) {
    return (icon: Icons.description_outlined, label: 'Read');
  }
  if (n.contains('write') || n.contains('edit') || n.contains('replace')) {
    return (icon: Icons.edit_outlined, label: 'Write');
  }
  if (n.contains('search') || n.contains('grep') || n.contains('find')) {
    return (icon: Icons.search, label: 'Search');
  }
  if (n.contains('web') ||
      n.contains('fetch') ||
      n.contains('browser') ||
      n.contains('http')) {
    return (icon: Icons.language, label: 'Web');
  }
  if (n.contains('image') || n.contains('vision')) {
    return (icon: Icons.image_outlined, label: 'Image');
  }
  return (icon: Icons.build_outlined, label: _toolHumanize(name));
}

Map<String, dynamic>? _toolArgs(String? input) {
  final text = input?.trim();
  if (text == null || text.isEmpty) return null;
  try {
    final decoded = jsonDecode(text);
    if (decoded is Map) return decoded.cast<String, dynamic>();
  } catch (_) {
    // Plain-text arguments are shown verbatim.
  }
  return null;
}

String? _toolSubtitle(NgTool t) {
  final args = _toolArgs(t.input);
  if (args != null) {
    for (final key in const [
      'command',
      'cmd',
      'path',
      'file',
      'filename',
      'skill',
      'name',
      'query',
      'url',
    ]) {
      final value = args[key];
      if (value is String && value.trim().isNotEmpty) {
        return value.trim().replaceAll(RegExp(r'\s+'), ' ');
      }
    }
  }
  final detail = (t.summary ?? t.detail)?.trim();
  if (detail == null || detail.isEmpty) return null;
  if (detail.startsWith('{') || detail.startsWith('[')) return null;
  return detail.replaceAll(RegExp(r'\s+'), ' ');
}

String _prettyJson(String text) {
  final trimmed = text.trim();
  if (!trimmed.startsWith('{') && !trimmed.startsWith('[')) return text;
  try {
    return const JsonEncoder.withIndent('  ').convert(jsonDecode(trimmed));
  } catch (_) {
    return text;
  }
}

String _toolValueText(Object? value) {
  if (value == null) return 'null';
  if (value is String) return _prettyJson(value);
  return const JsonEncoder.withIndent('  ').convert(value);
}

/// What the agent is waiting on: approval, a question or a secret.
class _InputPanel extends StatefulWidget {
  const _InputPanel({required this.chat, required this.request});
  final NgChatController chat;
  final NgInputRequest request;

  @override
  State<_InputPanel> createState() => _InputPanelState();
}

class _InputPanelState extends State<_InputPanel> {
  final _text = TextEditingController();
  final _user = TextEditingController();
  late List<Set<String>> _picked;
  late List<TextEditingController> _answers;

  @override
  void initState() {
    super.initState();
    _reset();
  }

  @override
  void didUpdateWidget(covariant _InputPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.request != widget.request) {
      for (final a in _answers) {
        a.dispose();
      }
      _text.clear();
      _user.clear();
      _reset();
    }
  }

  void _reset() {
    _picked = [for (final _ in widget.request.questions) <String>{}];
    _answers = [
      for (final _ in widget.request.questions) TextEditingController(),
    ];
  }

  @override
  void dispose() {
    _text.dispose();
    _user.dispose();
    for (final a in _answers) {
      a.dispose();
    }
    super.dispose();
  }

  void _done(bool ok) {
    if (!ok && mounted) {
      ngToast(context, ngL.ng_the_gateway_connection_dropped_try_again);
    }
  }

  static String _choiceLabel(String choice) => switch (choice) {
    'once' => ngL.ng_allow_once,
    'session' => ngL.ng_allow_for_this_chat,
    'always' => ngL.ng_always_allow,
    'deny' => ngL.ng_deny,
    _ => choice,
  };

  @override
  Widget build(BuildContext context) {
    final c = NgColors.of(context);
    final r = widget.request;
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 4, 12, 10),
        child: NgGlassPane(
          borderRadius: BorderRadius.circular(NgRadii.xl),
          child: Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: c.surface,
              borderRadius: BorderRadius.circular(NgRadii.xl),
              border: Border.all(color: c.accent.withValues(alpha: 0.5)),
            ),
            constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(context).height * 0.6,
            ),
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      Icon(Icons.pan_tool_alt, size: 18, color: c.warning),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          r.title,
                          style: NgType.heading.copyWith(color: c.text),
                        ),
                      ),
                    ],
                  ),
                  if (r.body.isNotEmpty) ...[
                    const SizedBox(height: 6),
                    Text(
                      r.body,
                      style: NgType.bodySmall.copyWith(color: c.text2),
                    ),
                  ],
                  if (r.command != null && r.command!.isNotEmpty) ...[
                    const SizedBox(height: 10),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: c.well,
                        borderRadius: BorderRadius.circular(NgRadii.sm),
                      ),
                      child: SelectableText(
                        r.command!,
                        style: NgType.code.copyWith(color: c.text),
                      ),
                    ),
                  ],
                  const SizedBox(height: 14),
                  ..._body(c, r),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  List<Widget> _body(NgColors c, NgInputRequest r) {
    switch (r.kind) {
      case NgRequestKind.approval:
        return [
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final choice in r.choices)
                choice == 'deny'
                    ? OutlinedButton(
                        style: OutlinedButton.styleFrom(
                          foregroundColor: c.danger,
                          shape: const StadiumBorder(),
                        ),
                        onPressed: () =>
                            _done(widget.chat.answerApproval(choice)),
                        child: Text(_choiceLabel(choice)),
                      )
                    : FilledButton(
                        style: FilledButton.styleFrom(
                          backgroundColor: choice == 'once'
                              ? c.accent
                              : c.surface3,
                          foregroundColor: choice == 'once'
                              ? c.onAccent
                              : c.text,
                          shape: const StadiumBorder(),
                        ),
                        onPressed: () =>
                            _done(widget.chat.answerApproval(choice)),
                        child: Text(_choiceLabel(choice)),
                      ),
            ],
          ),
        ];
      case NgRequestKind.clarify:
        return [
          for (var i = 0; i < r.questions.length; i++) ...[
            if (r.questions.length > 1 || r.questions[i].question.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(
                  r.questions[i].question,
                  style: NgType.label.copyWith(color: c.text),
                ),
              ),
            if (r.questions[i].choices.isNotEmpty)
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final choice in r.questions[i].choices)
                    FilterChip(
                      label: Text(choice),
                      selected: _picked[i].contains(choice),
                      onSelected: (on) => setState(() {
                        if (!r.questions[i].multiSelect) _picked[i].clear();
                        on ? _picked[i].add(choice) : _picked[i].remove(choice);
                      }),
                    ),
                ],
              ),
            const SizedBox(height: 8),
            NgField(
              controller: _answers[i],
              hint: r.questions[i].choices.isEmpty
                  ? ngL.ng_your_answer
                  : ngL.ng_or_type_an_answer,
            ),
            const SizedBox(height: 12),
          ],
          Row(
            children: [
              TextButton(
                onPressed: () => _done(widget.chat.cancelClarify()),
                child: Text(ngL.ng_skip),
              ),
              const Spacer(),
              FilledButton(
                style: FilledButton.styleFrom(
                  backgroundColor: c.accent,
                  foregroundColor: c.onAccent,
                  shape: const StadiumBorder(),
                ),
                onPressed: () => _done(
                  widget.chat.answerClarify([
                    for (var i = 0; i < r.questions.length; i++)
                      _answers[i].text.trim().isNotEmpty
                          ? [_answers[i].text.trim()]
                          : _picked[i].toList(),
                  ]),
                ),
                child: Text(ngL.ng_answer),
              ),
            ],
          ),
        ];
      case NgRequestKind.secret:
        return [
          NgField(controller: _text, obscure: r.masked, autofocus: true),
          const SizedBox(height: 12),
          Row(
            children: [
              TextButton(
                onPressed: () => _done(widget.chat.answerValue('')),
                child: Text(ngL.ng_cancel),
              ),
              const Spacer(),
              FilledButton(
                style: FilledButton.styleFrom(
                  backgroundColor: c.accent,
                  foregroundColor: c.onAccent,
                  shape: const StadiumBorder(),
                ),
                onPressed: () => _done(widget.chat.answerValue(_text.text)),
                child: Text(ngL.ng_send),
              ),
            ],
          ),
        ];
      case NgRequestKind.saveLogin:
        return [
          NgField(controller: _user, label: ngL.ng_username_or_email),
          const SizedBox(height: 10),
          NgField(controller: _text, label: ngL.ng_password, obscure: true),
          const SizedBox(height: 12),
          Row(
            children: [
              TextButton(
                onPressed: () => _done(widget.chat.answerSaveLogin('', '')),
                child: Text(ngL.ng_not_now),
              ),
              const Spacer(),
              FilledButton(
                style: FilledButton.styleFrom(
                  backgroundColor: c.accent,
                  foregroundColor: c.onAccent,
                  shape: const StadiumBorder(),
                ),
                onPressed: () => _done(
                  widget.chat.answerSaveLogin(_user.text.trim(), _text.text),
                ),
                child: Text(ngL.ng_save),
              ),
            ],
          ),
        ];
    }
  }
}

class _NoListenable implements Listenable {
  const _NoListenable();
  @override
  void addListener(VoidCallback listener) {}
  @override
  void removeListener(VoidCallback listener) {}
}
