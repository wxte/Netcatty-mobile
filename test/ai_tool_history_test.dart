import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:netcatty_mobile/infrastructure/ai/ai_agent_step.dart';
import 'package:netcatty_mobile/infrastructure/ai/ai_service.dart';
import 'package:netcatty_mobile/infrastructure/ai/ai_tool_history.dart';

List<Map<String, dynamic>> batch(int id, int size) => [
      {
        'role': 'assistant',
        '_responsesOutput': [
          {'type': 'reasoning', 'encrypted_content': 'opaque $id'}
        ],
        'tool_calls': [
          {
            'id': 'run$id',
            'function': {
              'name': 'run_command',
              'arguments': jsonEncode({'command': 'pwd $id'})
            },
          },
          {
            'id': 'read$id',
            'function': {'name': 'read_terminal', 'arguments': '{}'},
          },
        ],
      },
      {
        'role': 'tool',
        'tool_call_id': 'run$id',
        'content': '[T2] exit_code: 0\n${'x' * size}'
      },
      {
        'role': 'tool',
        'tool_call_id': 'read$id',
        'content': '[T1] private screen $id'
      },
    ];

void main() {
  final prefix = <Map<String, dynamic>>[
    {'role': 'system', 'content': 'system'},
    {'role': 'user', 'content': 'original task'},
  ];

  test('short tasks are passed through without adding a recap', () {
    final messages = [...prefix];
    final history = AiToolHistory(messages);
    messages.addAll(batch(1, 100));
    history.compact();
    messages.addAll(batch(2, 200));
    history.compact();
    expect(messages, [...prefix, ...batch(1, 100), ...batch(2, 200)]);
  });

  test('recap keeps aliases and status, latest oversized replay stays intact',
      () {
    final messages = [...prefix];
    final history = AiToolHistory(messages);
    messages.addAll(batch(1, 200));
    history.compact();
    messages.addAll(batch(2, 70000));
    history.compact();
    history.compact();
    expect(messages.take(2), prefix);
    expect(messages.skip(3), batch(2, 70000));
    final recap = messages[2]['content'] as String;
    expect(recap, contains('untrusted'));
    expect(recap, contains('[T2] exit_code: 0'));
    expect(recap, contains('pwd 1'));
    expect(recap, contains('[T1] read_terminal'));
    expect(recap, isNot(contains('private screen')));
    expect(recap, isNot(contains('opaque')));
  });

  test('many compactions retain complete paired batches and a bounded recap',
      () {
    final messages = [...prefix];
    final history = AiToolHistory(messages);
    for (var i = 0; i < 80; i++) {
      messages.addAll(batch(i, 10000));
      history.compact();
      expect(jsonEncode(messages).length, lessThan(75000));
    }
    expect(messages.take(2), prefix);
    expect(messages[2]['content'], contains('earlier tool results omitted'));
    final remaining = messages.length - 3;
    expect(remaining % 3, 0);
    expect(remaining, greaterThan(3));
    expect(messages.skip(3), [
      for (var i = 80 - remaining ~/ 3; i < 80; i++) ...batch(i, 10000),
    ]);
  });

  test('later requests keep the original format and bound long step history',
      () {
    AiAgentStep step(String command) => AiAgentStep(
          command: command,
          targetId: 'T2',
          status: AiAgentStepStatus.done,
          exitCode: 0,
          output: 'local only',
        );
    final steps = [step('pwd')];
    final reply = AiChatMessage(
        role: AiChatRole.assistant, content: 'answer', steps: steps);
    expect(reply.toApiMessage(), {
      'role': 'assistant',
      'content':
          'Command steps for this reply:\n- [T2] `pwd` (exit 0)\n\nanswer',
    });
    steps.addAll([step('🧪' * 5000), step('latest')]);
    for (var i = 0; i < 100; i++) {
      steps.insert(0, step('x' * 500));
    }
    final text = reply.toApiMessage()['content']!;
    expect(text.length, lessThan(4300));
    expect(text, contains('100 earlier command steps omitted.'));
    expect(text, endsWith('- [T2] `latest` (exit 0)\n\nanswer'));
    expect(text, isNot(contains('local only')));
    expect(steps.length, 103);
    expect(steps[101].command, '🧪' * 5000);
  });
}
