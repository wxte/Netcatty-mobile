import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dartssh2/dartssh2.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:netcatty_mobile/application/ai_session_directory.dart';
import 'package:netcatty_mobile/domain/models/host.dart';
import 'package:netcatty_mobile/domain/models/settings.dart';
import 'package:netcatty_mobile/infrastructure/ai/ai_service.dart';
import 'package:netcatty_mobile/infrastructure/ssh/ssh_service.dart';
import 'package:netcatty_mobile/presentation/widgets/ai_chat_sheet.dart';
import 'package:netcatty_mobile/presentation/widgets/catty_panel_host.dart';
import 'package:xterm2/xterm.dart';

void main() {
  test('a tab reconnect keeps its alias but retires the old transport', () {
    final chat = _Chat();
    final original = chat.directory.available();
    chat.replace(1);
    chat.replace(2);
    chat.tabs = chat.tabs.reversed.toList();
    final current = chat.directory.available();
    expect(current.map((s) => s.alias), ['T1', 'T2']);
    expect(chat.directory.primary, same(current.first));
    for (var i = 0; i < 2; i++) {
      expect(original[i].isConnected(), isFalse);
      expect(original[i].readTerminal(), isEmpty);
      expect(() => chat.directory.send(original[i], 'pwd', true),
          throwsStateError);
      expect(current[i].isConnected(), isTrue);
      chat.directory.send(current[i], 'pwd', true);
    }
    expect(chat.writes, ['new1:pwd\r', 'new2:pwd\r']);
  });

  test('closing and opening another tab for the same host cannot inherit T1',
      () {
    final chat = _Chat();
    final old = chat.directory.primary;
    chat.tabs[0].closedByUser = true;
    chat.tabs[0] = chat._tab(1, 'different', host: old.host);
    expect(chat.directory.primary.isConnected(), isFalse);
    final opened = chat.directory.available().skip(1);
    expect(opened.where((s) => s.host == old.host).single.alias, isNot('T1'));
    expect(() => chat.directory.send(old, 'pwd', true), throwsStateError);
    expect(chat.writes, isEmpty);
  });

  testWidgets('another tab reconnecting does not invalidate a T1 approval',
      (tester) async {
    final chat = _Chat(confirm: true);
    await chat.open(tester);
    await tester.enterText(_key('ai-chat-input'), 'check');
    await _tap(tester, 'ai-chat-send');
    chat.replace(2);
    await tester.pumpAndSettle();
    await _tap(tester, 'ai-agent-allow');
    expect(chat.executed, ['old1:pwd']);
    expect(find.text('finished'), findsOneWidget);
  });

  test('the same terminal cannot authorize a different endpoint', () {
    final chat = _Chat();
    final original = chat.directory.primary;
    final old = chat.tabs.first..connected = false;
    final changed =
        HostProfile({...old.host.data, 'hostname': 'another.example.invalid'});
    chat.tabs[0] =
        chat._tab(1, 'different', terminal: old.terminal, host: changed);
    expect(chat.directory.primary.isConnected(), isFalse);
    expect(() => chat.directory.send(original, 'pwd', true), throwsStateError);
    expect(chat.writes, isEmpty);
  });

  testWidgets('a late automatic tool call cannot switch to a new connection',
      (tester) async {
    final pending = Completer<void>();
    final chat = _Chat(grouped: true, pending: pending);
    await chat.open(tester);
    await tester.enterText(_key('ai-chat-input'), 'check');
    await tester.tap(_key('ai-chat-send'));
    await tester.pump();
    expect(chat.requests, hasLength(1));
    chat.replace(1);
    // The old result can arrive before Flutter has rebuilt the panel.
    pending.complete();
    await tester.pumpAndSettle();
    // Even the still-connected T2 must not run a command based on the old T1.
    expect(chat.executed, isEmpty);
    expect(find.textContaining('已停止后续步骤'), findsOneWidget);
    expect(chat.requests, hasLength(1));
    expect(tester.widget<TextField>(_key('ai-chat-input')).enabled, isTrue);
  });

  testWidgets('closing the original tab removes retry and blocks new sends',
      (tester) async {
    final chat = _Chat();
    await chat.open(tester);
    await tester.enterText(_key('ai-chat-input'), 'draft');
    chat.tabs.removeAt(0).closedByUser = true;
    chat.changes.value++;
    await tester.pumpAndSettle();
    expect(_key('ai-reconnect'), findsNothing);
    await _tap(tester, 'ai-chat-send');
    expect(_key('ai-chat-error'), findsOneWidget);
    expect(_key('ai-reconnect'), findsNothing);
    expect(chat.requests, isEmpty);
    expect(chat.writes, isEmpty);
    expect(find.text('draft'), findsOneWidget);
  });

  testWidgets(
      'an offline terminal shows the right group member and retry state',
      (tester) async {
    final chat = _Chat(grouped: true);
    await chat.open(tester);
    chat.tabs[1].connected = false;
    chat.changes.value++;
    await tester.pumpAndSettle();
    expect(
        find.descendant(
            of: _key('ai-chat-error'),
            matching: find.textContaining('T2 · Host 2')),
        findsOneWidget);
    expect(_key('ai-reconnect'), findsOneWidget);
    chat.connecting = 'T2';
    chat.changes.value++;
    await tester.pump();
    expect(find.textContaining('正在重连'), findsOneWidget);
    expect(_key('ai-reconnect'), findsNothing);
    chat.connecting = null;
    chat.replace(2);
    await tester.pumpAndSettle();
    expect(_key('ai-chat-error'), findsNothing);
    expect(chat.executed, isEmpty);
  });

  for (final grouped in [false, true]) {
    final destination = grouped ? 2 : 1;
    final mode = grouped ? 'group' : 'single';
    testWidgets('$mode retains history and draft, then uses the new connection',
        (tester) async {
      final chat = _Chat(grouped: grouped);
      await chat.open(tester);
      await tester.enterText(_key('ai-chat-input'), 'first question');
      await _tap(tester, 'ai-chat-send');
      expect(find.text('first reply'), findsOneWidget);
      await tester.enterText(_key('ai-chat-input'), 'follow up');
      chat.tabs[destination - 1].connected = false;
      chat.changes.value++;
      await tester.pumpAndSettle();
      await _tap(tester, 'ai-chat-send');
      expect(chat.requests, hasLength(1));
      expect(_key('ai-chat-error'), findsOneWidget);
      await _tap(tester, 'ai-reconnect');
      expect(chat.retries, ['T$destination']);
      expect(chat.requests, hasLength(1));
      expect(chat.writes, isEmpty);

      await _tap(tester, 'ai-chat-minimize');
      if (grouped) chat.replace(1);
      chat.replace(destination);
      await tester.pumpAndSettle();
      await _tap(tester, 'ai-chat-restore');
      expect(_key('ai-chat-error'), findsNothing);
      expect(_key('ai-reconnect'), findsNothing);
      expect(find.text('follow up'), findsOneWidget);
      expect(find.text('first reply'), findsOneWidget);
      expect(chat.requests, hasLength(1));
      expect(chat.executed, isEmpty);
      await _tap(tester, 'ai-chat-send');
      expect(chat.executed, ['new$destination:pwd']);
      expect(chat.requests[1], contains('first reply'));
      expect(chat.requests[1], contains('screen-new$destination'));
      if (grouped) expect(chat.requests[1], contains('screen-new1'));
      expect(chat.requests.last, contains('result-new$destination'));
      expect(find.text('finished'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('$mode: a pending approval cannot cross a reconnect',
        (tester) async {
      final chat = _Chat(grouped: grouped, confirm: true);
      await chat.open(tester);
      await tester.enterText(_key('ai-chat-input'), 'check');
      await _tap(tester, 'ai-chat-send');
      expect(_key('ai-agent-allow'), findsOneWidget);
      chat.replace(destination);
      await tester.pumpAndSettle();
      expect(_key('ai-agent-allow'), findsNothing);
      expect(tester.widget<TextField>(_key('ai-chat-input')).enabled, isTrue);
      expect(chat.executed, isEmpty);
      expect(chat.requests, hasLength(1));
    });

    testWidgets(
        '$mode: manual approval expires, a new paste uses the replacement',
        (tester) async {
      final chat = _Chat(grouped: grouped);
      await chat.open(tester);
      await _tap(tester, 'ai-command-execute');
      if (grouped) await _tap(tester, 'ai-command-target-T2');
      expect(find.byType(AlertDialog), findsOneWidget);
      chat.replace(destination);
      await tester.pumpAndSettle();
      if (find.byType(AlertDialog).evaluate().isNotEmpty) {
        await tester.tap(find.widgetWithText(FilledButton, '执行').last);
        await tester.pumpAndSettle();
      }
      expect(chat.writes, isEmpty);
      await _tap(tester, 'ai-command-paste');
      if (grouped) await _tap(tester, 'ai-command-target-T2');
      expect(chat.writes, ['new$destination:pwd']);
      expect(chat.executed, isEmpty);
    });
  }
}

Finder _key(String name) => find.byKey(ValueKey(name));

Future<void> _tap(WidgetTester tester, String name) async {
  final control = _key(name);
  await tester.ensureVisible(control);
  await tester.tap(control);
  await tester.pumpAndSettle();
}

/// Only the SSH transport and provider are fakes. Use the application's
/// directory, approval UI and command runner to exercise stale closures.
class _Chat {
  _Chat({this.grouped = false, this.confirm = false, this.pending}) {
    tabs = [_tab(1, 'old1'), _tab(2, 'old2')];
    directory = AiSessionDirectory(tabs.first, () => tabs);
    addTearDown(changes.dispose);
  }

  final bool grouped;
  final bool confirm;
  final Completer<void>? pending;
  final changes = ValueNotifier(0);
  late List<ActiveTerminalSession> tabs;
  late final AiSessionDirectory directory;
  final requests = <String>[];
  final retries = <String>[];
  String? connecting;
  final writes = <String>[];
  final executed = <String>[];

  ActiveTerminalSession _tab(int index, String route,
      {Terminal? terminal, HostProfile? host}) {
    final output = terminal ?? Terminal();
    output.onOutput = (text) => writes.add('$route:$text');
    output.write('screen-$route\r\n');
    return ActiveTerminalSession(
      id: 'tab-$index',
      host: host ??
          HostProfile.create(
              id: 'host-$index',
              label: 'Host $index',
              hostname: 'host-$index.example.invalid',
              username: 'operator'),
      terminal: output,
      verifyHostKey: (_, __, ___) async => true,
      keyboardInteractive: null,
      sshClients: [_Client(route, executed)],
    );
  }

  void replace(int index) {
    final old = tabs[index - 1]..connected = false;
    tabs[index - 1] =
        _tab(index, 'new$index', terminal: old.terminal, host: old.host);
    changes.value++;
  }

  Future<void> open(WidgetTester tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.reset);
    final api = AiService(client: MockClient(_respond));
    addTearDown(api.close);
    final hostKey = GlobalKey<CattyPanelHostState>();
    await tester.pumpWidget(MaterialApp(
        home: CattyPanelHost(key: hostKey, child: const Scaffold())));
    final host = hostKey.currentState!;
    unawaited(host.open(Scaffold(
        body: ValueListenableBuilder(
      valueListenable: changes,
      builder: (context, _, __) {
        final primary = directory.primary;
        return AiChatSheet(
          host: primary.host,
          primaryTarget: primary,
          isTabOpen: (target) => directory.sessionFor(target) != null,
          isReconnecting: (target) => connecting == target.alias,
          onRetryTerminal: (target) => retries.add(target.alias),
          primaryConnected: primary.isConnected,
          commandRunner: primary.runner,
          terminalContext: primary.readTerminal,
          availableSessions: directory.available,
          onCommand: (command, execute) async =>
              directory.send(primary, command, execute),
          onTargetCommand: directory.send,
          settings: AppSettings(
              aiApprovalMode: confirm ? 'confirm' : 'auto',
              aiIncludeTerminalContext: true),
          apiKey: 'unused',
          service: api,
          onMinimize: host.minimize,
          initialMessages: const [
            AiChatMessage(
                role: AiChatRole.assistant,
                content: 'suggestion',
                command: 'pwd')
          ],
          onMessagesChanged: (_) {},
          onModelChanged: (_) async {},
          onReasoningEffortChanged: (_) async {},
        );
      },
    ))));
    await tester.pumpAndSettle();
    if (grouped) {
      await _tap(tester, 'ai-sessions-picker');
      await _tap(tester, 'ai-session-T2');
      await _tap(tester, 'ai-sessions-apply');
    }
  }

  Future<http.Response> _respond(http.Request request) async {
    requests.add(request.body);
    if (pending != null) await pending!.future;
    final message = requests.length == (confirm || pending != null ? 1 : 2)
        ? {
            'tool_calls': [
              {
                'id': 'call_1',
                'type': 'function',
                'function': {
                  'name': 'run_command',
                  'arguments': jsonEncode({
                    if (grouped) 'session_id': 'T2',
                    'command': 'pwd',
                  })
                },
              }
            ],
          }
        : {'content': requests.length == 1 ? 'first reply' : 'finished'};
    return http.Response(
        jsonEncode({
          'choices': [
            {'message': message}
          ]
        }),
        200);
  }
}

class _Client extends Fake implements SSHClient {
  _Client(this.route, this.executed);
  final String route;
  final List<String> executed;
  @override
  Future<SSHSession> execute(String command,
      {SSHPtyConfig? pty,
      SSHX11Config? x11,
      Map<String, String>? environment}) async {
    executed.add('$route:$command');
    return _Process(route);
  }
}

class _Process extends Fake implements SSHSession {
  _Process(this.route);
  final String route;
  @override
  StreamSink<Uint8List> get stdin =>
      StreamController<Uint8List>.broadcast().sink;
  @override
  Stream<Uint8List> get stdout => Stream.value(utf8.encode('result-$route'));
  @override
  Stream<Uint8List> get stderr => const Stream.empty();
  @override
  Future<void> get done async {}
  @override
  int get exitCode => 0;
  @override
  void close() {}
}
