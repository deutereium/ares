import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/nextgen/data/process_info.dart';

void main() {
  test('parses a live shell from the process registry payload', () {
    final process = NgProcess.parse({
      'session_id': 'proc_123',
      'command': 'npm run dev\n',
      'cwd': '/home/serei/projects/ares',
      'pid': 4242,
      'uptime_seconds': 95,
      'status': 'running',
      'output_preview': 'ready',
    })!;
    expect(process.id, 'proc_123');
    expect(process.label, 'npm run dev');
    expect(process.pid, 4242);
    expect(process.uptimeSeconds, 95);
    expect(process.live, isTrue);
  });

  test(
    'drops rows without an id and keeps exited ones out of the live set',
    () {
      final processes = NgProcess.parseAll([
        {'session_id': 'a', 'command': 'sleep 1', 'status': 'running'},
        {'session_id': 'b', 'command': 'done', 'status': 'exited'},
        {'command': 'orphan'},
        'not a map',
      ]);
      expect(processes.map((p) => p.id), ['a', 'b']);
      expect(processes[0].live, isTrue);
      expect(processes[1].live, isFalse);
    },
  );

  test('a blank command falls back to the process id', () {
    final process = NgProcess.parse({
      'session_id': 'proc_9',
      'command': '  \n ',
      'status': 'running',
    })!;
    expect(process.label, 'proc_9');
  });
}
