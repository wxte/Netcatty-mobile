import 'package:flutter_test/flutter_test.dart';
import 'package:netcatty_mobile/application/ai_session_directory.dart';
import 'package:netcatty_mobile/domain/models/host.dart';
import 'package:netcatty_mobile/infrastructure/ai/ai_terminal_group.dart';
import 'package:netcatty_mobile/infrastructure/ssh/ssh_service.dart';
import 'package:xterm2/xterm.dart';

ActiveTerminalSession tab(String id, {String? label}) => ActiveTerminalSession(
      id: id,
      host: HostProfile.create(
        id: 'host-$id',
        label: label ?? id,
        hostname: '$id.example.invalid',
        username: 'operator',
      ),
      terminal: Terminal(),
      verifyHostKey: (_, __, ___) async => true,
      keyboardInteractive: null,
    );

void main() {
  test('same-host tabs stay pinned through reorder and replacement', () {
    final first = tab('same'), second = tab('same'), extra = tab('extra');
    second.terminal.write('second tab');
    var sessions = [second, first, extra];
    final directory = AiSessionDirectory(first, () => sessions);
    final targets = directory.available();
    expect(targets.map((t) => t.alias), ['T1', 'T2', 'T3']);
    expect(targets[1].readTerminal(), 'second tab');
    sessions = [extra, second, first];
    expect(directory.available().map((t) => t.alias), ['T1', 'T3', 'T2']);
    final sent = <String>[];
    first.terminal.onOutput = (_) => fail('wrong tab');
    second.terminal.onOutput = sent.add;
    directory.send(targets[1], 'pwd', false);
    expect(sent, ['pwd']);
    sessions[1] = tab('same');
    expect(directory.available().map((t) => t.alias), ['T1', 'T3', 'T4']);
    expect(targets[1].isConnected(), isFalse);
    expect(targets[1].readTerminal(), isEmpty);
    expect(() => directory.send(targets[1], 'pwd', true), throwsStateError);
    expect(sent, ['pwd']);
    sessions[1].connected = false;
    expect(directory.available().map((t) => t.alias), ['T1', 'T3']);
  });

  test('names map to stable aliases and ambiguous usernames stay private', () {
    final a = tab('Alpha', label: 'Source-East');
    final b = tab('Beta', label: 'B');
    final group =
        AiTerminalGroup(AiSessionDirectory(a, () => [a, b]).available());
    String mask(String text) =>
        group.filter(text, hideIdentity: true, redact: true);
    expect(mask('从source-east同步到Beta.example.invalid，B 对应 T2'),
        '从T1同步到T2，T2 对应 T2');
    expect(mask('Backup operator T1 token=secretValue'),
        'Backup [HOST] T1 token=[REDACTED]');
    expect(group.describe(true), isNot(contains('example.invalid')));
    expect(group.describe(false), contains('Beta.example.invalid'));
    expect(group.snapshot(mask), contains('[T1]'));
    expect(group.snapshot(mask), contains('[T2]'));
  });

  test('two sessions with the same label are not silently disambiguated', () {
    final a = tab('A', label: 'Shared');
    final b = tab('B', label: 'Shared');
    final group =
        AiTerminalGroup(AiSessionDirectory(a, () => [a, b]).available());
    expect(group.filter('shared T1 T2', hideIdentity: true, redact: true),
        '[HOST] T1 T2');
  });
}
