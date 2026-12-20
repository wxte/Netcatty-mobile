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
  testWidgets('manual paste needs an explicit live destination',
      (tester) async {
    final chat = _Chat();
    await chat.selectSecond(tester, upload: false, initialMessages: const [
      AiChatMessage(
          role: AiChatRole.assistant, content: 'suggestion', command: 'pwd'),
    ]);
    final paste = find.byKey(const ValueKey('ai-command-paste'));
    final second = find.byKey(const ValueKey('ai-command-target-T2'));
    await tester.tap(paste);
    await tester.pumpAndSettle();
    expect(chat.manual, isEmpty);
    expect(find.byKey(const ValueKey('ai-command-target-T3')), findsNothing);
    await tester.tap(second);
    await tester.pumpAndSettle();
    expect(chat.manual, [('T2', 'pwd', false)]);
    await tester.tap(paste);
    await tester.pumpAndSettle();
    chat.connected.remove('T2');
    await tester.tap(second);
    await tester.pumpAndSettle();
    expect(chat.manual, hasLength(1));
    expect(find.byKey(const ValueKey('ai-chat-error')), findsOneWidget);
  });

  testWidgets(
      'on a narrow screen only selected sessions share filtered output '
      'and T2 alone runs its command', (tester) async {
    await tester.binding.setSurfaceSize(const Size(320, 640));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final chat = _Chat();
    await chat.selectSecond(tester, upload: true);
    expect(chat.reads, isEmpty);
    await _send(tester);

    expect(chat.requests, hasLength(2));
    final first = chat.requests.first;
    final tools = jsonDecode(first)['tools'] as List;
    final run =
        tools.singleWhere((tool) => tool['function']['name'] == 'run_command');
    final parameters = run['function']['parameters'];
    expect(parameters['required'], contains('session_id'));
    expect(parameters['properties']['session_id']['enum'], ['T1', 'T2']);
    expect(first, contains('screen-1'));
    expect(first, contains('screen-2'));
    expect(first, contains('[REDACTED]'));
    final sent = chat.requests.join();
    for (final hidden in [
      'T3',
      'screen-3',
      'private-token-',
      'local-id-',
      'node-',
      'operator-',
      'Private host ',
    ]) {
      expect(sent, isNot(contains(hidden)));
    }
    expect(chat.reads, isNot(contains('T3')));
    expect(chat.commands, [('T2', 'pwd')]);
    expect(chat.requests.last, contains('result-2'));
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('ai-agent-step')),
        matching: find.textContaining('T2'),
      ),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('upload off prevents all screen reads including a tool call',
      (tester) async {
    final chat = _Chat();
    await chat.selectSecond(tester, upload: false, tool: 'read_terminal');
    await _send(tester);

    expect(chat.requests, hasLength(2));
    expect(chat.requests.first, contains('T2'));
    expect(chat.requests.join(), isNot(contains('screen-')));
    expect(chat.reads, isEmpty);
    expect(chat.commands, isEmpty);
    expect(find.text('finished'), findsOneWidget);
  });

  testWidgets('read_terminal cannot bypass an edited group preview',
      (tester) async {
    final chat = _Chat();
    await chat.selectSecond(tester, upload: true, tool: 'read_terminal');
    await tester.tap(find.byTooltip('服务商与预览'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('预览 / 编辑发送内容'));
    await tester.pumpAndSettle();
    final field = find.byKey(const ValueKey('ai-terminal-preview'));
    final preview = tester.widget<TextField>(field).controller!.text;
    expect(preview, contains('screen-1'));
    expect(preview, contains('screen-2'));
    expect(preview, isNot(contains('private-token-')));
    await tester.enterText(field, 'reviewed text');
    await tester.tap(find.text('完成'));
    await tester.pumpAndSettle();
    chat.reads.clear();
    await _send(tester);

    expect(chat.requests, hasLength(2));
    expect(chat.requests.first, contains('reviewed text'));
    expect(chat.requests.join(), isNot(contains('screen-')));
    expect(chat.reads, isEmpty);
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('losing a selected session blocks sending before any screen read',
      (tester) async {
    final chat = _Chat();
    await chat.selectSecond(tester, upload: true);
    // A small phone with the software keyboard open.
    await tester.binding.setSurfaceSize(const Size(320, 268));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpAndSettle();
    chat.connected.remove('T2');
    await _send(tester);

    expect(chat.commands, isEmpty);
    expect(chat.reads, isEmpty);
    expect(chat.requests, isEmpty);
    expect(find.byKey(const ValueKey('ai-chat-error')), findsOneWidget);
    expect(find.text('check'), findsOneWidget);
  });

  testWidgets('returning to T1 restores its history without group replies',
      (tester) async {
    final chat = _Chat();
    await chat.selectSecond(tester, upload: true, initialMessages: const [
      AiChatMessage(role: AiChatRole.assistant, content: 'primary history'),
    ]);
    await _send(tester);
    expect(chat.requests.first, contains('primary history'));
    expect(find.text('finished'), findsOneWidget);
    expect(chat.history, isEmpty);

    await _toggleSecond(tester);
    expect(find.text('primary history'), findsOneWidget);
    expect(find.text('finished'), findsNothing);
    await _send(tester);
    expect(chat.requests, hasLength(3));
    expect(chat.requests.last, contains('screen-1'));
    expect(chat.requests.last, isNot(contains('screen-2')));
    expect(chat.requests.last, isNot(contains('finished')));
    expect(chat.history, hasLength(3));
    expect(chat.history.expand((message) => message.steps), isEmpty);
  });
}

Future<void> _toggleSecond(WidgetTester tester) async {
  for (final key in [
    'ai-sessions-picker',
    'ai-session-T2',
    'ai-sessions-apply'
  ]) {
    final control = find.byKey(ValueKey(key));
    await tester.ensureVisible(control);
    await tester.tap(control);
    await tester.pumpAndSettle();
  }
}

Future<void> _send(WidgetTester tester) async {
  await tester.enterText(find.byKey(const ValueKey('ai-chat-input')), 'check');
  await tester.tap(find.byKey(const ValueKey('ai-chat-send')));
  await tester.pumpAndSettle();
}

class _Chat {
  final connected = {'T1', 'T2', 'T3'};
  final reads = <String>[];
  final commands = <(String, String)>[];
  final manual = <(String, String, bool)>[];
  final requests = <String>[];
  List<AiChatMessage> history = const [];

  AiSessionTarget _target(int index) {
    final alias = 'T$index';
    final host = HostProfile.create(
      id: 'local-id-$index',
      label: 'Private host $index',
      hostname: 'node-$index.example.invalid',
      username: 'operator-$index',
    );
    return AiSessionTarget(
      alias: alias,
      label: host.label,
      host: host,
      isConnected: () => connected.contains(alias),
      readTerminal: () {
        reads.add(alias);
        return 'screen-$index ${host.username}@${host.hostname} '
            'token=private-token-$index';
      },
      runner: _Runner((command) {
        commands.add((alias, command));
        return 'result-$index';
      }),
    );
  }

  Future<void> selectSecond(
    WidgetTester tester, {
    required bool upload,
    String tool = 'run_command',
    List<AiChatMessage> initialMessages = const [],
  }) async {
    final sessions = [_target(1), _target(2), _target(3)];
    final primary = sessions.first;
    final client = MockClient((request) async {
      requests.add(request.body);
      return _reply(requests.length == 1 ? tool : null);
    });
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: AiChatSheet(
          host: primary.host,
          settings: AppSettings(
            aiApprovalMode: 'auto',
            aiIncludeTerminalContext: upload,
          ),
          apiKey: 'unused',
          service: AiService(client: client),
          initialMessages: initialMessages,
          onMessagesChanged: (messages) => history = messages,
          terminalContext: primary.readTerminal,
          commandRunner: primary.runner,
          availableSessions: () =>
              sessions.where((session) => session.isConnected()).toList(),
          onCommand: (_, __) async => fail('unexpected manual command'),
          onTargetCommand: (target, command, execute) =>
              manual.add((target.alias, command, execute)),
          onModelChanged: (_) async {},
          onReasoningEffortChanged: (_) async {},
        ),
      ),
    ));
    await _toggleSecond(tester);
  }
}

class _Runner implements AgentCommandRunner {
  _Runner(this.execute);
  final String Function(String) execute;

  @override
  Future<AgentCommandResult> run(
    String command, {
    required Duration timeout,
    required AiCancellation cancellation,
  }) async =>
      AgentCommandResult(stdout: execute(command), stderr: '', exitCode: 0);
}

http.Response _reply(String? tool) {
  final message = tool == null
      ? {'content': 'finished'}
      : {
          'content': null,
          'tool_calls': [
            {
              'id': 'call_1',
              'type': 'function',
              'function': {
                'name': tool,
                'arguments': jsonEncode({
                  'session_id': 'T2',
                  if (tool == 'run_command') 'command': 'pwd',
                }),
              },
            },
          ],
        };
  return http.Response(
    jsonEncode({
      'choices': [
        {'message': message}
      ],
    }),
    200,
    headers: {'content-type': 'application/json; charset=utf-8'},
  );
}
