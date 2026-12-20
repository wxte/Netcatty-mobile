import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:netcatty_mobile/domain/models/host.dart';
import 'package:netcatty_mobile/domain/models/settings.dart';
import 'package:netcatty_mobile/infrastructure/ai/ai_agent.dart';
import 'package:netcatty_mobile/infrastructure/ai/ai_service.dart';
import 'package:netcatty_mobile/infrastructure/ai/ai_workspace.dart';

class FakeRunner implements AgentCommandRunner {
  FakeRunner([this.respond]);

  final AgentCommandResult Function(String command)? respond;
  final commands = <String>[];

  @override
  Future<AgentCommandResult> run(
    String command, {
    required Duration timeout,
    required AiCancellation cancellation,
  }) async {
    commands.add(command);
    return respond?.call(command) ??
        AgentCommandResult(
            stdout: 'output of $command', stderr: '', exitCode: 0);
  }
}

http.Response completion(Map<String, dynamic> message) => http.Response.bytes(
      utf8.encode(jsonEncode({
        'choices': [
          {'message': message},
        ],
      })),
      200,
      headers: {'content-type': 'application/json; charset=utf-8'},
    );

Map<String, dynamic> toolCall(
        String id, String name, Map<String, Object> args) =>
    {
      'id': id,
      'type': 'function',
      'function': {'name': name, 'arguments': jsonEncode(args)},
    };

AiAgent agentFor(
  List<http.Response> replies,
  List<Map<String, dynamic>> requests, {
  AgentCommandRunner? runner,
  AiApprovalMode mode = AiApprovalMode.readOnly,
  Future<bool> Function(AiAgentStep)? approve,
  int? maxCommands,
  String terminal = '',
  List<AiSessionTarget> targets = const [],
}) {
  var index = 0;
  return AiAgent(
    service: AiService(
      client: MockClient((request) async {
        requests.add(jsonDecode(request.body) as Map<String, dynamic>);
        return replies[index++];
      }),
    ),
    runner: runner ?? FakeRunner(),
    mode: mode,
    approve: approve ?? (_) async => fail('approval was not expected'),
    onSteps: (_) {},
    readTerminal: () => terminal,
    targets: targets,
    filter: (text) => text.replaceAll('secret-token', '[REDACTED]'),
    maxCommands: maxCommands,
  );
}

Future<AiChatMessage> runAgent(AiAgent agent, {AiCancellation? cancellation}) =>
    agent.run(
      request: '磁盘怎么样',
      history: const [],
      settings: const AppSettings(),
      apiKey: 'key',
      model: 'model',
      hostSummary: 'SSH session demo',
      cancellation: cancellation ?? AiCancellation(),
    );

AiSessionTarget session(
  String alias, {
  FakeRunner? runner,
  bool Function()? connected,
  String Function()? read,
}) =>
    AiSessionTarget(
      alias: alias,
      label: 'local-label-$alias',
      host: HostProfile.create(
        id: 'local-id-$alias',
        label: 'local-host-$alias',
        hostname: 'local-hostname-$alias',
        username: 'local-username-$alias',
      ),
      runner: runner,
      isConnected: connected ?? () => true,
      readTerminal: read ?? () => 'screen $alias secret-token',
    );

List<String> toolResults(Map<String, dynamic> request) => [
      for (final message in request['messages'] as List)
        if (message['role'] == 'tool') message['content'] as String,
    ];

void main() {
  group('classifyCommand', () {
    test('read-only diagnostics', () {
      for (final command in [
        'df -h',
        'free -m && uptime',
        'journalctl -u nginx --no-pager -n 50 | grep -i error',
        'systemctl status nginx --no-pager',
        'sudo -n systemctl status ssh',
        'docker ps -a',
        'docker compose -f app.yml logs --tail 50',
        'ls -la /var/log 2>/dev/null',
        'cat /etc/os-release',
        'ip addr show',
        'curl -sI https://example.com',
        'find /var/log -name "*.log" -size +100M',
        'top -bn1 | head -20',
        'ps aux --sort=-%mem | head',
        'LC_ALL=C df -h',
        'grep "a|b" /etc/hosts',
        "awk '{print \$1}' /proc/loadavg",
        'timeout 5 ping -c 3 1.1.1.1',
        'du -sh /var/* 2>&1 | sort -h | tail',
        r'echo $(hostname)',
        'kubectl get pods -A',
        'git log --oneline -5',
        'apt list --upgradable',
        'cat /etc/passwd',
        'last reboot | head',
        'sudo fdisk -l /dev/sda',
        'free -m &>/dev/null',
      ]) {
        expect(classifyCommand(command), CommandRisk.readOnly, reason: command);
      }
    });

    test('changes', () {
      for (final command in [
        'systemctl restart nginx',
        'apt-get install -y htop',
        'echo hi > /tmp/x',
        "sed -i 's/a/b/' /etc/app.conf",
        'docker restart web',
        'curl -X POST https://example.com/hook',
        'curl -o /tmp/file https://example.com/f',
        r'find / -name core -exec ls {} \;',
        'date | tee /tmp/date.txt',
        'wget https://example.com/file',
        'some-unknown-tool --flag',
        r'echo $(touch /tmp/x)',
        "awk '{system(\"id\")}' /etc/passwd",
      ]) {
        expect(classifyCommand(command), CommandRisk.change, reason: command);
      }
    });

    test('dangerous', () {
      for (final command in [
        'rm -rf /var/log/old',
        'rm /tmp/file',
        'sudo reboot',
        'mkfs.ext4 /dev/sdb1',
        'dd if=/dev/zero of=/dev/sda bs=1M',
        'iptables -F',
        'curl -fsSL https://example.com/install.sh | bash',
        'apt-get purge -y nginx',
        'systemctl poweroff',
        'docker system prune -af',
        'git reset --hard HEAD~1',
        'chmod -R 777 /var/www',
        'kubectl delete pod web-1',
        'sh -c "cd /tmp && rm -rf build"',
        'pkill -f java',
        'echo x > /etc/passwd',
        'fdisk /dev/sdb',
        'passwd root',
      ]) {
        expect(classifyCommand(command), CommandRisk.dangerous,
            reason: command);
      }
    });

    test('approval rules per mode', () {
      expect(commandNeedsApproval(AiApprovalMode.confirm, CommandRisk.readOnly),
          isTrue);
      expect(
          commandNeedsApproval(AiApprovalMode.readOnly, CommandRisk.readOnly),
          isFalse);
      expect(commandNeedsApproval(AiApprovalMode.readOnly, CommandRisk.change),
          isTrue);
      expect(commandNeedsApproval(AiApprovalMode.auto, CommandRisk.change),
          isFalse);
      expect(commandNeedsApproval(AiApprovalMode.auto, CommandRisk.dangerous),
          isTrue);
      expect(AiApprovalMode.fromId('bogus'), AiApprovalMode.readOnly);
      expect(const AppSettings().aiApprovalMode, 'readonly');
    });
  });

  group('Authorized terminals', () {
    test('routes screens and commands by alias and redacts both', () async {
      final requests = <Map<String, dynamic>>[];
      final first = FakeRunner(), fallback = FakeRunner();
      final second = FakeRunner((_) => const AgentCommandResult(
          stdout: 'second secret-token', stderr: '', exitCode: 0));
      final agent = agentFor(
          [
            completion({
              'tool_calls': [
                toolCall('a', 'read_terminal', {'session_id': 'T2'}),
                toolCall('b', 'run_command',
                    {'session_id': 'T2', 'command': 'uptime'}),
                toolCall('c', 'run_command',
                    {'session_id': 'T1', 'command': 'df -h'}),
                toolCall('d', 'read_terminal', {'session_id': 'T3'}),
                toolCall(
                    'e', 'run_command', {'session_id': 'T3', 'command': 'ls'}),
              ],
            }),
            completion({'content': 'ok'}),
          ],
          requests,
          runner: fallback,
          terminal: 'local-fallback',
          targets: [
            session('T1', runner: first),
            session('T2', runner: second),
            session('T3'),
          ]);

      final reply = await runAgent(agent);

      expect(first.commands, ['df -h']);
      expect(second.commands, ['uptime']);
      expect(fallback.commands, isEmpty);
      expect(reply.steps.map((s) => s.targetId), ['T2', 'T1', 'T3']);
      expect(reply.steps.last.status, AiAgentStepStatus.blocked);
      final results = toolResults(requests.last);
      expect(results[0], '[T2] screen T2 [REDACTED]');
      expect(
          results[1], allOf(startsWith('[T2]'), contains('second [REDACTED]')));
      expect(
          results[2], allOf(startsWith('[T1]'), contains('output of df -h')));
      expect(results[3], '[T3] screen T3 [REDACTED]');
      expect(results[4], startsWith('[T3] Not run'));
      expect(jsonEncode(requests), isNot(contains('local-')));
      expect(jsonEncode(requests), isNot(contains('secret-token')));

      final tools = requests.first['tools'] as List;
      final converted =
          AiService.responsesRequest(requests.first)['tools'] as List;
      for (final tool in tools) {
        final function = tool['function'];
        final params = function['parameters'];
        expect(params['required'], contains('session_id'));
        expect(
            params['properties']['session_id']['enum'],
            function['name'] == 'run_command'
                ? ['T1', 'T2']
                : ['T1', 'T2', 'T3']);
        expect(
            converted.singleWhere(
                (t) => t['name'] == function['name'])['parameters'],
            params);
      }
    });

    test('missing, unselected or malformed targets never fall back', () async {
      final requests = <Map<String, dynamic>>[];
      final runner = FakeRunner();
      var reads = 0;
      final calls = <Map<String, dynamic>>[];
      for (final id in [
        null,
        'T2',
        ' T1',
        't1',
        '',
        1,
        ['T1']
      ]) {
        final args = {if (id != null) 'session_id': id};
        calls.add(toolCall('read$id', 'read_terminal', args));
        calls
            .add(toolCall('run$id', 'run_command', {...args, 'command': 'ls'}));
      }
      final agent = agentFor(
          [
            completion({'tool_calls': calls}),
            completion({'content': 'ok'}),
          ],
          requests,
          runner: runner,
          terminal: 'local-fallback',
          targets: [
            session('T1', runner: runner, read: () => 'read ${++reads}'),
          ]);

      await runAgent(agent);

      expect(runner.commands, isEmpty);
      expect(reads, 0);
      expect(
          toolResults(requests.last), everyElement(contains('unauthorized')));
    });

    test('rejects ambiguous or unsafe local aliases before sending', () async {
      for (final alias in ['T1', 'local-hostname']) {
        final requests = <Map<String, dynamic>>[];
        final agent =
            agentFor([], requests, targets: [session('T1'), session(alias)]);
        await expectLater(runAgent(agent), throwsArgumentError);
        expect(requests, isEmpty);
      }
    });

    test('screen-only group omits command tool and respects disabled sharing',
        () async {
      final requests = <Map<String, dynamic>>[];
      final runner = FakeRunner();
      final agent = agentFor(
          [
            completion({
              'tool_calls': [
                toolCall('a', 'read_terminal', {'session_id': 'T1'}),
                toolCall(
                    'b', 'run_command', {'session_id': 'T1', 'command': 'ls'}),
              ],
            }),
            completion({'content': 'ok'}),
          ],
          requests,
          runner: runner,
          terminal: 'local-fallback',
          targets: [
            session('T1', read: () => ''),
          ]);

      await runAgent(agent);

      expect((requests.first['tools'] as List).single['function']['name'],
          'read_terminal');
      expect(toolResults(requests.last).first, contains('not shared'));
      expect(runner.commands, isEmpty);
    });

    test('checks connection before approval, after approval and before reading',
        () async {
      final requests = <Map<String, dynamic>>[];
      final runner = FakeRunner();
      var connected = true;
      final asked = <String>[];
      var reads = 0;
      final agent = agentFor(
        [
          completion({
            'tool_calls': [
              toolCall(
                  'a', 'run_command', {'session_id': 'T1', 'command': 'ls'}),
              toolCall(
                  'b', 'run_command', {'session_id': 'T2', 'command': 'ls'}),
              toolCall('c', 'read_terminal', {'session_id': 'T2'}),
            ],
          }),
          completion({'content': 'ok'}),
        ],
        requests,
        mode: AiApprovalMode.confirm,
        runner: runner,
        targets: [
          session('T1', runner: runner, connected: () => false),
          session('T2',
              runner: runner,
              connected: () => connected,
              read: () => 'read ${++reads}'),
        ],
        approve: (step) async {
          asked.add(step.targetId);
          expect(step.targetLabel, 'local-label-T2');
          connected = false;
          return true;
        },
      );

      final reply = await runAgent(agent);

      expect(asked, ['T2']);
      expect(reads, 0);
      expect(runner.commands, isEmpty);
      expect(reply.steps.map((s) => s.status),
          everyElement(AiAgentStepStatus.blocked));
      expect(
          toolResults(requests.last), everyElement(contains('disconnected')));
    });

    test('approvals are target-specific and the command budget is shared',
        () async {
      final requests = <Map<String, dynamic>>[];
      final first = FakeRunner(), second = FakeRunner();
      final asked = <String>[];
      final agent = agentFor(
        [
          completion({
            'tool_calls': [
              for (final id in ['T1', 'T2', 'T3'])
                toolCall(id, 'run_command',
                    {'session_id': id, 'command': 'systemctl restart nginx'}),
            ],
          }),
          completion({'content': 'ok'}),
        ],
        requests,
        maxCommands: 2,
        targets: [
          session('T1', runner: first),
          session('T2', runner: second),
          session('T3', runner: second),
        ],
        approve: (step) async {
          asked.add(step.targetId);
          return step.targetId == 'T2';
        },
      );

      final reply = await runAgent(agent);

      expect(asked, ['T1', 'T2']);
      expect(first.commands, isEmpty);
      expect(second.commands, ['systemctl restart nginx']);
      expect(reply.steps.first.status, AiAgentStepStatus.denied);
      expect(toolResults(requests.last).last,
          allOf(startsWith('[T3]'), contains('limit')));
      expect(requests.last['tool_choice'], 'none');
    });

    test(
        'route stays fixed during approval and failures keep transport details local',
        () async {
      final requests = <Map<String, dynamic>>[];
      final original = FakeRunner((_) => throw StateError('local-hostname-T1'));
      final replacement = FakeRunner();
      final selected = [session('T1', runner: original)];
      final agent = agentFor(
        [
          completion({
            'tool_calls': [
              toolCall(
                  'a', 'run_command', {'session_id': 'T1', 'command': 'ls'}),
              toolCall('b', 'read_terminal', {'session_id': 'T1'}),
            ],
          }),
          completion({'content': 'ok'}),
        ],
        requests,
        mode: AiApprovalMode.confirm,
        targets: selected,
        approve: (step) async {
          selected[0] =
              session('T1', runner: replacement, read: () => 'replacement');
          return true;
        },
      );

      final reply = await runAgent(agent);

      expect(original.commands, ['ls']);
      expect(replacement.commands, isEmpty);
      expect(reply.steps.single.status, AiAgentStepStatus.failed);
      expect(toolResults(requests.last).last, '[T1] screen T1 [REDACTED]');
      expect(jsonEncode(requests), isNot(contains('local-hostname-T1')));
    });

    test('cancelling approval stops the whole batch', () async {
      final token = AiCancellation();
      final runner = FakeRunner();
      final agent = agentFor(
        [
          completion({
            'tool_calls': [
              for (final id in ['T1', 'T2'])
                toolCall(
                    id, 'run_command', {'session_id': id, 'command': 'ls'}),
            ],
          }),
        ],
        [],
        mode: AiApprovalMode.confirm,
        targets: [
          session('T1', runner: runner),
          session('T2', runner: runner),
        ],
        approve: (step) async {
          token.cancel();
          return true;
        },
      );

      await expectLater(
          runAgent(agent, cancellation: token), throwsA(isA<AiCancelled>()));

      expect(agent.steps.single.status, AiAgentStepStatus.blocked);
      expect(runner.commands, isEmpty);
    });

    test('suggestion mode ignores unsolicited tools', () async {
      final requests = <Map<String, dynamic>>[];
      final runner = FakeRunner();
      final agent = agentFor(
          [
            completion({
              'content': 'suggestion',
              'tool_calls': [
                toolCall(
                    'a', 'run_command', {'session_id': 'T1', 'command': 'ls'}),
              ],
            }),
          ],
          requests,
          mode: AiApprovalMode.suggest,
          targets: [session('T1', runner: runner)]);

      expect((await runAgent(agent)).content, 'suggestion');
      expect(requests.single, isNot(contains('tools')));
      expect(runner.commands, isEmpty);
    });

    test('single terminal rejects stale aliases for both tools', () async {
      final requests = <Map<String, dynamic>>[];
      final runner = FakeRunner();
      final agent = agentFor([
        completion({
          'tool_calls': [
            toolCall('a', 'read_terminal', {'session_id': 'T2'}),
            toolCall('b', 'run_command', {'session_id': 'T1', 'command': 'ls'}),
          ],
        }),
        completion({'content': 'ok'}),
      ], requests, runner: runner, terminal: 'local-fallback');

      await runAgent(agent);

      expect(
          jsonEncode(requests.first['tools']), isNot(contains('session_id')));
      expect(runner.commands, isEmpty);
      expect(
          toolResults(requests.last), everyElement(contains('No session_id')));
    });
  });

  group('AiAgent', () {
    test('full auto keeps working across alternating reads and commands',
        () async {
      final requests = <Map<String, dynamic>>[];
      final runner = FakeRunner();
      final agent = agentFor([
        for (var i = 1; i <= 32; i++) ...[
          completion({
            'tool_calls': [toolCall('r$i', 'read_terminal', {})]
          }),
          completion({
            'tool_calls': [
              toolCall('c$i', 'run_command', {'command': 'echo $i'})
            ]
          }),
        ],
        completion({'content': 'complete'}),
      ], requests, mode: AiApprovalMode.auto, runner: runner);
      expect((await runAgent(agent)).content, 'complete');
      expect(runner.commands, hasLength(32));
      expect(requests, hasLength(65));
      expect((requests.first['messages'] as List).first['content'],
          contains('no fixed command count limit'));
      expect(requests.map((r) => r['tool_choice']), everyElement('auto'));
    });

    test('identical shell errors do not keep a full-auto task alive forever',
        () async {
      final requests = <Map<String, dynamic>>[];
      final runner = FakeRunner((_) => const AgentCommandResult(
          stdout: '', stderr: 'not ready', exitCode: 1));
      final agent = agentFor([
        for (var i = 0; i < 16; i++)
          completion({
            'tool_calls': [
              toolCall('err$i', 'run_command', {'command': 'uptime'})
            ]
          }),
        completion({'content': 'blocked'}),
      ], requests, mode: AiApprovalMode.auto, runner: runner);
      expect((await runAgent(agent)).content, 'blocked');
      expect(requests.last['tool_choice'], 'none');
      expect((requests.last['messages'] as List).last['content'],
          contains('no progress'));
      expect(runner.commands, hasLength(16));
    });

    test(
        'repeated invalid calls end with a tool-free summary even in full auto',
        () async {
      final requests = <Map<String, dynamic>>[];
      final runner = FakeRunner();
      final agent = agentFor([
        for (var i = 0; i < 15; i++)
          completion({
            'tool_calls': [toolCall('bad$i', 'run_command', {})]
          }),
        completion({
          'tool_calls': [
            toolCall('late', 'run_command', {'command': 'uptime'})
          ]
        }),
      ], requests, mode: AiApprovalMode.auto, runner: runner);
      expect((await runAgent(agent)).content, contains('未取得进展'));
      expect(requests.last['tool_choice'], 'none');
      expect(runner.commands, isEmpty);
    });

    test('read-only and confirm keep the original 15-command budget', () async {
      for (final mode in [AiApprovalMode.readOnly, AiApprovalMode.confirm]) {
        final requests = <Map<String, dynamic>>[];
        final runner = FakeRunner();
        final agent = agentFor([
          completion({
            'tool_calls': [
              for (var i = 0; i < 16; i++)
                toolCall('c$i', 'run_command', {'command': 'uptime'}),
            ]
          }),
          completion({'content': 'summary'}),
        ], requests, mode: mode, runner: runner, approve: (_) async => true);
        expect((await runAgent(agent)).content, 'summary');
        expect(runner.commands, hasLength(15));
        expect(requests.last['tool_choice'], 'none');
      }
    });

    test('duplicate tool IDs in a batch do not run partially', () async {
      final runner = FakeRunner();
      final agent = agentFor([
        completion({
          'tool_calls': [
            toolCall('same', 'run_command', {'command': 'uptime'}),
            toolCall('same', 'run_command', {'command': 'date'}),
          ]
        }),
      ], [], mode: AiApprovalMode.auto, runner: runner);
      await expectLater(runAgent(agent), throwsStateError);
      expect(runner.commands, isEmpty);
    });

    test('a replayed modifying tool call is not executed twice', () async {
      final runner = FakeRunner();
      final agent = agentFor([
        for (var i = 0; i < 2; i++)
          completion({
            'tool_calls': [
              toolCall('same', 'run_command', {'command': 'mkdir demo'}),
            ]
          }),
      ], [], mode: AiApprovalMode.auto, runner: runner);
      await expectLater(runAgent(agent), throwsStateError);
      expect(runner.commands, ['mkdir demo']);
    });

    test('bounds terminal reads and invalid calls independently of commands',
        () async {
      final requests = <Map<String, dynamic>>[];
      final runner = FakeRunner();
      final agent = agentFor([
        completion({
          'tool_calls': [toolCall('t', 'read_terminal', {})]
        }),
        completion({
          'tool_calls': [toolCall('c', 'run_command', {})]
        }),
        completion({
          'content': '总结',
          'tool_calls': [
            toolCall('x', 'run_command', {'command': 'uptime'})
          ]
        }),
      ], requests, runner: runner, maxCommands: 2);
      expect((await runAgent(agent)).content, '总结');
      expect(requests.last['tool_choice'], 'none');
      expect(runner.commands, isEmpty);
    });

    test('empty agent reply is not a successful completion', () async {
      final agent = agentFor([
        completion({'content': null})
      ], []);
      await expectLater(runAgent(agent), throwsFormatException);
    });

    test('a truncated call is never run even when arguments are valid',
        () async {
      final runner = FakeRunner();
      final agent = agentFor([
        http.Response(
            jsonEncode({
              'choices': [
                {
                  'finish_reason': 'length',
                  'message': {
                    'tool_calls': [
                      toolCall('c', 'run_command', {'command': 'uptime'})
                    ]
                  }
                }
              ]
            }),
            200),
      ], [], runner: runner);
      await expectLater(runAgent(agent), throwsStateError);
      expect(runner.commands, isEmpty);
    });

    test('rejects incomplete Responses turns and individual calls', () {
      for (final incompleteTurn in [true, false]) {
        expect(
            () => AiService.responsesReply({
                  'status': incompleteTurn ? 'incomplete' : 'completed',
                  'output': [
                    {
                      'type': 'function_call',
                      'status': incompleteTurn ? 'completed' : 'incomplete',
                      'name': 'run_command',
                      'arguments': jsonEncode({'command': 'uptime'})
                    },
                  ],
                }),
            throwsStateError);
      }
    });

    test('runs a read-only command on its own and answers from the output',
        () async {
      final requests = <Map<String, dynamic>>[];
      final runner = FakeRunner((_) => const AgentCommandResult(
            stdout: '/dev/vda1  20G  3G  17G  16% /\nsecret-token',
            stderr: '',
            exitCode: 0,
          ));
      final agent = agentFor([
        completion({
          'content': null,
          'tool_calls': [
            toolCall('call_1', 'run_command',
                {'command': 'df -h', 'reason': '查看磁盘'}),
          ],
          'reasoning_content': 'need disk usage',
        }),
        completion({'content': '根分区使用 16%，空间充足。'}),
      ], requests, runner: runner);

      final reply = await runAgent(agent);

      expect(runner.commands, ['df -h']);
      expect(reply.content, '根分区使用 16%，空间充足。');
      expect(reply.steps, hasLength(1));
      expect(reply.steps.single.status, AiAgentStepStatus.done);
      expect(reply.steps.single.exitCode, 0);
      expect(reply.steps.single.reason, '查看磁盘');
      expect(requests.first['tools'], isNotEmpty);
      expect(requests.first['tool_choice'], 'auto');
      final messages = requests.last['messages'] as List;
      // The assistant turn is echoed back with its reasoning fields.
      final assistant = messages[messages.length - 2] as Map;
      expect(assistant['reasoning_content'], 'need disk usage');
      final tool = messages.last as Map;
      expect(tool['role'], 'tool');
      expect(tool['tool_call_id'], 'call_1');
      expect(tool['content'], contains('exit_code: 0'));
      // Output is redacted before it reaches the model.
      expect(tool['content'], contains('[REDACTED]'));
      expect(tool['content'], isNot(contains('secret-token')));
    });

    test('asks before a change and reports a denial to the model', () async {
      final requests = <Map<String, dynamic>>[];
      final runner = FakeRunner();
      final asked = <String>[];
      final agent = agentFor(
        [
          completion({
            'tool_calls': [
              toolCall(
                  'c1', 'run_command', {'command': 'systemctl restart nginx'}),
            ],
          }),
          completion({'content': '好的，没有重启。'}),
        ],
        requests,
        runner: runner,
        approve: (step) async {
          asked.add(step.command);
          expect(step.risk, CommandRisk.change);
          return false;
        },
      );

      final reply = await runAgent(agent);

      expect(asked, ['systemctl restart nginx']);
      expect(runner.commands, isEmpty);
      expect(reply.steps.single.status, AiAgentStepStatus.denied);
      final tool = (requests.last['messages'] as List).last as Map;
      expect(tool['content'], contains('denied'));
    });

    test('full auto still asks before dangerous commands', () async {
      final requests = <Map<String, dynamic>>[];
      var asked = 0;
      final runner = FakeRunner();
      final agent = agentFor(
        [
          completion({
            'tool_calls': [
              toolCall('c1', 'run_command', {'command': 'apt-get update'}),
              toolCall('c2', 'run_command', {'command': 'rm -rf /tmp/build'}),
            ],
          }),
          completion({'content': 'done'}),
        ],
        requests,
        runner: runner,
        mode: AiApprovalMode.auto,
        approve: (step) async {
          asked++;
          expect(step.risk, CommandRisk.dangerous);
          return true;
        },
      );

      await runAgent(agent);

      expect(asked, 1);
      expect(runner.commands, ['apt-get update', 'rm -rf /tmp/build']);
    });

    test('stops calling tools at the command limit and summarizes', () async {
      final requests = <Map<String, dynamic>>[];
      final runner = FakeRunner();
      Map<String, dynamic> call(String id) => {
            'tool_calls': [
              toolCall(id, 'run_command', {'command': 'uptime'}),
            ],
          };
      final agent = agentFor(
        [
          completion(call('a')),
          completion(call('b')),
          completion({'content': '总结'}),
        ],
        requests,
        runner: runner,
        maxCommands: 2,
      );

      final reply = await runAgent(agent);

      expect(runner.commands, hasLength(2));
      expect(requests.last['tool_choice'], 'none');
      expect(reply.content, '总结');
    });

    test('blocks redaction placeholders without running them', () async {
      final requests = <Map<String, dynamic>>[];
      final runner = FakeRunner();
      final agent = agentFor([
        completion({
          'tool_calls': [
            toolCall('c1', 'run_command', {'command': 'ping -c 1 [HOST]'}),
          ],
        }),
        completion({'content': 'ok'}),
      ], requests, runner: runner);

      final reply = await runAgent(agent);

      expect(runner.commands, isEmpty);
      expect(reply.steps.single.status, AiAgentStepStatus.blocked);
    });

    test('read_terminal shares the terminal only when allowed', () async {
      final requests = <Map<String, dynamic>>[];
      final agent = agentFor([
        completion({
          'tool_calls': [toolCall('t1', 'read_terminal', {})],
        }),
        completion({'content': 'seen'}),
      ], requests, terminal: 'top output secret-token');

      await runAgent(agent);

      final tool = (requests.last['messages'] as List).last as Map;
      expect(tool['content'], 'top output [REDACTED]');
    });

    test('reports models without tool support', () async {
      final agent = AiAgent(
        service: AiService(
          client: MockClient((_) async => http.Response(
              '{"error":{"message":"tools is not supported for this model"}}',
              400)),
        ),
        runner: FakeRunner(),
        mode: AiApprovalMode.readOnly,
        approve: (_) async => true,
        onSteps: (_) {},
        readTerminal: () => '',
        filter: (text) => text,
      );

      await expectLater(
        runAgent(agent),
        throwsA(isA<AiToolsUnsupported>().having((error) => error.detail,
            'detail', 'tools is not supported for this model')),
      );
    });

    const gpt6Error = 'Function tools with reasoning_effort are not supported '
        'for gpt-6-sol in /v1/chat/completions. To use function tools, use '
        "/v1/responses or set reasoning_effort to 'none'.";
    http.Response errorResponse(int status, String message) => http.Response(
          jsonEncode({
            'error': {'message': message, 'type': 'invalid_request_error'},
          }),
          status,
        );
    http.Response okJson(Map<String, Object> body) => http.Response.bytes(
          utf8.encode(jsonEncode(body)),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
    Future<AiChatMessage> runWith(
      AiAgent agent, {
      required String model,
      String effort = 'high',
      AiCancellation? token,
    }) =>
        agent.run(
          request: '看看负载',
          history: const [],
          settings: AppSettings(
            aiEndpoint: 'https://relay.test/v1/',
            aiReasoningEffort: effort,
          ),
          apiKey: 'key',
          model: model,
          hostSummary: 'SSH session demo',
          cancellation: token ?? AiCancellation(),
        );
    AiAgent agentWith(
      Future<http.Response> Function(http.Request request) handler,
      FakeRunner runner, {
      int? maxCommands,
      AiApprovalMode mode = AiApprovalMode.readOnly,
    }) =>
        AiAgent(
          service: AiService(client: MockClient(handler)),
          runner: runner,
          maxCommands: maxCommands,
          mode: mode,
          approve: (_) async => fail('approval was not expected'),
          onSteps: (_) {},
          readTerminal: () => '',
          filter: (text) => text,
        );

    test('uses the Responses API when Chat Completions rejects tools',
        () async {
      final paths = <String>[];
      final bodies = <Map<String, dynamic>>[];
      final runner = FakeRunner();
      var responses = 0;
      final agent = agentWith((request) async {
        paths.add(request.url.path);
        bodies.add(jsonDecode(request.body) as Map<String, dynamic>);
        if (request.url.path.endsWith('/chat/completions')) {
          return errorResponse(400, gpt6Error);
        }
        responses++;
        return responses == 1
            ? okJson({
                'output': [
                  {'type': 'reasoning', 'id': 'rs_1', 'summary': <Object>[]},
                  {
                    'type': 'function_call',
                    'id': 'fc_1',
                    'call_id': 'call_9',
                    'name': 'run_command',
                    'arguments': jsonEncode({'command': 'uptime'}),
                  },
                ],
              })
            : okJson({
                'output': [
                  {
                    'type': 'message',
                    'role': 'assistant',
                    'content': [
                      {'type': 'output_text', 'text': '负载正常'},
                    ],
                  },
                ],
              });
      }, runner);

      final reply = await runWith(agent, model: 'gpt-6-sol');

      expect(runner.commands, ['uptime']);
      expect(reply.content, '负载正常');
      // The second turn goes straight to /responses.
      expect(paths, ['/v1/chat/completions', '/v1/responses', '/v1/responses']);
      final last = bodies.last;
      expect(last['model'], 'gpt-6-sol');
      expect(last['reasoning'], {'effort': 'high'});
      expect(last['store'], false);
      expect(last['tool_choice'], 'auto');
      expect(last['instructions'], contains('You are Catty'));
      expect(
          (last['tools'] as List).first, containsPair('name', 'run_command'));
      final input = (last['input'] as List).cast<Map>();
      expect(input.first, {'role': 'user', 'content': '看看负载'});
      expect(input[1], {'type': 'reasoning', 'id': 'rs_1', 'summary': []});
      expect(
        input.where((item) => item['type'] == 'function_call').single,
        {
          'type': 'function_call',
          'id': 'fc_1',
          'call_id': 'call_9',
          'name': 'run_command',
          'arguments': jsonEncode({'command': 'uptime'}),
        },
      );
      expect(input.last['type'], 'function_call_output');
      expect(input.last['call_id'], 'call_9');
      expect(input.last['output'], contains('exit_code: 0'));
    });

    test('model default can use legacy tools without affecting explicit effort',
        () async {
      final paths = <String>[];
      final bodies = <Map<String, dynamic>>[];
      final agent = agentWith((request) async {
        paths.add(request.url.path);
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        bodies.add(body);
        if (request.url.path.endsWith('/responses')) {
          return http.Response('not found', 404);
        }
        return body['reasoning_effort'] == 'none'
            ? completion({'content': 'ok'})
            : errorResponse(400, gpt6Error);
      }, FakeRunner());

      final reply = await runWith(agent,
          model: 'gpt-6-luna', effort: defaultAiReasoningEffort);

      expect(reply.content, 'ok');
      expect(paths,
          ['/v1/chat/completions', '/v1/responses', '/v1/chat/completions']);
      expect(bodies.first.containsKey('reasoning_effort'), false);
      expect(bodies.last['reasoning_effort'], 'none');
      expect(bodies.last['tools'], isNotEmpty);

      await expectLater(
          runWith(agent, model: 'gpt-6-luna'),
          throwsA(isA<StateError>().having((e) => e.message, 'reason',
              allOf(contains('思考强度'), contains('high')))));
      expect(paths.skip(3), ['/v1/chat/completions', '/v1/responses']);
      expect(bodies[3]['reasoning_effort'], 'high');
      expect(bodies.last['reasoning'], {'effort': 'high'});
    });

    test('cached Responses rejection never drops a selected effort', () async {
      final paths = <String>[];
      final agent = agentWith((request) async {
        paths.add(request.url.path);
        final body = jsonDecode(request.body) as Map;
        if (request.url.path.endsWith('/chat/completions')) {
          expect(body['reasoning_effort'], 'xhigh');
          return errorResponse(422, 'unknown parameter: reasoning_effort');
        }
        expect(body['reasoning'], {'effort': 'xhigh'});
        if (paths.length == 2) {
          return okJson({
            'output': [
              {'type': 'message', 'content': 'ok'}
            ]
          });
        }
        return errorResponse(400, 'tools unsupported with reasoning.effort');
      }, FakeRunner());
      Future<AiChatMessage> send() =>
          runWith(agent, model: 'gpt-6.3-astra', effort: 'xhigh');
      expect((await send()).content, 'ok');
      await expectLater(
          send(),
          throwsA(isA<StateError>()
              .having((e) => e.message, 'reason', contains('思考强度'))));
      expect(paths, ['/v1/chat/completions', '/v1/responses', '/v1/responses']);
    });

    test('mismatched effort prevents tool execution on either API', () async {
      for (final effort in ['high', 'max', 'ultra']) {
        final runner = FakeRunner();
        var requests = 0;
        final agent = agentWith((request) async {
          requests++;
          if (effort == 'high') {
            expect(request.url.path, '/v1/chat/completions');
            return okJson({
              'reasoning_effort': 'low',
              'choices': [
                {
                  'message': {
                    'tool_calls': [
                      toolCall('c', 'run_command', {'command': 'uptime'})
                    ]
                  }
                }
              ]
            });
          }
          expect(request.url.path, '/v1/responses');
          expect((jsonDecode(request.body) as Map)['reasoning'],
              {'effort': 'max'});
          return okJson({
            'reasoning': {'effort': 'low'},
            'output': [
              {
                'type': 'function_call',
                'agent': {'agent_name': '/root'},
                'call_id': 'c',
                'name': 'run_command',
                'arguments': jsonEncode({'command': 'uptime'}),
              },
            ],
          });
        }, runner);
        await expectLater(
          runWith(agent, model: 'gpt-6.3-astra', effort: effort),
          throwsA(isA<StateError>()
              .having((e) => e.message, 'reason', contains('不一致'))),
        );
        expect(requests, 1);
        expect(runner.commands, isEmpty);
      }
    });

    test('confirmation requires an effort echo in every agent turn', () async {
      for (final missing in [0, 1, 2]) {
        final token = AiCancellation();
        var requests = 0;
        final agent = agentWith((request) async {
          requests++;
          return okJson({
            if (requests != missing) 'reasoning_effort': 'high',
            'choices': [
              {
                'message': requests == 1
                    ? {
                        'tool_calls': [toolCall('a', 'read_terminal', {})]
                      }
                    : {'content': 'ok'}
              }
            ],
          });
        }, FakeRunner());
        await runWith(agent, model: 'gpt-6.3-astra', token: token);
        expect(requests, 2);
        expect(token.effortConfirmed, missing == 0);
      }
    });

    test('full auto Ultra accepts more than 15 calls from multiple agents',
        () async {
      final runner = FakeRunner();
      var requests = 0;
      final agent = agentWith((request) async {
        if (++requests == 1) {
          return okJson({
            'output': [
              for (var i = 1; i <= 16; i++)
                {
                  'type': 'function_call',
                  'agent': {'agent_name': i.isOdd ? '/root' : '/root/check'},
                  'call_id': 'cmd$i',
                  'name': 'run_command',
                  'arguments': jsonEncode({'command': 'echo $i'}),
                },
            ]
          });
        }
        final input = jsonDecode(request.body)['input'] as List;
        expect(input.where((entry) => entry['type'] == 'function_call_output'),
            hasLength(16));
        return okJson({
          'output': [
            {
              'type': 'message',
              'phase': 'final_answer',
              'agent': {'agent_name': '/root'},
              'content': 'complete',
            }
          ]
        });
      }, runner, mode: AiApprovalMode.auto);
      final result =
          await runWith(agent, model: 'gpt-6.3-astra', effort: 'ultra');
      expect(result.content, 'complete');
      expect(requests, 2);
      expect(runner.commands, hasLength(16));
    });

    test('Ultra rejects an over-budget batch before the first command',
        () async {
      final runner = FakeRunner();
      final agent = agentWith(
          (request) async => okJson({
                'output': [
                  for (final name in ['/root', '/root/check'])
                    {
                      'type': 'function_call',
                      'agent': {'agent_name': name},
                      'call_id': name,
                      'name': 'run_command',
                      'arguments': jsonEncode({'command': 'uptime'}),
                    },
                ]
              }),
          runner,
          maxCommands: 1);
      await expectLater(
        runWith(agent, model: 'gpt-6.3-astra', effort: 'ultra'),
        throwsA(isA<StateError>()
            .having((e) => e.message, 'reason', contains('额度'))),
      );
      expect(runner.commands, isEmpty);
    });

    test('Ultra replays all hosted items and runs only function calls',
        () async {
      final runner = FakeRunner();
      const root = {'agent_name': '/root'};
      const child = {'agent_name': '/root/check'};
      final output = [
        {'type': 'reasoning', 'encrypted_content': 'opaque', 'agent': root},
        {'type': 'multi_agent_call', 'action': 'spawn_agent', 'agent': root},
        {'type': 'multi_agent_call_output', 'agent': root},
        {'type': 'agent_message', 'agent': child, 'content': []},
        {
          'type': 'message',
          'phase': 'commentary',
          'agent': root,
          'content': 'checking'
        },
        {
          'type': 'function_call',
          'agent': child,
          'call_id': 'c1',
          'name': 'run_command',
          'arguments': jsonEncode({'command': 'uptime'}),
        },
      ];
      var requests = 0;
      final agent = agentWith((request) async {
        expect(request.url.path, '/v1/responses');
        expect(request.headers['OpenAI-Beta'], 'responses_multi_agent=v1');
        final body = jsonDecode(request.body) as Map;
        expect(body['store'], false);
        expect(body['reasoning'], {'effort': 'max'});
        expect(body['multi_agent'],
            {'enabled': true, 'max_concurrent_subagents': 3});
        expect(body.containsKey('reasoning_effort'), false);
        expect(body['tools'], isNotEmpty);
        if (++requests == 1) {
          return okJson({
            'output': output,
            'reasoning': {'effort': 'max'}
          });
        }
        final input = body['input'] as List;
        expect(input.sublist(1, input.length - 1), output);
        expect(input.last['type'], 'function_call_output');
        expect(input.last['call_id'], 'c1');
        expect(input.last['output'], contains('output of uptime'));
        return okJson({
          'multi_agent': {'enabled': true},
          'reasoning': {'effort': 'max'},
          'output': [
            {
              'type': 'message',
              'phase': 'final_answer',
              'agent': child,
              'content': 'child reply'
            },
            {
              'type': 'message',
              'phase': 'commentary',
              'agent': root,
              'content': 'finishing'
            },
            {
              'type': 'message',
              'phase': 'final_answer',
              'agent': root,
              'content': 'done'
            },
          ]
        });
      }, runner);
      final token = AiCancellation();
      final reply = await runWith(agent,
          model: 'gpt-6.3-astra', effort: 'ultra', token: token);
      expect(token.effortConfirmed, true);
      expect(requests, 2);
      expect(runner.commands, ['uptime']);
      expect(reply.content, 'done');
      expect(jsonEncode(reply.toApiMessage()), isNot(contains('opaque')));
    });

    test('Ultra fails closed on unconfirmed or disabled multi-agent tools',
        () async {
      for (final disabled in [true, false]) {
        final runner = FakeRunner();
        var requests = 0;
        final agent = agentWith((request) async {
          requests++;
          return okJson({
            if (disabled) 'multi_agent': {'enabled': false},
            'output': [
              {
                'type': 'function_call',
                if (disabled) 'agent': {'agent_name': '/root'},
                'call_id': 'c1',
                'name': 'run_command',
                'arguments': jsonEncode({'command': 'uptime'}),
              },
            ],
          });
        }, runner);
        await expectLater(
          runWith(agent, model: 'gpt-6.3-astra', effort: 'ultra'),
          throwsA(isA<StateError>()
              .having((e) => e.message, 'reason', contains('Ultra'))),
        );
        expect(requests, 1);
        expect(runner.commands, isEmpty);
      }
    });

    test('steps survive in saved conversations and later turns', () {
      final message = AiChatMessage(
        role: AiChatRole.assistant,
        content: '完成',
        steps: [
          AiAgentStep(
            command: 'df -h',
            reason: '查看磁盘',
            risk: CommandRisk.readOnly,
            status: AiAgentStepStatus.done,
            exitCode: 0,
            output: 'ok',
          ),
        ],
      );
      final restored = AiConversation.fromJson(
        jsonDecode(jsonEncode(AiConversation(messages: [message]).toJson()))
            as Map<String, dynamic>,
      );
      final step = restored.messages.single.steps.single;
      expect(step.command, 'df -h');
      expect(step.targetId, isEmpty);
      expect(step.targetLabel, isEmpty);
      expect(step.exitCode, 0);
      expect(step.risk, CommandRisk.readOnly);
      expect(message.toApiMessage()['content'], contains('`df -h` (exit 0)'));
    });

    test('history retains labels locally but sends only safe aliases', () {
      final original = AiAgentStep(
        command: 'df -h',
        targetId: 'T2',
        targetLabel: 'local-label',
        output: 'local-output',
      );
      final restored = AiAgentStep.fromJson(original.toJson());
      expect(restored.targetId, 'T2');
      expect(restored.targetLabel, 'local-label');

      final message = AiChatMessage(
        role: AiChatRole.assistant,
        content: 'ok',
        steps: [
          restored.copyWith(filter: (text) => text),
          AiAgentStep(command: 'ls', targetId: 'local-host'),
        ],
      );
      final history = message.toApiMessage()['content'];
      expect(history, contains('[T2] `df -h`'));
      expect(history, isNot(contains('local-')));
    });
  });
}
