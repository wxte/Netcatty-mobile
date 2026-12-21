import 'dart:async';
import 'dart:io';

import 'package:dartssh2/dartssh2.dart'
    show SSHAuthFailError, SSHAuthAbortError, SSHHostkeyError;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:netcatty_mobile/application/session_controller.dart';
import 'package:netcatty_mobile/domain/models/host.dart';
import 'package:netcatty_mobile/infrastructure/ssh/ssh_service.dart';
import 'package:netcatty_mobile/infrastructure/storage/vault_repository.dart';
import 'package:netcatty_mobile/presentation/screens/terminal_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xterm2/xterm.dart';

void main() {
  _scenario(
      'a foreground tab backs off until the server returns and resets on success',
      (tester, app, first) async {
    app.network.failures = 6;
    first.end.complete();
    await tester.pump();
    expect(first.connected, isFalse);

    var attempts = 0;
    for (final seconds in [1, 2, 5, 10, 15, 30, 30]) {
      await tester.pump(Duration(milliseconds: seconds * 1000 - 1));
      expect(app.network.retries, hasLength(attempts));
      await tester.pump(const Duration(milliseconds: 1));
      attempts++;
      expect(app.network.retries, hasLength(attempts));
    }
    final second = app.current;
    expect(second.connected, isTrue);
    expect(second.id, first.id);
    expect(second.terminal, same(first.terminal));
    expect(app.state.error, isNull);

    second.end.complete();
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(app.current, isNot(same(second)));
    expect(app.current.connected, isTrue);
    await tester.pump(const Duration(minutes: 1));
    expect(app.network.retries, hasLength(8));
  });

  _scenario('Enter reconnects immediately and never replays offline input',
      (tester, app, first) async {
    first.terminal.textInput('online');
    first.terminal.write('\x1b[?1049h');
    first.input.setModifiers(['ctrl']);
    expect(first.terminal.isUsingAltBuffer, isTrue);
    first.end.complete();
    await tester.pump();
    expect(first.terminal.isUsingAltBuffer, isFalse);
    expect(first.input.modifiers, isEmpty);
    first.terminal.textInput('offline');
    first.terminal.paste('pasted\ncommand\n');
    first.terminal.textInput('not Enter\r');
    await tester.pump();
    expect(app.network.retries, isEmpty);
    expect(first.writes, ['online']);

    first.terminal.keyInput(TerminalKey.enter);
    await tester.pump();
    expect(app.network.retries, [first.id]);
    expect(app.current.connected, isTrue);
    expect(app.current.writes, isEmpty);
    first.terminal.textInput('new');
    expect(app.current.writes, ['new']);
    expect(first.writes, ['online']);
    await tester.pump(const Duration(seconds: 10));
    expect(app.network.retries, [first.id]);
  });

  _scenario('iPhone keyboard Return reconnects the focused pane and stays open',
      (tester, app, first) async {
    await app.show(tester);
    expect(tester.testTextInput.isVisible, isTrue);
    first.end.complete();
    await tester.pump();
    await tester.testTextInput.receiveAction(TextInputAction.newline);
    await tester.pump();
    await tester.pump();
    expect(app.network.retries, [first.id]);
    expect(app.current.connected, isTrue);
    expect(tester.testTextInput.isVisible, isTrue);
    expect(app.current.writes, isEmpty);
    await tester.testTextInput.receiveAction(TextInputAction.newline);
    await tester.pump();
    expect(app.current.writes, ['\r']);
    expect(first.writes, isEmpty);
  });

  _scenario('tapping a disconnected iPhone tab retries just that tab',
      (tester, app, first) async {
    final second = await app.connect('second');
    await app.show(tester);
    final wait = app.network.hold(first);
    first.end.complete();
    await tester.pump();
    expect(app.current, same(second));
    await tester.tap(find.text('first'));
    await tester.pump();
    expect(app.current, same(first));
    expect(app.network.retries, [first.id]);
    expect(app.state.reconnectingIds, {first.id});
    wait.complete();
    await tester.pumpAndSettle();
    expect(app.state.reconnectingIds, isEmpty);
    expect(app.current.id, first.id);
    expect(app.current.connected, isTrue);
    expect(app.state.sessions.last, same(second));
  });

  for (final error in [
    SSHAuthFailError('rejected'),
    SSHAuthAbortError('stopped', SSHHostkeyError('rejected')),
  ]) {
    _scenario('authentication errors pause retries until manual Enter ($error)',
        (tester, app, first) async {
      app.network
        ..failures = 1
        ..error = error;
      first.end.complete();
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(app.state.error, same(error));
      expect(app.state.reconnectingIds, isEmpty);
      app.controller.setBackgrounded(true);
      await tester.pump(const Duration(seconds: 10));
      app.controller.setBackgrounded(false);
      app.controller.send('offline', enter: true);
      await tester.pump(const Duration(minutes: 1));
      expect(app.network.retries, [first.id]);
      expect(app.current.connected, isFalse);
      app.controller.send('', enter: true);
      await tester.pump();
      expect(app.network.retries, [first.id, first.id]);
      expect(app.current.connected, isTrue);
      expect(app.current.writes, isEmpty);
    });
  }

  _scenario('a failed foreground ping recovers even before SSH signals EOF',
      (tester, app, first) async {
    first.pingFails = true;
    await tester.pump(const Duration(seconds: 30));
    expect(first.connected, isFalse);
    await tester.pump(const Duration(seconds: 1));
    final restored = app.current;
    expect(restored.connected, isTrue);
    first.end.completeError(const SocketException('late error'));
    await tester.pump(const Duration(seconds: 5));
    expect(app.current, same(restored));
    expect(app.network.retries, [first.id]);
  });

  _scenario('a manual retry preempts a delayed retry without racing resume',
      (tester, app, first) async {
    app.network.failures = 1;
    first.end.complete();
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(app.network.retries, [first.id]);
    expect(app.current.connected, isFalse);
    final wait = app.network.hold(first);
    first.terminal.textInput('\r');
    first.terminal.textInput('\n');
    await tester.pump();
    expect(app.network.retries, hasLength(2));
    app.controller.setBackgrounded(true);
    await tester.pump();
    app.controller.setBackgrounded(false);
    first.terminal.keyInput(TerminalKey.enter);
    await tester.pump(const Duration(seconds: 5));
    expect(app.network.retries, hasLength(2));
    wait.complete();
    await tester.pump();
    expect(app.current.connected, isTrue);
    expect(app.current.writes, isEmpty);
    await tester.pump(const Duration(seconds: 30));
    expect(app.network.retries, hasLength(2));
  });

  _scenario('closing an offline tab cancels its pending retry',
      (tester, app, first) async {
    first.end.complete();
    await tester.pump();
    await app.controller.close(0);
    await tester.pump(const Duration(minutes: 1));
    expect(app.network.retries, isEmpty);
    expect(app.state.sessions, isEmpty);
  });

  _scenario('a slow reconnect cannot block a second tab or steal its focus',
      (tester, app, first) async {
    final second = await app.connect('second');
    final wait = app.network.hold(first);
    first.end.complete();
    second.end.complete();
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(app.network.retries, unorderedEquals([first.id, second.id]));
    expect(app.current.id, second.id);
    expect(app.current.connected, isTrue);
    expect(app.current, isNot(same(second)));
    final restored = app.current;
    expect(first.connected, isFalse);

    app.controller.reorderSessionTab(0, 1);
    wait.complete();
    await tester.pump();
    expect(app.current, same(restored));
    expect(app.state.sessions.last.id, first.id);
    expect(app.state.sessions.last.connected, isTrue);
    expect(app.state.sessions.last.terminal, same(first.terminal));
  });

  _scenario('a background disconnection and resume share one reconnect',
      (tester, app, first) async {
    final wait = app.network.hold(first);
    app.controller.setBackgrounded(true);
    await tester.pump();
    first.end.complete();
    await tester.pump();
    app.controller.setBackgrounded(false);
    await tester.pump(const Duration(seconds: 2));
    expect(app.network.retries, [first.id]);
    wait.complete();
    await tester.pump();
    await tester.pump(const Duration(seconds: 30));
    expect(app.network.retries, [first.id]);
    expect(app.current.connected, isTrue);
  });
}

void _scenario(String description,
    Future<void> Function(WidgetTester, _App, _Connection) body) {
  testWidgets(description, (tester) async {
    SharedPreferences.setMockInitialValues({});
    final app = _App(await VaultRepository.open());
    try {
      final first = await app.connect('first');
      await body(tester, app, first);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      app.container.dispose();
    }
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));
}

class _App {
  _App(VaultRepository repository) {
    container = ProviderContainer(overrides: [
      vaultRepositoryProvider.overrideWithValue(repository),
      sshServiceProvider.overrideWithValue(network),
    ]);
  }

  final network = _Network();
  late final ProviderContainer container;
  SessionController get controller =>
      container.read(sessionControllerProvider.notifier);
  SessionState get state => container.read(sessionControllerProvider);
  _Connection get current => state.active! as _Connection;

  Future<void> show(WidgetTester tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    tester.view.viewInsets = const FakeViewPadding(bottom: 336);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: const MaterialApp(home: Scaffold(body: TerminalScreen())),
    ));
    await tester.pumpAndSettle();
  }

  Future<_Connection> connect(String name) async {
    await controller.connect(
      HostProfile.create(
          id: name, label: name, hostname: '$name.invalid', username: 'test'),
      (_, __, ___) async => true,
    );
    return current;
  }
}

/// Simulates a rebooting server. The terminal and its output callback are
/// wired exactly once per successful connection, like SshService.connect.
class _Network extends SshService {
  int failures = 0;
  Object error = const SocketException('server restarting');
  final retries = <String>[];
  final _gates = <String, Completer<void>>{};

  Completer<void> hold(_Connection session) =>
      _gates[session.id] = Completer<void>();

  @override
  Future<ActiveTerminalSession> connect({
    required String sessionId,
    required HostProfile host,
    required List<HostProfile> hosts,
    required List<SshKeyProfile> keys,
    required List<ProxyProfile> proxyProfiles,
    required HostKeyVerifier verifyHostKey,
    KeyboardInteractiveHandler? keyboardInteractive,
    KeyPassphraseHandler? requestPassphrase,
    Terminal? terminal,
  }) async {
    if (terminal != null) {
      retries.add(sessionId);
      await _gates.remove(sessionId)?.future;
      if (failures > 0) {
        failures--;
        throw error;
      }
    }
    return _Connection(
      id: sessionId,
      host: host,
      terminal: terminal ?? Terminal(),
      verifyHostKey: verifyHostKey,
      keyboardInteractive: keyboardInteractive,
    );
  }
}

class _Connection extends ActiveTerminalSession {
  _Connection({
    required super.id,
    required super.host,
    required super.terminal,
    required super.verifyHostKey,
    required super.keyboardInteractive,
  }) {
    terminal.onOutput = writes.add;
  }

  final writes = <String>[];
  final end = Completer<void>();
  bool pingFails = false;

  @override
  Future<void> ping({Duration timeout = const Duration(seconds: 8)}) async {
    if (pingFails) throw const SocketException('network lost');
  }

  @override
  bool get isSsh => true;
  @override
  Future<void> get done => end.future;
}
