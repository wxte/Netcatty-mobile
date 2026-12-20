import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:netcatty_mobile/application/session_controller.dart';
import 'package:netcatty_mobile/application/vault_controller.dart';
import 'package:netcatty_mobile/domain/models/host.dart';
import 'package:netcatty_mobile/infrastructure/ssh/ssh_service.dart';
import 'package:netcatty_mobile/infrastructure/storage/vault_repository.dart';
import 'package:netcatty_mobile/presentation/screens/snippets_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xterm2/xterm.dart';

class _Sessions extends SessionController {
  _Sessions(Ref ref, ActiveTerminalSession session)
      : super(SshService(), ref.read(vaultControllerProvider.notifier), ref) {
    state = SessionState(
      sessions: [session],
      activePendingId: 'pending',
      pendingConnections: [
        PendingTerminalConnection(id: 'pending', host: session.host),
      ],
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
      'iPhone landscape keeps Save above the keyboard and preserves literal commands',
      (tester) async {
    final view = tester.view;
    view.devicePixelRatio = 1;
    view.physicalSize = const Size(812, 375);
    view.padding = const FakeViewPadding(left: 44, right: 44, bottom: 21);
    addTearDown(view.reset);
    SharedPreferences.setMockInitialValues({});
    final repository = await VaultRepository.open();
    await tester.pumpWidget(ProviderScope(
      overrides: [vaultRepositoryProvider.overrideWithValue(repository)],
      child: MaterialApp(
        theme: ThemeData(platform: TargetPlatform.iOS),
        home: const SnippetsScreen(),
      ),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('新建片段'));
    await tester.pumpAndSettle();
    final save = find.byKey(const ValueKey('snippet-save'));
    expect(tester.widget<TextButton>(save).onPressed, isNull);
    final name = find.byKey(const ValueKey('snippet-name'));
    await tester.tap(name);
    view.padding = const FakeViewPadding(left: 44, right: 44);
    view.viewInsets = const FakeViewPadding(bottom: 205);
    await tester.pumpAndSettle();
    tester.testTextInput.enterText('  Check  ');
    await tester.pump();
    await tester.testTextInput.receiveAction(TextInputAction.next);
    await tester.pumpAndSettle();
    final command = find.byKey(const ValueKey('snippet-command'));
    final input = tester.widget<TextField>(
      find.descendant(of: command, matching: find.byType(TextField)),
    );
    expect(input.smartQuotesType, SmartQuotesType.disabled);
    expect(input.smartDashesType, SmartDashesType.disabled);
    expect(input.autocorrect, isFalse);
    expect(input.enableSuggestions, isFalse);
    const literal = "  printf '%s' \"test -- 中文\"\n  echo 'ok'\n";
    final field = tester.state<EditableTextState>(
      find.descendant(of: command, matching: find.byType(EditableText)),
    );
    final caret = field.renderEditable.localToGlobal(field.renderEditable
        .getLocalRectForCaret(const TextPosition(offset: 0))
        .center);
    expect(caret.dy, greaterThan(tester.getRect(save).bottom));
    expect(caret.dy, lessThan(375 - 205));
    // Send through the focused keyboard client to verify Next moved focus.
    tester.testTextInput.enterText(literal);
    await tester.pumpAndSettle();
    expect(tester.testTextInput.isVisible, isTrue);
    expect(tester.widget<TextButton>(save).onPressed, isNotNull);
    expect(save.hitTestable(), findsOneWidget);
    final bounds = tester.getRect(save);
    expect(bounds.right, lessThanOrEqualTo(812 - 44));
    expect(bounds.bottom, lessThanOrEqualTo(375 - 205));
    await tester.tap(save);
    await tester.pumpAndSettle();
    view.viewInsets = const FakeViewPadding();
    await tester.pumpAndSettle();
    expect(save, findsNothing);
    final saved = (await repository.loadVault()).snippets.single;
    expect(saved.label, 'Check');
    expect(saved.command, literal);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'copy snippet writes only to the clipboard with an active terminal',
      (tester) async {
    const command = '  echo "hello -- world"\n';
    SharedPreferences.setMockInitialValues({
      'netcatty_mobile_vault_v1': jsonEncode({
        'hosts': [],
        'keys': [],
        'customGroups': [],
        'snippets': [
          {'id': 's1', 'label': 'Echo', 'command': command, 'noAutoRun': false}
        ],
      }),
    });
    final repository = await VaultRepository.open();
    final sent = <String>[];
    final session = ActiveTerminalSession(
      id: 'live',
      host: HostProfile.create(
          id: 'demo',
          label: 'Test',
          hostname: 'test.invalid',
          username: 'demo'),
      terminal: Terminal()..onOutput = sent.add,
      verifyHostKey: (_, __, ___) async => true,
      keyboardInteractive: null,
    );
    final copied = <String>[];
    var denyClipboard = false;
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        if (denyClipboard) throw PlatformException(code: 'unavailable');
        copied.add(call.arguments['text'] as String);
      }
      return null;
    });
    addTearDown(() =>
        messenger.setMockMethodCallHandler(SystemChannels.platform, null));
    await tester.pumpWidget(ProviderScope(
      overrides: [
        vaultRepositoryProvider.overrideWithValue(repository),
        sessionControllerProvider
            .overrideWith((ref) => _Sessions(ref, session)..activate(0)),
      ],
      child: MaterialApp(
          theme: ThemeData(platform: TargetPlatform.iOS),
          home: const SnippetsScreen()),
    ));
    await tester.pumpAndSettle();
    final container = ProviderScope.containerOf(
        tester.element(find.byType(SnippetsScreen)),
        listen: false);
    expect(container.read(sessionControllerProvider).visibleSession,
        same(session));
    expect(session.connected, isTrue);
    await tester.tap(find.byKey(const ValueKey('snippet-actions-s1')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('复制命令'));
    await tester.pumpAndSettle();
    expect(copied, [command]);
    expect(sent, isEmpty);
    expect(find.text('已复制'), findsOneWidget);
    expect(find.byKey(const ValueKey('snippet-command')), findsNothing);
    expect((await repository.loadVault()).snippets.single.command, command);
    denyClipboard = true;
    await tester.tap(find.byKey(const ValueKey('snippet-actions-s1')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('复制命令'));
    await tester.pumpAndSettle();
    expect(find.text('复制失败，请重试'), findsOneWidget);
    expect(copied, [command]);
    expect(sent, isEmpty);
  });

  testWidgets('snippets never target a hidden or disconnected session',
      (tester) async {
    SharedPreferences.setMockInitialValues({
      'netcatty_mobile_vault_v1': jsonEncode({
        'hosts': [],
        'keys': [],
        'customGroups': [],
        'snippets': [
          {
            'id': 'snippet',
            'label': 'Disk usage',
            'command': 'df -h',
            'noAutoRun': false
          },
        ],
      }),
    });
    final repository = await VaultRepository.open();
    final sent = <String>[];
    final session = ActiveTerminalSession(
      id: 'existing',
      host: HostProfile.create(
          id: 'a', label: 'A', hostname: 'a.example', username: 'demo'),
      terminal: Terminal()..onOutput = sent.add,
      verifyHostKey: (_, __, ___) async => true,
      keyboardInteractive: null,
    );
    late _Sessions sessions;
    await tester.pumpWidget(ProviderScope(
      overrides: [
        vaultRepositoryProvider.overrideWithValue(repository),
        sessionControllerProvider
            .overrideWith((ref) => sessions = _Sessions(ref, session)),
      ],
      child: const MaterialApp(home: SnippetsScreen()),
    ));
    await tester.pumpAndSettle();
    final snippet = find.text('Disk usage');
    await tester.tap(snippet);
    await tester.pump();
    expect(sent, isEmpty);
    expect(find.text('请先建立终端会话'), findsOneWidget);
    sessions.activate(0);
    session.connected = false;
    await tester.tap(snippet);
    await tester.pump();
    expect(sent, isEmpty);
    session.connected = true;
    await tester.tap(snippet);
    expect(sent, ['df -h\r']);
  });

  testWidgets('snippet can be deleted after confirmation', (tester) async {
    SharedPreferences.setMockInitialValues({
      'netcatty_mobile_vault_v1': jsonEncode({
        'hosts': const [],
        'keys': const [],
        'snippets': [
          {
            'id': 'snippet-1',
            'label': 'Disk usage',
            'command': 'df -h',
          },
        ],
        'customGroups': const [],
      }),
    });
    final repository = await VaultRepository.open();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          vaultRepositoryProvider.overrideWithValue(repository),
        ],
        child: const MaterialApp(home: SnippetsScreen()),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Disk usage'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('snippet-actions-snippet-1')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('delete-snippet-snippet-1')));
    await tester.pumpAndSettle();

    expect(find.text('删除命令片段？'), findsOneWidget);
    expect(
      find.text('将删除“Disk usage”，此操作可通过云同步传播到其他设备。'),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const ValueKey('confirm-delete-snippet')));
    await tester.pumpAndSettle();

    expect(find.text('Disk usage'), findsNothing);
    expect(find.text('还没有命令片段'), findsOneWidget);
    expect((await repository.loadVault()).snippets, isEmpty);
  });
}
