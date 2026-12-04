import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../core/services/connection_manager.dart';

/// Columns the kanban plugin serves for the default workflow, in board order.
const List<String> ngKanbanStatuses = <String>[
  'triage',
  'todo',
  'scheduled',
  'ready',
  'running',
  'blocked',
  'review',
  'done',
];

/// Worker-owned columns: a card can leave them, never be dragged into them.
/// `archived` is a filter, not a lane.
const Set<String> ngKanbanLockedTargets = <String>{
  'running',
  'review',
  'scheduled',
  'archived',
};

/// Columns a new task can be filed into from the create sheet.
const List<String> ngKanbanPlacements = <String>['triage', 'todo', 'ready'];

/// Events whose payload carries the reason a card stopped.
const Set<String> ngKanbanBlockingEvents = <String>{
  'blocked',
  'block_loop_detected',
  'dependency_wait',
};

/// Manual transitions the gateway accepts, mirrored from the plugin's
/// `DEFAULT_WORKFLOW` manual map. It is a client-side hint: the server is the
/// authority and still refuses an invalid move with a readable 409.
const Map<String, Set<String>> ngKanbanManualMoves = <String, Set<String>>{
  'triage': {'todo', 'ready'},
  'todo': {'triage', 'scheduled', 'ready'},
  'scheduled': {'triage', 'todo', 'ready'},
  'ready': {'triage', 'todo', 'scheduled', 'blocked', 'review', 'done'},
  'running': {
    'triage',
    'todo',
    'scheduled',
    'ready',
    'blocked',
    'review',
    'done',
  },
  'blocked': {'triage', 'todo', 'scheduled', 'ready', 'done'},
  'review': {'triage', 'todo', 'ready', 'done'},
  'done': {'triage', 'todo', 'ready'},
  'archived': {'triage', 'todo', 'ready'},
};

bool ngKanbanCanMove(String from, String to) {
  if (from == to) return false;
  if (ngKanbanLockedTargets.contains(to)) return false;
  return ngKanbanManualMoves[from]?.contains(to) ?? false;
}

/// Lanes a card can be moved to by hand, in board order.
List<String> ngKanbanMoveTargets(String from) => ngKanbanStatuses
    .where((status) => ngKanbanCanMove(from, status))
    .toList(growable: false);

int? _int(Object? value) {
  if (value is num) return value.toInt();
  return int.tryParse(value?.toString() ?? '');
}

String? _text(Object? value) {
  final text = value?.toString().trim() ?? '';
  return text.isEmpty ? null : text;
}

Map<String, dynamic> _map(Object? value) =>
    value is Map ? Map<String, dynamic>.from(value) : const <String, dynamic>{};

class NgKanbanTask {
  const NgKanbanTask({
    required this.id,
    required this.title,
    required this.status,
    this.assignee,
    this.modelOverride,
    this.providerOverride,
    this.tenant,
    this.latestSummary,
    this.body,
    this.priority = 0,
    this.commentCount = 0,
    this.progressDone,
    this.progressTotal,
    this.currentRunStartedAt,
    this.createdAt,
    this.completedAt,
    this.result,
    this.blockKind,
    this.blockRecurrences = 0,
    this.lastFailureError,
    this.archived = false,
    this.raw = const <String, dynamic>{},
  });

  final String id;
  final String title;
  final String status;
  final String? assignee;
  final String? modelOverride;
  final String? providerOverride;
  final String? tenant;
  final String? latestSummary;
  final String? body;
  final int priority;
  final int commentCount;
  final int? progressDone;
  final int? progressTotal;
  final int? currentRunStartedAt;
  final int? createdAt;
  final int? completedAt;
  final String? result;
  final String? blockKind;
  final int blockRecurrences;
  final String? lastFailureError;
  final bool archived;

  /// The server card, kept so the detail page can show fields this model does
  /// not name yet.
  final Map<String, dynamic> raw;

  String? get progress =>
      progressDone != null && progressTotal != null && progressTotal! > 0
      ? '$progressDone/$progressTotal'
      : null;

  factory NgKanbanTask.fromJson(Map<String, dynamic> json) {
    final progress = _map(json['progress']);
    final done = _int(progress['done']);
    final total = _int(progress['total']);
    return NgKanbanTask(
      id: json['id']?.toString() ?? '',
      title: (json['title']?.toString() ?? '').trim(),
      status: (json['status']?.toString() ?? 'todo').trim(),
      assignee: _text(json['assignee']),
      modelOverride: _text(json['model_override']),
      providerOverride: _text(json['provider_override']),
      tenant: _text(json['tenant']),
      latestSummary: _text(json['latest_summary']),
      body: _text(json['body']),
      priority: _int(json['priority']) ?? 0,
      commentCount: _int(json['comment_count']) ?? 0,
      progressDone: total == null || total <= 0 ? null : done,
      progressTotal: total == null || total <= 0 ? null : total,
      currentRunStartedAt: _int(json['current_run_started_at']),
      createdAt: _int(json['created_at']),
      completedAt: _int(json['completed_at']),
      result: _text(json['result']),
      blockKind: _text(json['block_kind']),
      blockRecurrences: _int(json['block_recurrences']) ?? 0,
      lastFailureError: _text(json['last_failure_error']),
      archived: json['archived'] == true ||
          (json['status']?.toString() == 'archived'),
      raw: json,
    );
  }
}

class NgKanbanColumn {
  const NgKanbanColumn({required this.name, required this.tasks});

  final String name;
  final List<NgKanbanTask> tasks;

  factory NgKanbanColumn.fromJson(Map<String, dynamic> json) => NgKanbanColumn(
    name: (json['name']?.toString() ?? 'todo').trim(),
    tasks: (json['tasks'] as List? ?? const <dynamic>[])
        .whereType<Map>()
        .map((row) => NgKanbanTask.fromJson(_map(row)))
        .toList(growable: false),
  );
}

class NgKanbanBoard {
  const NgKanbanBoard({
    required this.columns,
    this.assignees = const <String>[],
    this.tenants = const <String>[],
    this.now = 0,
  });

  final List<NgKanbanColumn> columns;
  final List<String> assignees;
  final List<String> tenants;
  final int now;

  List<NgKanbanTask> get tasks =>
      [for (final column in columns) ...column.tasks];

  int columnCount(String status) => columns
      .where((column) => column.name == status)
      .fold(0, (sum, column) => sum + column.tasks.length);

  factory NgKanbanBoard.fromJson(Map<String, dynamic> json) {
    final parsed = (json['columns'] as List? ?? const <dynamic>[])
        .whereType<Map>()
        .map((row) => NgKanbanColumn.fromJson(_map(row)))
        .toList(growable: false);
    final byName = <String, NgKanbanColumn>{
      for (final column in parsed) column.name: column,
    };
    final columns = <NgKanbanColumn>[
      for (final status in ngKanbanStatuses)
        byName.remove(status) ??
            NgKanbanColumn(name: status, tasks: const <NgKanbanTask>[]),
      for (final column in byName.values) column,
    ];
    return NgKanbanBoard(
      columns: columns,
      assignees: (json['assignees'] as List? ?? const <dynamic>[])
          .map((name) => name.toString())
          .where((name) => name.isNotEmpty)
          .toList(growable: false),
      tenants: (json['tenants'] as List? ?? const <dynamic>[])
          .map((name) => name.toString())
          .where((name) => name.isNotEmpty)
          .toList(growable: false),
      now: _int(json['now']) ?? 0,
    );
  }
}

class NgKanbanModelProvider {
  const NgKanbanModelProvider({
    required this.slug,
    required this.label,
    required this.models,
  });

  final String slug;
  final String label;
  final List<String> models;

  factory NgKanbanModelProvider.fromJson(Map<String, dynamic> json) =>
      NgKanbanModelProvider(
        slug: (json['slug']?.toString() ?? '').trim(),
        label: (json['label']?.toString() ?? json['slug']?.toString() ?? '')
            .trim(),
        models: (json['models'] as List? ?? const <dynamic>[])
            .map((name) => name.toString())
            .where((name) => name.isNotEmpty)
            .toList(growable: false),
      );
}

class NgKanbanComment {
  const NgKanbanComment({
    required this.author,
    required this.body,
    this.createdAt,
  });

  final String author;
  final String body;
  final int? createdAt;

  factory NgKanbanComment.fromJson(Map<String, dynamic> json) =>
      NgKanbanComment(
        author: _text(json['author']) ?? 'dashboard',
        body: json['body']?.toString() ?? '',
        createdAt: _int(json['created_at']),
      );
}

class NgKanbanEvent {
  const NgKanbanEvent({required this.kind, this.reason, this.createdAt = 0});

  final String kind;
  final String? reason;
  final int createdAt;

  factory NgKanbanEvent.fromJson(Map<String, dynamic> json) {
    final payload = _map(json['payload']);
    return NgKanbanEvent(
      kind: (json['kind']?.toString() ?? '').trim(),
      reason:
          _text(payload['reason']) ??
          _text(payload['message']) ??
          _text(payload['error']) ??
          _text(payload['detail']),
      createdAt: _int(json['created_at']) ?? 0,
    );
  }
}

class NgKanbanDetail {
  const NgKanbanDetail({
    required this.task,
    required this.comments,
    this.events = const <NgKanbanEvent>[],
  });

  final NgKanbanTask task;
  final List<NgKanbanComment> comments;
  final List<NgKanbanEvent> events;

  /// What stopped the card, newest blocking event first.
  String? get blockReason {
    for (final event in events.reversed) {
      if (!ngKanbanBlockingEvents.contains(event.kind)) continue;
      final reason = event.reason;
      if (reason != null && reason.isNotEmpty) return reason;
    }
    return task.lastFailureError ?? task.blockKind;
  }

  factory NgKanbanDetail.fromJson(Map<String, dynamic> json) => NgKanbanDetail(
    task: NgKanbanTask.fromJson(_map(json['task'])),
    comments: (json['comments'] as List? ?? const <dynamic>[])
        .whereType<Map>()
        .map((row) => NgKanbanComment.fromJson(_map(row)))
        .toList(growable: false),
    events: (json['events'] as List? ?? const <dynamic>[])
        .whereType<Map>()
        .map((row) => NgKanbanEvent.fromJson(_map(row)))
        .toList(growable: false),
  );
}

/// The REST surface the board needs. Production calls go through the dashboard
/// client (cookie auth and profile scoping); tests pass a recording double.
abstract class NgKanbanApi {
  Future<Map<String, dynamic>> board();
  Future<Map<String, dynamic>> task(String id);
  Future<Map<String, dynamic>> createTask(Map<String, dynamic> body);
  Future<Map<String, dynamic>> patchTask(String id, Map<String, dynamic> body);
  Future<Map<String, dynamic>> modelOptions();
  Future<Map<String, dynamic>> moveTask(
    String id,
    String status, {
    String? summary,
  });
  Future<Map<String, dynamic>> addComment(String id, String body);
  Future<Map<String, dynamic>> linkTasks(String parentId, String childId);
  Future<Map<String, dynamic>> uploadAttachment(
    String taskId, {
    required String filename,
    required List<int> bytes,
  });
}

class DashboardKanbanApi implements NgKanbanApi {
  DashboardKanbanApi(this._dashboard);

  final DashboardClient _dashboard;

  static const String _base = 'plugins/kanban';

  @override
  Future<Map<String, dynamic>> board() =>
      _dashboard.apiGet('$_base/board?include_archived=true');

  @override
  Future<Map<String, dynamic>> task(String id) =>
      _dashboard.apiGet('$_base/tasks/$id');

  @override
  Future<Map<String, dynamic>> createTask(Map<String, dynamic> body) =>
      _dashboard.apiPost('$_base/tasks', body: body);

  @override
  Future<Map<String, dynamic>> patchTask(
    String id,
    Map<String, dynamic> body,
  ) => _dashboard.apiPatch('$_base/tasks/$id', body: body);

  @override
  Future<Map<String, dynamic>> modelOptions() =>
      _dashboard.apiGet('$_base/model-options');

  @override
  Future<Map<String, dynamic>> moveTask(
    String id,
    String status, {
    String? summary,
  }) => _dashboard.apiPatch(
    '$_base/tasks/$id',
    body: {
      'status': status,
      if (summary != null && summary.trim().isNotEmpty)
        'summary': summary.trim(),
    },
  );

  @override
  Future<Map<String, dynamic>> addComment(String id, String body) =>
      _dashboard.apiPost(
        '$_base/tasks/$id/comments',
        body: {'body': body, 'author': 'ares'},
      );

  @override
  Future<Map<String, dynamic>> linkTasks(String parentId, String childId) =>
      _dashboard.apiPost(
        '$_base/links',
        body: {'parent_id': parentId, 'child_id': childId},
      );

  @override
  Future<Map<String, dynamic>> uploadAttachment(
    String taskId, {
    required String filename,
    required List<int> bytes,
  }) => _dashboard.apiUpload(
    '$_base/tasks/$taskId/attachments',
    filename: filename,
    bytes: bytes,
    field: 'file',
  );
}

/// Board state for one kanban board. The page starts and stops polling; the
/// model never notifies synchronously from a widget's initState.
class NgKanbanModel extends ChangeNotifier {
  NgKanbanModel(this.api);

  final NgKanbanApi api;

  NgKanbanBoard? _board;
  bool _loading = false;
  String? _error;
  Timer? _poll;
  bool _disposed = false;

  NgKanbanBoard? get board => _board;
  bool get loading => _loading;
  String? get error => _error;

  void startPolling() {
    if (_poll != null) return;
    unawaited(Future<void>.microtask(refresh));
    _poll = Timer.periodic(const Duration(seconds: 12), (_) {
      unawaited(refresh());
    });
  }

  void stopPolling() {
    _poll?.cancel();
    _poll = null;
  }

  Future<void> refresh() async {
    if (_disposed) return;
    if (_board == null) {
      _loading = true;
      notifyListeners();
    }
    try {
      final json = await api.board();
      if (_disposed) return;
      _board = NgKanbanBoard.fromJson(json);
      _error = null;
    } catch (e) {
      if (_disposed) return;
      _error = '$e';
    } finally {
      if (!_disposed) {
        _loading = false;
        notifyListeners();
      }
    }
  }

  /// Creates a card and files it in [placement]: triage is a create flag, and
  /// the other lanes are a follow-up patch when the derive differs.
  Future<NgKanbanTask> createTask({
    required String title,
    String? body,
    String? assignee,
    int priority = 0,
    String placement = 'ready',
    List<String> parentIds = const <String>[],
  }) async {
    final lane = ngKanbanPlacements.contains(placement) ? placement : 'ready';
    final json = await api.createTask({
      'title': title.trim(),
      if (body != null && body.trim().isNotEmpty) 'body': body.trim(),
      if (assignee != null && assignee.isNotEmpty) 'assignee': assignee,
      'priority': priority,
      'triage': lane == 'triage',
      if (parentIds.isNotEmpty) 'parents': parentIds,
    });
    var created = NgKanbanTask.fromJson(_map(json['task']));
    if (created.id.isNotEmpty && lane != 'triage' && created.status != lane) {
      await api.moveTask(created.id, lane);
      created = NgKanbanTask.fromJson({...created.raw, 'status': lane});
    }
    await refresh();
    return created;
  }

  /// Links an existing card as a child of [parentId]. Create cannot attach
  /// children, so the sheet links them after the card exists.
  Future<void> linkChild(String parentId, String childId) =>
      api.linkTasks(parentId, childId);

  /// Uploads a file to an existing card. Hermes stores attachments on their own
  /// endpoint, so this runs after the card is created.
  Future<void> uploadAttachment(
    String taskId, {
    required String filename,
    required List<int> bytes,
  }) => api.uploadAttachment(taskId, filename: filename, bytes: bytes);

  Future<NgKanbanDetail> loadDetail(String id) async {
    final json = await api.task(id);
    return NgKanbanDetail.fromJson(json);
  }

  Future<List<NgKanbanModelProvider>> loadModelOptions() async {
    final json = await api.modelOptions();
    return (json['providers'] as List? ?? const <dynamic>[])
        .whereType<Map>()
        .map((row) => NgKanbanModelProvider.fromJson(_map(row)))
        .where((row) => row.slug.isNotEmpty && row.models.isNotEmpty)
        .toList(growable: false);
  }

  /// ``assignee == null`` leaves the task untouched; an empty string clears it.
  Future<void> setAssignee(String id, String? assignee) async {
    if (assignee == null) return;
    await api.patchTask(id, {'assignee': assignee});
    await refresh();
  }

  /// Pins [model] on [provider] for this task; passing null clears the pin.
  Future<void> setModelOverride(
    String id, {
    String? model,
    String? provider,
  }) async {
    await api.patchTask(id, {
      if (model == null || model.isEmpty)
        'clear_model_override': true
      else ...{
        'model_override': model,
        if (provider != null && provider.isNotEmpty)
          'provider_override': provider,
      },
    });
    await refresh();
  }

  Future<void> moveTask(String id, String status, {String? summary}) async {
    await api.moveTask(id, status, summary: summary);
    await refresh();
  }

  Future<void> addComment(String id, String body) async {
    await api.addComment(id, body);
  }

  @override
  void dispose() {
    _disposed = true;
    stopPolling();
    super.dispose();
  }
}
