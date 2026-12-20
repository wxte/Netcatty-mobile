import 'dart:convert';

import 'package:flutter/material.dart';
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
