import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:netcatty_mobile/application/catty_alert_preview.dart';
import 'package:netcatty_mobile/application/live_activity_controller.dart';
import 'package:netcatty_mobile/application/session_controller.dart';
import 'package:netcatty_mobile/application/vault_controller.dart';
import 'package:netcatty_mobile/domain/models/host.dart';
import 'package:netcatty_mobile/domain/models/settings.dart';
import 'package:netcatty_mobile/infrastructure/ssh/shell_command_capture.dart';
import 'package:netcatty_mobile/infrastructure/ssh/ssh_service.dart';
import 'package:netcatty_mobile/infrastructure/storage/vault_repository.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xterm2/xterm.dart';

ActiveTerminalSession _session(String id, String label, {String? distro}) =>
    ActiveTerminalSession(
      id: id,
      host: HostProfile({
        'id': id,
        'label': label,
        'hostname': '$id.example.invalid',
        'username': 'root',
        if (distro != null) 'distro': distro,
      }),
      terminal: Terminal(),
      verifyHostKey: (_, __, ___) async => true,
      keyboardInteractive: null,
    );

class _Sessions extends SessionController {
  _Sessions(Ref ref)
      : super(SshService(), ref.read(vaultControllerProvider.notifier), ref) {
    state = SessionState(sessions: [_session('active', 'Server')]);
  }
}

void main() {
  group('Catty preview', () {
    test('extracts the result above a table without Markdown or URLs', () {
      const reply = '''
✅ **Caddy 官方最新稳定版**已安装完成，运行正常。

### 安装信息
| 项目 | 状态 |
| --- | --- |
| 系统 | Debian |
''';
      expect(cattyAlertPreview(reply), '✅ Caddy 官方最新稳定版已安装完成，运行正常。');
      expect(
          cattyAlertPreview('## 结果\n\n[服务](https://example.invalid) **正常**。'),
          '服务 正常。');
      expect(cattyAlertPreview('~~~bash\nprivate output\n~~~'), isEmpty);
      expect(cattyAlertPreview('| A | B |\n|---|---|\n| x | y |'), isEmpty);
      expect(cattyAlertPreview('- **服务 A** 正常\n- 服务 B 正常'), '服务 A 正常');
    });

    test('never cuts through a character at any preview length', () {
      final prefix = '好' * 119;
      expect(cattyAlertPreview('$prefix🧑‍💻 后续'), '$prefix…');
      expect(clipAlertText('a👨‍👩‍👦b', 3), 'a…');
      expect(clipAlertText('a✅', 2), 'a✅');
    });
  });

  group('Catty background alerts', () {
    const channel = MethodChannel('app.netcatty.mobile/live_activity');
    final ios = TargetPlatformVariant.only(TargetPlatform.iOS);
    final calls = <MethodCall>[];
    Future<LiveActivityController> start(
      WidgetTester tester, {
      AppSettings settings = const AppSettings(),
      Future<Object?> Function()? onSync,
    }) async {
      calls.clear();
      SharedPreferences.setMockInitialValues({});
      final repository = await VaultRepository.open();
      await repository.saveSettings(settings);
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        if (call.method == 'sync') return onSync?.call();
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      await tester.pumpWidget(ProviderScope(overrides: [
        vaultRepositoryProvider.overrideWithValue(repository),
        sessionControllerProvider.overrideWith(_Sessions.new),
      ], child: const SizedBox.shrink()));
      final container = ProviderScope.containerOf(
          tester.element(find.byType(SizedBox)),
          listen: false);
      final controller = container.read(liveActivityControllerProvider);
      await tester.pump();
      return controller;
    }

    CattyAlert event(String kind) => CattyAlert(
          kind: kind,
          title: kind,
          body: 'private details',
          sessionId: 'active',
        );

    testWidgets('island handles each alert without a second banner',
        (tester) async {
      final controller = await start(tester);
      controller.cattyStatus(event('running'));
      controller.setBackground(true);
      controller.setBackground(true);
      await tester.pump(const Duration(seconds: 6));
      for (final kind in ['approval', 'failed', 'done']) {
        controller.cattyStatus(event(kind));
        await tester.pump();
      }
      final updates =
          calls.where((c) => c.method == 'sync').map((c) => c.arguments as Map);
      expect(updates.first['alertKind'], 'running');
      expect(
          updates.where((u) => u['alert'] == true).map((u) => u['alertKind']),
          ['approval', 'failed', 'done']);
      expect(calls.where((c) => c.method == 'notify'), isEmpty);
    }, variant: ios);

    for (final fallback in [false, true]) {
      testWidgets(
          'one alert per approval across app switches (fallback=$fallback)',
          (tester) async {
        final controller =
            await start(tester, onSync: () async => fallback ? 'notify' : null);
        controller.cattyStatus(event('approval'));
        controller.setBackground(true);
        await tester.pump();
        controller.setBackground(false);
        controller.setBackground(true);
        controller.cattyStatus(event('approval'));
        await tester.pump();
        Iterable<MethodCall> alerts() => calls
            .where((c) => c.method == 'sync' && c.arguments['alert'] == true);
        Iterable<MethodCall> notifications() =>
            calls.where((c) => c.method == 'notify');
        expect(alerts(), hasLength(1));
        expect(notifications(), hasLength(fallback ? 1 : 0));
        final latest = calls.lastWhere((c) => c.method == 'sync');
        expect(latest.arguments['alertKind'], 'approval');
        expect(latest.arguments['alert'], isNull);

        controller.cattyStatus(event('running'));
        controller.cattyStatus(event('approval'));
        await tester.pump();
        expect(alerts(), hasLength(2));
        expect(notifications(), hasLength(fallback ? 2 : 0));
      }, variant: ios);
    }

    testWidgets('fallback respects privacy and never notifies for progress',
        (tester) async {
      final controller = await start(
        tester,
        settings: const AppSettings(liveActivityShowCommand: false),
        onSync: () async => 'notify',
      );
      controller.setBackground(true);
      for (final kind in ['running', 'idle', 'approval', 'done', 'failed']) {
        controller.cattyStatus(event(kind));
        await tester.pump();
      }
      final notifications = calls
          .where((c) => c.method == 'notify')
          .map((c) => c.arguments as Map);
      expect(
          notifications.map((n) => n['kind']), ['approval', 'done', 'failed']);
      expect(
          notifications
              .every((n) => n['body'] == '' && n['sessionId'] == 'active'),
          isTrue);
      expect(
          calls
              .where((c) => c.method == 'sync')
              .every((c) => c.arguments['alertBody'] == ''),
          isTrue);
    }, variant: ios);

    testWidgets('disabled island uses only notifications while in background',
        (tester) async {
      final controller = await start(tester,
          settings: const AppSettings(liveActivityEnabled: false));
      controller.cattyStatus(event('done'));
      controller.setBackground(true);
      controller.cattyStatus(event('done'));
      await tester.pump();
      expect(calls.where((c) => c.method == 'notify'), hasLength(1));
      expect(calls.where((c) => c.method == 'sync'), isEmpty);
    }, variant: ios);

    testWidgets(
        'a delayed fallback expires on a newer state or returning to the app',
        (tester) async {
      final pending = Completer<Object?>();
      final controller = await start(tester, onSync: () => pending.future);
      controller.setBackground(true);
      controller.cattyStatus(event('approval'));
      controller.cattyStatus(event('done'));
      controller.setBackground(false);
      controller.setBackground(true);
      pending.complete('notify');
      await tester.pump();
      expect(
          calls.where((c) => c.method == 'clearNotifications'), hasLength(1));
      expect(calls.where((c) => c.method == 'notify'), isEmpty);
    }, variant: ios);

    testWidgets('a rejected island update triggers one fallback',
        (tester) async {
      final controller = await start(tester,
          onSync: () async => throw PlatformException(code: 'disabled'));
      controller.setBackground(true);
      controller.cattyStatus(event('done'));
      await tester.pump();
      expect(calls.where((c) => c.method == 'notify'), hasLength(1));
    }, variant: ios);
  });

  group('commandFromPromptLine', () {
    test('reads the command after common prompts', () {
      expect(commandFromPromptLine('root@jp:~# ping 45.153.247.231'),
          'ping 45.153.247.231');
      expect(
          commandFromPromptLine('demo@box:~/src\$ git status'), 'git status');
      expect(commandFromPromptLine('[root@centos ~]# top'), 'top');
      expect(commandFromPromptLine('~/code ❯ ls -la'), 'ls -la');
      expect(commandFromPromptLine('host% make'), 'make');
    });

    test('keeps redirections inside the command', () {
      expect(
          commandFromPromptLine('root@jp:~# echo a > b.txt'), 'echo a > b.txt');
    });

    test('ignores password prompts and empty commands', () {
      expect(commandFromPromptLine('[sudo] password for demo:'), isNull);
      expect(commandFromPromptLine('root@jp:~# '), isNull);
      expect(commandFromPromptLine(''), isNull);
    });

    test('truncates very long commands', () {
      final command = commandFromPromptLine('\$ ${'x' * 400}')!;
      expect(command.length, maxCapturedCommandLength);
      expect(command.endsWith('…'), isTrue);
    });
  });

  group('captureShellCommand', () {
    test('reads the cursor line, including soft-wrapped rows', () {
      final terminal = Terminal()..resize(20, 5);
      terminal.write('root@jp:~# ping 45.153.247.231');
      expect(captureShellCommand(terminal), 'ping 45.153.247.231');
    });

    test('skips full-screen programs on the alternate buffer', () {
      final terminal = Terminal();
      terminal.write('\x1b[?1049h');
      terminal.write('root@jp:~# :wq');
      expect(captureShellCommand(terminal), isNull);
    });
  });

  group('buildLiveActivityPayload', () {
    test('is null without sessions or when disabled', () {
      expect(
        buildLiveActivityPayload(
          sessions: const SessionState(),
          settings: const AppSettings(),
          lastCommandFor: (_) => null,
          english: false,
        ),
        isNull,
      );
      final sessions = SessionState(sessions: [_session('a', 'Aws-JP')]);
      expect(
        buildLiveActivityPayload(
          sessions: sessions,
          settings: const AppSettings(liveActivityEnabled: false),
          lastCommandFor: (_) => 'ls',
          english: false,
        ),
        isNull,
      );
    });

    test('puts the active session first and hides commands on request', () {
      final first = _session('a', 'Aws-JP', distro: 'ubuntu');
      final second = _session('b', 'Debian-HK', distro: 'debian');
      final state = SessionState(sessions: [first, second], activeIndex: 1);
      final payload = buildLiveActivityPayload(
        sessions: state,
        settings: const AppSettings(),
        lastCommandFor: (id) => id == 'b' ? 'ping 1.1.1.1' : null,
        english: true,
      )!;
      expect(payload['activeName'], 'Debian-HK');
      expect(payload['activeDistro'], 'debian');
      expect(payload['activeAddress'], 'root@b.example.invalid');
      expect(payload['command'], 'ping 1.1.1.1');
      expect(payload['count'], 2);
      expect(payload['lang'], 'en');
      final listed = payload['sessions']! as List;
      expect((listed.first as Map)['name'], 'Debian-HK');
      expect((listed.last as Map)['distro'], 'ubuntu');

      final hidden = buildLiveActivityPayload(
        sessions: state,
        settings: const AppSettings(liveActivityShowCommand: false),
        lastCommandFor: (_) => 'ping 1.1.1.1',
        english: false,
      )!;
      expect(hidden['command'], '');
    });
  });

  group('sessionIdFromDeepLink', () {
    test('accepts the full link and the path Flutter may report', () {
      expect(sessionIdFromDeepLink(Uri.parse('netcatty:///session/abc-1')),
          'abc-1');
      expect(sessionIdFromDeepLink(Uri.parse('/session/abc-1')), 'abc-1');
      expect(sessionIdFromDeepLink(Uri.parse('netcatty://session/abc-1')),
          'abc-1');
    });

    test('ignores other links', () {
      expect(sessionIdFromDeepLink(Uri.parse('ssh://root@host')), isNull);
      expect(sessionIdFromDeepLink(Uri.parse('/')), isNull);
      expect(sessionIdFromDeepLink(Uri.parse('netcatty:///settings')), isNull);
    });
  });

  test('payload carries the active session id for the deep link', () {
    final state = SessionState(sessions: [_session('s1', 'Aws-JP')]);
    final payload = buildLiveActivityPayload(
      sessions: state,
      settings: const AppSettings(),
      lastCommandFor: (_) => null,
      english: false,
    )!;
    expect(payload['activeId'], 's1');
    expect(payload['alertKind'], '');
    expect(payload['alertSessionId'], '');
  });

  test('a Catty alert rides along with the session payload', () {
    final state = SessionState(
      sessions: [_session('s1', 'Aws-JP'), _session('s2', 'Debian-HK')],
    );
    final payload = buildLiveActivityPayload(
      sessions: state,
      settings: const AppSettings(),
      lastCommandFor: (_) => null,
      english: false,
      alert: CattyAlert(
        kind: 'approval',
        title: 'Catty 等你确认高危命令',
        body: 'rm -rf /var/log/old ${'x' * 300}',
        sessionId: 's2',
      ),
    )!;
    expect(payload['activeId'], 's1');
    expect(payload['alertKind'], 'approval');
    expect(payload['alertTitle'], 'Catty 等你确认高危命令');
    expect(payload['alertSessionId'], 's2');
    final body = payload['alertBody']! as String;
    expect(body, startsWith('rm -rf /var/log/old'));
    // Keeps the activity payload far below ActivityKit's 4 KB limit.
    expect(body.length, lessThanOrEqualTo(141));
    expect(const AppSettings().aiBackgroundAlerts, isTrue);
    expect(
      AppSettings.fromJson(const {'aiBackgroundAlerts': false})
          .aiBackgroundAlerts,
      isFalse,
    );
    // Background location is opt-in and survives a save.
    expect(const AppSettings().aiBackgroundLocation, isFalse);
    expect(
      AppSettings.fromJson(
        const AppSettings(aiBackgroundLocation: true).toJson(),
      ).aiBackgroundLocation,
      isTrue,
    );
  });
}
