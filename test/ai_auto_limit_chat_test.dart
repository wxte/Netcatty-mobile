import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:netcatty_mobile/domain/models/host.dart';
import 'package:netcatty_mobile/domain/models/settings.dart';
import 'package:netcatty_mobile/infrastructure/ai/ai_agent.dart';
import 'package:netcatty_mobile/infrastructure/ai/ai_service.dart';
import 'package:netcatty_mobile/presentation/widgets/ai_chat_sheet.dart';

void main() {
  testWidgets('one fully automatic group question continues beyond 15 commands',
      (tester) async {
    final group = _AutoGroup();
    await group.open(tester);
    await group.ask(tester, 'long task');

    expect(group.executed, [
      for (var i = 1; i <= 16; i++) (i.isOdd ? 'T1' : 'T2', 'echo step-$i'),
    ]);
    expect(group.choices, List.filled(17, 'auto'));
    expect(group.lastToolResult, contains('[T2]'));
    expect(group.lastToolResult, contains('result-16'));
    expect(find.text('task complete'), findsOneWidget);
    expect(group.alerts.last, 'done');
    final earlier = _key('ai-earlier-steps');
    expect(earlier, findsOneWidget);
    expect(find.text('echo step-1'), findsNothing);
    await tester.ensureVisible(earlier);
    await tester.pumpAndSettle();
    await tester.tap(earlier);
    await tester.pumpAndSettle();
    expect(earlier, findsNothing);
    expect(find.text('echo step-1'), findsOneWidget);
  });

  testWidgets(
      'a custom command limit is shared by T1 and T2 and resets per question',
      (tester) async {
    final group = _AutoGroup();
    await group.open(tester,
        settings: const AppSettings(
          aiApprovalMode: 'auto',
          aiAutoCommandLimit: 2,
        ));
    await group.ask(tester, 'first question');
    expect(group.executed, [('T1', 'echo step-1'), ('T2', 'echo step-2')]);
    expect(group.choices, ['auto', 'auto', 'none']);

    await group.ask(tester, 'next question');
    expect(
        group.executed.skip(2), [('T1', 'echo step-3'), ('T2', 'echo step-4')]);
    expect(group.choices.skip(3), ['auto', 'auto', 'none']);
    expect(group.alerts.where((alert) => alert == 'done'), hasLength(2));

    // The sheet stays mounted while users change settings on another tab.
    group.settings.value = group.settings.value.copyWith(aiAutoCommandLimit: 1);
    await tester.pump();
    await group.ask(tester, 'after changing the limit');
    expect(group.executed.skip(4), [('T1', 'echo step-5')]);
    expect(group.choices.skip(6), ['auto', 'none']);
  });

  testWidgets(
      'unlimited still waits for dangerous command approval and can stop after step 16',
      (tester) async {
    final group = _AutoGroup(askForApproval: true);
    await group.open(tester);
    await group.ask(tester, 'task with approval');
    expect(group.executed, hasLength(16));
    expect(group.alerts.last, 'approval');
    expect(find.text('17 / ∞'), findsOneWidget);
    group.settings.value = group.settings.value.copyWith(aiAutoCommandLimit: 8);
    await tester.pumpAndSettle();
    expect(find.text('17 / ∞'), findsOneWidget);
    expect(_key('ai-agent-allow'), findsOneWidget);

    await tester.tap(_key('ai-chat-send'));
    await tester.pumpAndSettle();
    expect(group.alerts.last, 'idle');
    expect(group.executed, hasLength(16));
    expect(group.choices, hasLength(17));
    expect(_key('ai-agent-allow'), findsNothing);
    expect(tester.widget<TextField>(_key('ai-chat-input')).enabled, isTrue);
  });
}

Finder _key(String name) => find.byKey(ValueKey(name));

class _AutoGroup {
  _AutoGroup({this.askForApproval = false});
  final bool askForApproval;
  late final ValueNotifier<AppSettings> settings;
  final executed = <(String, String)>[];
  final choices = <String>[];
  final alerts = <String>[];
  String? lastToolResult;

  Future<void> open(
    WidgetTester tester, {
    AppSettings settings = const AppSettings(aiApprovalMode: 'auto'),
  }) async {
    final targets = [
      for (final name in ['T1', 'T2']) _target(name)
    ];
    final service = AiService(client: MockClient(_completion));
    addTearDown(service.close);
    this.settings = ValueNotifier(settings);
    addTearDown(this.settings.dispose);
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
      body: ValueListenableBuilder(
        valueListenable: this.settings,
        builder: (_, current, __) => AiChatSheet(
          host: targets.first.host,
          settings: current,
          apiKey: 'unused',
          service: service,
          initialMessages: const [],
          availableSessions: () => targets,
          commandRunner: targets.first.runner,
          terminalContext: targets.first.readTerminal,
          onBackgroundAlert: (kind, _, __) => alerts.add(kind),
          onMessagesChanged: (_) {},
          onCommand: (_, __) async => fail('unexpected manual command'),
          onModelChanged: (_) async {},
          onReasoningEffortChanged: (_) async {},
        ),
      ),
    )));
    for (final control in const [
      'ai-sessions-picker',
      'ai-session-T2',
      'ai-sessions-apply'
    ]) {
      await tester.ensureVisible(_key(control));
      await tester.tap(_key(control));
      await tester.pumpAndSettle();
    }
  }

  Future<void> ask(WidgetTester tester, String question) async {
    await tester.enterText(_key('ai-chat-input'), question);
    await tester.tap(_key('ai-chat-send'));
    await tester.pumpAndSettle();
  }

  AiSessionTarget _target(String alias) => AiSessionTarget(
        alias: alias,
        label: alias,
        host: HostProfile.create(
            id: alias,
            label: alias,
            hostname: '$alias.example.invalid',
            username: 'example'),
        isConnected: () => true,
        readTerminal: () => '',
        runner: _FakeRunner((command) {
          executed.add((alias, command));
          return 'result-${executed.length}';
        }),
      );

  Future<http.Response> _completion(http.Request request) async {
    final body = jsonDecode(request.body) as Map;
    final choice = body['tool_choice'] as String;
    choices.add(choice);
    if (choices.length > 18) fail('unexpected extra model request');
    final last = (body['messages'] as List).last;
    if (last['role'] == 'tool') lastToolResult = last['content'] as String;
    final step = executed.length + 1;
    final message = choice == 'none'
        ? {'content': 'limit reached'}
        : step <= 16 || (step == 17 && askForApproval)
            ? {
                'content': null,
                'tool_calls': [
                  {
                    'id': 'call_$step',
                    'type': 'function',
                    'function': {
                      'name': 'run_command',
                      'arguments': jsonEncode({
                        'session_id': step.isOdd ? 'T1' : 'T2',
                        'command': step == 17 ? 'reboot' : 'echo step-$step',
                      }),
                    },
                  },
                ],
              }
            : {'content': 'task complete'};
    return http.Response(
        jsonEncode({
          'choices': [
            {'message': message}
          ]
        }),
        200);
  }
}

class _FakeRunner implements AgentCommandRunner {
  _FakeRunner(this.execute);
  final String Function(String) execute;

  @override
  Future<AgentCommandResult> run(
    String command, {
    required Duration timeout,
    required AiCancellation cancellation,
  }) async =>
      AgentCommandResult(stdout: execute(command), stderr: '', exitCode: 0);
}
