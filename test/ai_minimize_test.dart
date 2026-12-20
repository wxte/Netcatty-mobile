import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:netcatty_mobile/domain/models/host.dart';
import 'package:netcatty_mobile/domain/models/settings.dart';
import 'package:netcatty_mobile/infrastructure/ai/ai_agent.dart';
import 'package:netcatty_mobile/infrastructure/ai/ai_service.dart';
import 'package:netcatty_mobile/infrastructure/ai/ai_workspace.dart';
import 'package:netcatty_mobile/presentation/widgets/ai_chat_sheet.dart';
import 'package:netcatty_mobile/presentation/widgets/ai_panel.dart';
import 'package:netcatty_mobile/presentation/widgets/catty_panel_host.dart';

void main() {
  testWidgets(
      'minimize releases terminal input and preserves group, history '
      'and draft until confirmed close', (tester) async {
    final chat = _Chat();
    await chat.open(tester);
    await _selectGroup(tester);
    chat.reply.complete(_answer());
    await _send(tester);
    await tester.pumpAndSettle();
    expect(find.text('finished'), findsOneWidget);
    await tester.enterText(_key('ai-chat-input'), 'next question');

    final terminal = _key('terminal');
    expect(terminal.hitTestable(), findsNothing);
    await _tap(tester, 'ai-chat-minimize');
    expect(chat.closed, isFalse);
    expect(_key('ai-chat-input').hitTestable(), findsNothing);
    expect(terminal.hitTestable(), findsOneWidget);
    // Tap and use the active keyboard client. tester.enterText would force focus.
    await tester.tap(terminal);
    await tester.pump();
    tester.testTextInput.enterText('terminal input');
    await tester.pump();
    expect(find.text('terminal input'), findsOneWidget);

    await _tap(tester, 'ai-chat-restore');
    expect(find.text('T1 · Host 1'), findsOneWidget);
    expect(find.text('T2 · Host 2'), findsOneWidget);
    expect(find.text('finished'), findsOneWidget);
    expect(find.text('next question'), findsOneWidget);
    expect(chat.closed, isFalse);

    await _requestClose(tester);
    expect(chat.closed, isFalse);
    await _tap(tester, 'ai-chat-close-confirm');
    expect(chat.closed, isTrue);
    expect(find.byType(AiChatSheet, skipOffstage: false), findsNothing);
    expect(_key('ai-chat-restore'), findsNothing);
    expect(find.text('terminal input'), findsOneWidget);
  });

  testWidgets('system back minimizes and a running request finishes offstage',
      (tester) async {
    final chat = _Chat();
    await chat.open(tester);
    await _send(tester);
    expect(chat.alerts, ['running']);
    await tester.binding.handlePopRoute();
    await tester.pump();
    _expectRestoreLabel('处理中');
    expect(chat.closed, isFalse);

    final changeState = tester.binding.handleAppLifecycleStateChanged;
    changeState(AppLifecycleState.inactive);
    changeState(AppLifecycleState.hidden);
    changeState(AppLifecycleState.paused);
    chat.reply.complete(_answer());
    await tester.idle();
    changeState(AppLifecycleState.hidden);
    changeState(AppLifecycleState.inactive);
    changeState(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(chat.alerts, ['running', 'done']);
    expect(chat.closed, isFalse);
    _expectRestoreLabel('已回答');
    await _tap(tester, 'ai-chat-restore');
    expect(find.text('finished'), findsOneWidget);
    expect(chat.requests, 1);
  });

  testWidgets(
      'tap outside minimizes and the draggable restore button '
      'remains on screen after rotation', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 740);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final chat = _Chat();
    await chat.open(tester);
    await tester.enterText(_key('ai-chat-input'), 'draft');
    final top = tester.getTopLeft(_key('ai-resizable-panel')).dy;
    await tester.tapAt(Offset(180, top / 2));
    await tester.pumpAndSettle();
    final restore = _key('ai-chat-restore');
    final before = tester.getCenter(restore);
    await tester.drag(restore, const Offset(-130, 50));
    await tester.pumpAndSettle();
    expect(tester.getCenter(restore).dx, lessThan(before.dx));
    expect(chat.closed, isFalse);

    tester.view.physicalSize = const Size(740, 360);
    await tester.pumpAndSettle();
    final bounds = tester.getRect(restore);
    expect(bounds.top, greaterThanOrEqualTo(0));
    expect(bounds.bottom, lessThanOrEqualTo(360));
    await _tap(tester, 'ai-chat-restore');
    expect(find.text('draft'), findsOneWidget);
  });

  testWidgets(
      'disconnecting the original terminal while minimized blocks '
      'sending even outside a group', (tester) async {
    final chat = _Chat();
    await chat.open(tester);
    await tester.enterText(_key('ai-chat-input'), 'draft');
    await _tap(tester, 'ai-chat-minimize');
    chat.primaryConnected = false;
    await _expectBlockedSend(tester, chat, '原终端已断开');
  });

  testWidgets(
      'editing a provider endpoint while minimized refreshes the menu '
      'and requires reselection before sending', (tester) async {
    final values = <String, String?>{};
    final workspace = AiWorkspace(
      read: (key) async => values[key],
      write: (key, value) async => values[key] = value,
    );
    AiProviderProfile provider(String name) => AiProviderProfile(
          id: 'same-id',
          name: name,
          endpoint: 'https://$name.example.invalid/v1',
          models: const ['test-model'],
          apiKey: 'unused',
        );

    await workspace.saveProfiles([provider('old')]);
    final chat = _Chat();
    await chat.open(tester, workspace: workspace);
    await tester.enterText(_key('ai-chat-input'), 'draft');
    await _tap(tester, 'ai-chat-minimize');
    await workspace.saveProfiles([provider('new')]);
    await _expectBlockedSend(tester, chat, '服务商配置已更改');

    await tester.tap(find.byTooltip('服务商与预览'));
    await tester.pumpAndSettle();
    expect(find.text('服务商：old'), findsNothing);
    expect(find.text('服务商：new'), findsOneWidget);
  });

  testWidgets('switching to suggest while minimized cancels pending approval',
      (tester) async {
    final chat = _Chat();
    await chat.open(tester);
    chat.reply.complete(_approval());
    await _send(tester);
    await tester.pumpAndSettle();
    await _tap(tester, 'ai-chat-minimize');
    _expectRestoreLabel('待确认');

    chat.settings.value =
        chat.settings.value.copyWith(aiApprovalMode: 'suggest');
    await tester.pumpAndSettle();
    expect(chat.alerts.last, 'idle');
    expect(chat.closed, isFalse);
    await _tap(tester, 'ai-chat-restore');
    expect(find.text('建议'), findsOneWidget);
    expect(_key('ai-agent-allow'), findsNothing);
    expect(chat.commands, isEmpty);
    expect(chat.requests, 1);
  });

  testWidgets(
      'approval requested while minimized waits for the user and '
      'keeps the selected target', (tester) async {
    final chat = _Chat();
    await chat.open(tester);
    await _selectGroup(tester);
    await _send(tester);
    await tester.tap(_key('ai-chat-minimize'));
    await tester.pump();
    _expectRestoreLabel('处理中');
    chat.reply.complete(_approval(session: 'T2'));
    await tester.pumpAndSettle();
    expect(chat.alerts, ['running', 'approval']);
    _expectRestoreLabel('待确认');
    expect(chat.closed, isFalse);
    expect(chat.commands, isEmpty);
    expect(chat.requests, 1);

    await _tap(tester, 'ai-chat-restore');
    expect(chat.commands, isEmpty);
    await _tap(tester, 'ai-agent-allow');
    expect(chat.commands, [('T2', 'pwd')]);
    expect(chat.requests, 2);
    expect(chat.alerts.last, 'done');
    expect(find.text('finished'), findsOneWidget);
  });

  testWidgets('only confirmed close cancels a pending approval',
      (tester) async {
    final chat = _Chat();
    await chat.open(tester);
    chat.reply.complete(_approval());
    await _send(tester);
    await tester.pumpAndSettle();
    await _tap(tester, 'ai-chat-minimize');
    await _tap(tester, 'ai-chat-restore');

    await _requestClose(tester);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(chat.closed, isFalse);
    expect(chat.alerts.last, 'approval');
    expect(_key('ai-agent-allow').hitTestable(), findsOneWidget);

    await _requestClose(tester);
    await _tap(tester, 'ai-chat-close-confirm');
    expect(chat.closed, isTrue);
    expect(chat.alerts.last, 'idle');
    expect(chat.commands, isEmpty);
    expect(chat.requests, 1);
  });
}

Finder _key(String name) => find.byKey(ValueKey(name));

void _expectRestoreLabel(String label) {
  expect(
    find.descendant(of: _key('ai-chat-restore'), matching: find.text(label)),
    findsOneWidget,
  );
}

Future<void> _tap(WidgetTester tester, String name) async {
  await tester.tap(_key(name));
  await tester.pumpAndSettle();
}

Future<void> _expectBlockedSend(
    WidgetTester tester, _Chat chat, String reason) async {
  await _tap(tester, 'ai-chat-restore');
  await tester.tap(_key('ai-chat-send'));
  await tester.pump();
  expect(chat.requests, 0);
  expect(chat.alerts, isEmpty);
  expect(find.textContaining(reason), findsOneWidget);
  expect(tester.widget<TextField>(_key('ai-chat-input')).controller!.text,
      'draft');
}

Future<void> _selectGroup(WidgetTester tester) async {
  await _tap(tester, 'ai-sessions-picker');
  await tester.ensureVisible(_key('ai-session-T2'));
  await _tap(tester, 'ai-session-T2');
  await _tap(tester, 'ai-sessions-apply');
}

Future<void> _requestClose(WidgetTester tester) async {
  await tester.tap(find.byTooltip('服务商与预览'));
  await tester.pumpAndSettle();
  await _tap(tester, 'ai-chat-close');
  expect(_key('ai-chat-close-confirm'), findsOneWidget);
}

Future<void> _send(WidgetTester tester) async {
  await tester.enterText(_key('ai-chat-input'), 'check');
  await tester.tap(_key('ai-chat-send'));
  // A pending request has an indeterminate progress indicator.
  await tester.pump();
}

http.Response _answer() => _reply({'content': 'finished'});

http.Response _approval({String? session}) => _reply({
      'content': null,
      'tool_calls': [
        {
          'id': 'call_1',
          'type': 'function',
          'function': {
            'name': 'run_command',
            'arguments': jsonEncode({
              'command': 'pwd',
              if (session != null) 'session_id': session,
            }),
          },
        },
      ],
    });

http.Response _reply(Map<String, Object?> message) => http.Response(
      jsonEncode({
        'choices': [
          {'message': message}
        ],
      }),
      200,
      headers: {'content-type': 'application/json; charset=utf-8'},
    );

class _Chat {
  final settings = ValueNotifier(const AppSettings(aiApprovalMode: 'confirm'));
  final reply = Completer<http.Response>();
  final alerts = <String>[];
  final commands = <(String, String)>[];
  var requests = 0;
  var closed = false;
  var primaryConnected = true;

  AiSessionTarget _target(int index) {
    final alias = 'T$index';
    final host = HostProfile.create(
      id: 'host-$index',
      label: 'Host $index',
      hostname: 'host-$index.example.invalid',
      username: 'user',
    );
    return AiSessionTarget(
      alias: alias,
      label: host.label,
      host: host,
      isConnected: () => index != 1 || primaryConnected,
      readTerminal: () => '',
      runner: _Runner((command) => commands.add((alias, command))),
    );
  }

  Future<void> open(WidgetTester tester, {AiWorkspace? workspace}) async {
    addTearDown(settings.dispose);
    final profiles = await workspace?.profiles() ?? const <AiProviderProfile>[];
    final sessions = [_target(1), _target(2)];
    final primary = sessions.first;
    final service = AiService(client: MockClient((_) async {
      if (++requests == 1) return reply.future;
      return _answer();
    }));
    addTearDown(service.close);

    Future<void> openPanel(BuildContext context) async {
      final host = CattyPanelHost.maybeOf(context)!;
      await host.open(ValueListenableBuilder(
        valueListenable: settings,
        builder: (_, current, __) => ResizableAiPanel(
          builder: (resize) => AiChatSheet(
            onResize: resize,
            handleKeyboardInsets: false,
            onMinimize: host.minimize,
            onClose: host.close,
            onBackgroundAlert: (kind, _, __) {
              alerts.add(kind);
              host.status(kind);
            },
            host: primary.host,
            primaryConnected: primary.isConnected,
            workspace: workspace,
            profiles: profiles,
            settings: current,
            apiKey: 'unused',
            service: service,
            initialMessages: const [],
            onMessagesChanged: (_) {},
            terminalContext: primary.readTerminal,
            commandRunner: primary.runner,
            availableSessions: () => sessions,
            onCommand: (_, __) async => fail('unexpected manual command'),
            onModelChanged: (_) async {},
            onReasoningEffortChanged: (_) async {},
          ),
        ),
      ));
      closed = true;
    }

    await tester.pumpWidget(MaterialApp(
      home: CattyPanelHost(child: Builder(builder: (context) {
        return Scaffold(
          body: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              TextButton(
                  onPressed: () => openPanel(context),
                  child: const Text('Open')),
              const TextField(key: ValueKey('terminal')),
            ],
          ),
        );
      })),
    ));
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
  }
}

class _Runner implements AgentCommandRunner {
  _Runner(this.record);
  final ValueChanged<String> record;

  @override
  Future<AgentCommandResult> run(
    String command, {
    required Duration timeout,
    required AiCancellation cancellation,
  }) async {
    record(command);
    return const AgentCommandResult(stdout: 'ok', stderr: '', exitCode: 0);
  }
}
