class NgProcess {
  const NgProcess({
    required this.id,
    required this.command,
    required this.cwd,
    this.pid,
    this.uptimeSeconds = 0,
    this.status = 'running',
  });

  final String id;
  final String command;
  final String cwd;
  final int? pid;
  final int uptimeSeconds;
  final String status;

  bool get live => status == 'running';

  String get label {
    for (final line in command.split('\n')) {
      final trimmed = line.trim();
      if (trimmed.isNotEmpty) return trimmed;
    }
    return id;
  }

  static NgProcess? parse(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['session_id']?.toString() ?? '';
    if (id.isEmpty) return null;
    return NgProcess(
      id: id,
      command: raw['command']?.toString() ?? '',
      cwd: raw['cwd']?.toString() ?? '',
      pid: int.tryParse(raw['pid']?.toString() ?? ''),
      uptimeSeconds: int.tryParse(raw['uptime_seconds']?.toString() ?? '') ?? 0,
      status: raw['status']?.toString() ?? 'running',
    );
  }

  static List<NgProcess> parseAll(Object? raw) {
    if (raw is! List) return const [];
    final out = <NgProcess>[];
    for (final row in raw) {
      final process = NgProcess.parse(row);
      if (process != null) out.add(process);
    }
    return out;
  }
}
