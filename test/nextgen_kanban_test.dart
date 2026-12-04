import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/nextgen/data/nextgen_kanban.dart';

class _FakeApi implements NgKanbanApi {
  final calls = <({String method, Map<String, dynamic> body})>[];

  Map<String, dynamic> boardJson = {
    'columns': [
      {
        'name': 'todo',
        'tasks': [
          {
            'id': 't1',
            'title': 'One',
            'status': 'todo',
            'assignee': 'sol',
            'priority': 2,
            'comment_count': 3,
            'progress': {'done': 1, 'total': 4},
            'latest_summary': 'in progress',
          },
        ],
      },
      {'name': 'done', 'tasks': []},
    ],
    'assignees': ['sol', 'nanox'],
    'now': 100,
  };

  Map<String, dynamic> detailJson = {
    'task': {'id': 't1', 'title': 'One', 'status': 'todo'},
    'comments': [
      {'author': 'deu', 'body': 'looks good', 'created_at': 5},
    ],
  };

  @override
  Future<Map<String, dynamic>> board() async {
    calls.add((method: 'board', body: <String, dynamic>{}));
    return boardJson;
  }

  @override
  Future<Map<String, dynamic>> task(String id) async {
    calls.add((method: 'task', body: {'id': id}));
    return detailJson;
  }

  @override
  Future<Map<String, dynamic>> createTask(Map<String, dynamic> body) async {
    calls.add((method: 'create', body: body));
    return {
      'task': {'id': 'new', 'title': body['title'], 'status': 'triage'},
    };
  }

  @override
  Future<Map<String, dynamic>> patchTask(
    String id,
    Map<String, dynamic> body,
  ) async {
    calls.add((method: 'patch', body: {'id': id, ...body}));
    return {
      'task': {'id': id, 'title': 'One', 'status': 'todo', ...body},
    };
  }

  @override
  Future<Map<String, dynamic>> modelOptions() async {
    calls.add((method: 'modelOptions', body: <String, dynamic>{}));
    return {
      'providers': [
        {
          'slug': 'nous',
          'label': 'Nous',
          'models': ['hermes-4', 'hermes-4-mini'],
        },
      ],
    };
  }

  @override
  Future<Map<String, dynamic>> moveTask(
    String id,
    String status, {
    String? summary,
  }) async {
    calls.add((
      method: 'move',
      body: {'id': id, 'status': status, 'summary': ?summary?.trim()},
    ));
    return {
      'task': {'id': id, 'title': 'One', 'status': status},
    };
  }

  @override
  Future<Map<String, dynamic>> addComment(String id, String body) async {
    calls.add((method: 'comment', body: {'id': id, 'body': body}));
    return {'ok': true};
  }

  @override
  Future<Map<String, dynamic>> linkTasks(
    String parentId,
    String childId,
  ) async {
    calls.add((
      method: 'link',
      body: {'parent_id': parentId, 'child_id': childId},
    ));
    return {'ok': true};
  }

  @override
  Future<Map<String, dynamic>> uploadAttachment(
    String taskId, {
    required String filename,
    required List<int> bytes,
  }) async {
    calls.add((
      method: 'attach',
      body: {'id': taskId, 'filename': filename, 'bytes': bytes.length},
    ));
    return {'ok': true};
  }
}

void main() {
  test('board parses workflow lanes in order and keeps card fields', () {
    final board = NgKanbanBoard.fromJson({
      'columns': [
        {'name': 'done', 'tasks': []},
        {
          'name': 'todo',
          'tasks': [
            {
              'id': 't1',
              'title': 'One',
              'status': 'todo',
              'assignee': 'sol',
              'priority': 2,
              'comment_count': 3,
              'progress': {'done': 1, 'total': 4},
              'latest_summary': 'in progress',
            },
          ],
        },
      ],
      'assignees': ['sol'],
    });

    expect(board.columns.map((c) => c.name), ngKanbanStatuses);
    expect(board.columnCount('todo'), 1);
    expect(board.columnCount('done'), 0);
    final task = board.columns.firstWhere((c) => c.name == 'todo').tasks.single;
    expect(task.title, 'One');
    expect(task.assignee, 'sol');
    expect(task.priority, 2);
    expect(task.commentCount, 3);
    expect(task.progress, '1/4');
    expect(task.latestSummary, 'in progress');
    expect(board.assignees, ['sol']);
  });

  test('manual moves never target worker-owned lanes', () {
    expect(ngKanbanCanMove('todo', 'ready'), isTrue);
    expect(ngKanbanCanMove('triage', 'blocked'), isFalse);
    expect(ngKanbanCanMove('ready', 'running'), isFalse);
    expect(ngKanbanCanMove('blocked', 'review'), isFalse);
    expect(ngKanbanCanMove('review', 'todo'), isTrue);
    expect(ngKanbanCanMove('done', 'done'), isFalse);
    expect(ngKanbanMoveTargets('review'), ['triage', 'todo', 'ready', 'done']);
  });

  test('create, move and comment hit the REST shapes', () async {
    final api = _FakeApi();
    final model = NgKanbanModel(api);
    addTearDown(model.dispose);

    await model.createTask(title: '  Ship it  ', priority: 1, placement: 'triage');
    await model.moveTask('t1', 'ready');
    await model.addComment('t1', 'ping');

    final create = api.calls.firstWhere((c) => c.method == 'create').body;
    expect(create['title'], 'Ship it');
    expect(create['priority'], 1);
    expect(create['triage'], isTrue);
    expect(create.containsKey('body'), isFalse);
    expect(create.containsKey('assignee'), isFalse);
    final move = api.calls.firstWhere((c) => c.method == 'move').body;
    expect(move, {'id': 't1', 'status': 'ready'});
    final comment = api.calls.firstWhere((c) => c.method == 'comment').body;
    expect(comment, {'id': 't1', 'body': 'ping'});
    expect(model.board, isNotNull);
  });

  test('create files the card in the chosen lane', () async {
    final api = _FakeApi();
    final model = NgKanbanModel(api);
    addTearDown(model.dispose);

    await model.createTask(title: 'Later', placement: 'todo');

    final create = api.calls.firstWhere((c) => c.method == 'create').body;
    expect(create['triage'], isFalse);
    final move = api.calls.where((c) => c.method == 'move').single.body;
    expect(move, {'id': 'new', 'status': 'todo'});
  });

  test('parents ride on create; children and files link afterwards', () async {
    final api = _FakeApi();
    final model = NgKanbanModel(api);
    addTearDown(model.dispose);

    final task = await model.createTask(
      title: 'Child',
      placement: 'todo',
      parentIds: const ['p1'],
    );
    await model.linkChild(task.id, 'c1');
    await model.uploadAttachment(task.id, filename: 'a.txt', bytes: [1, 2, 3]);

    final create = api.calls.firstWhere((c) => c.method == 'create').body;
    expect(create['parents'], ['p1']);
    final link = api.calls.firstWhere((c) => c.method == 'link').body;
    expect(link, {'parent_id': 'new', 'child_id': 'c1'});
    final attach = api.calls.firstWhere((c) => c.method == 'attach').body;
    expect(attach['id'], 'new');
    expect(attach['filename'], 'a.txt');
    expect(attach['bytes'], 3);
  });

  test('a completion note rides on the move to done', () async {
    final api = _FakeApi();
    final model = NgKanbanModel(api);
    addTearDown(model.dispose);

    await model.moveTask('t1', 'done', summary: '  shipped the fix  ');

    final move = api.calls.firstWhere((c) => c.method == 'move').body;
    expect(move, {
      'id': 't1',
      'status': 'done',
      'summary': 'shipped the fix',
    });
  });

  test('task edit patches assignee and model override', () async {
    final api = _FakeApi();
    final model = NgKanbanModel(api);
    addTearDown(model.dispose);

    await model.setAssignee('t1', 'researcher');
    await model.setModelOverride('t1', model: 'hermes-4', provider: 'nous');

    expect(api.calls.where((c) => c.method == 'patch').map((c) => c.body), [
      {'id': 't1', 'assignee': 'researcher'},
      {'id': 't1', 'model_override': 'hermes-4', 'provider_override': 'nous'},
    ]);
  });

  test('clearing a model override uses the clear flag', () async {
    final api = _FakeApi();
    final model = NgKanbanModel(api);
    addTearDown(model.dispose);

    await model.setModelOverride('t1', model: null);

    final patch = api.calls.singleWhere((c) => c.method == 'patch').body;
    expect(patch, {'id': 't1', 'clear_model_override': true});
  });

  test('model options parse providers', () async {
    final api = _FakeApi();
    final model = NgKanbanModel(api);
    addTearDown(model.dispose);

    final providers = await model.loadModelOptions();

    expect(providers.single.slug, 'nous');
    expect(providers.single.label, 'Nous');
    expect(providers.single.models, ['hermes-4', 'hermes-4-mini']);
  });

  test('blocked detail surfaces the event reason', () {
    final detail = NgKanbanDetail.fromJson({
      'task': {'id': 't1', 'title': 'One', 'status': 'blocked'},
      'comments': const [],
      'events': [
        {
          'kind': 'blocked',
          'payload': {'reason': 'waiting on credentials'},
          'created_at': 9,
        },
      ],
    });
    expect(detail.blockReason, 'waiting on credentials');
  });

  test('detail parses comments', () async {
    final api = _FakeApi();
    final model = NgKanbanModel(api);
    addTearDown(model.dispose);

    final detail = await model.loadDetail('t1');
    expect(detail.task.id, 't1');
    expect(detail.comments.single.author, 'deu');
    expect(detail.comments.single.body, 'looks good');
    expect(detail.comments.single.createdAt, 5);
  });
}
