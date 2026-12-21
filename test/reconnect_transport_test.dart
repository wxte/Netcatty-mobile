import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dartssh2/dartssh2.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:netcatty_mobile/domain/models/host.dart';
import 'package:netcatty_mobile/infrastructure/ssh/ssh_service.dart';
import 'package:xterm2/xterm.dart';

void main() {
  test('SSH reuses the pane size and corrects a resize during shell setup', () {
    final term = Terminal()..resize(51, 18);
    final pty = terminalPty(term);
    expect((pty.type, pty.width, pty.height), ('xterm-256color', 51, 18));
    term.resize(51, 32);
    final shell = _Shell();
    final active = _connection(term, shell: shell);
    bindSshTerminal(active, pty: pty, reconnect: true);
    term.resize(90, 11);
    expect(shell.sizes, [(51, 32), (90, 11)]);
    expect(shell.input, isEmpty);
  });

  test(
      'SSH runs startup only on first open, except when reattaching managed tabs',
      () {
    for (final managed in [false, true]) {
      final term = Terminal();
      final first = _Shell(), second = _Shell();
      final old = _connection(term, shell: first, managed: managed);
      bindSshTerminal(old, pty: terminalPty(null), reconnect: false);
      expect(first.input, ['setup\n']);
      old.connected = false;
      term.textInput('discard\r');
      final replacement = _connection(term, shell: second, managed: managed);
      bindSshTerminal(replacement, pty: terminalPty(term), reconnect: true);
      term.textInput('fresh');
      expect(first.input, ['setup\n']);
      expect(second.input, [if (managed) 'setup\n', 'fresh']);
    }
  });

  test('late SSH packets cannot change a reconnected pane', () async {
    final term = Terminal();
    final first = _Shell(), second = _Shell();
    final old = _connection(term, shell: first);
    bindSshTerminal(old, pty: terminalPty(null), reconnect: false);
    first.output.add(utf8.encode('first '));
    old.connected = false;
    final active = _connection(term, shell: second);
    bindSshTerminal(active, pty: terminalPty(term), reconnect: true);
    first.output.add(utf8.encode('old stdout'));
    first.errors.add(utf8.encode('old stderr'));
    final bytes = utf8.encode('新');
    second.output
      ..add(bytes.sublist(0, 1))
      ..add(bytes.sublist(1));
    expect(term.buffer.getText().trim(), 'first 新');
    second.errors.addError(const SocketException('session lost'));
    await active.done;
    expect(second.closed.isCompleted, isTrue);
  });

  test('Telnet read EOF ends the session even if the write half stays open',
      () async {
    final term = Terminal();
    final socket = _Socket();
    final active = _connection(term, socket: socket);
    bindTelnetTerminal(active);
    socket.read.add(utf8.encode('hello'));
    await socket.read.close();
    await active.done;
    expect(socket.destroyed, isTrue);
    expect(socket.writeDone.isCompleted, isFalse);
    expect(term.buffer.getText().trim(), 'hello');
    term.textInput('dropped');
    expect(socket.sent, isEmpty);
  });

  test(
      'Telnet read and write errors end a session without leaking stream errors',
      () async {
    for (final readFailsFirst in [true, false]) {
      final term = Terminal();
      final socket = _Socket();
      final active = _connection(term, socket: socket);
      bindTelnetTerminal(active);
      term.textInput('input');
      if (readFailsFirst) {
        socket.read.addError(const SocketException('read'));
      }
      socket.writeDone.completeError(const SocketException('write'));
      await active.done;
      expect(socket.destroyed, isTrue);
      socket.read.add(utf8.encode('late'));
      expect(term.buffer.getText().trim(), isEmpty);
      expect(socket.sent, ['input']);
      await socket.read.close();
    }
  });

  testWidgets('a silent SSH banner or authentication cannot stall retries',
      (tester) async {
    final wait = ReconnectAuthWait(const Duration(seconds: 4));
    final ready = Completer<void>();
    final assertion =
        expectLater(wait.wait(ready.future), throwsA(isA<TimeoutException>()));
    await tester.pump(const Duration(seconds: 4));
    await assertion;
    ready.complete();
    await tester.pump();
  });

  testWidgets('verification and MFA prompts suspend the reconnect timer',
      (tester) async {
    final wait = ReconnectAuthWait(const Duration(seconds: 4));
    final ready = Completer<void>();
    final result = wait.wait(ready.future);
    for (var i = 0; i < 2; i++) {
      await tester.pump(const Duration(seconds: 3));
      final answer = Completer<bool>();
      final decision = wait.prompt(() => answer.future);
      await tester.pump(const Duration(minutes: 1));
      answer.complete(true);
      expect(await decision, isTrue);
    }
    await tester.pump(const Duration(seconds: 3));
    ready.complete();
    await result;
  });
}

ActiveTerminalSession _connection(Terminal term,
        {_Shell? shell, _Socket? socket, bool managed = false}) =>
    ActiveTerminalSession(
      id: 'tab',
      host: HostProfile({
        'startupCommand': 'setup',
        '_ephemeralTerminal': managed,
        'protocol': socket == null ? 'ssh' : 'telnet',
      }),
      terminal: term,
      verifyHostKey: (_, __, ___) async => true,
      keyboardInteractive: null,
      sshSession: shell,
      telnetSocket: socket,
    );

class _Shell extends Fake implements SSHSession {
  final input = <String>[];
  final sizes = <(int, int)>[];
  final output = StreamController<Uint8List>(sync: true);
  final errors = StreamController<Uint8List>(sync: true);
  final closed = Completer<void>();
  @override
  Stream<Uint8List> get stdout => output.stream;
  @override
  Stream<Uint8List> get stderr => errors.stream;
  @override
  Future<void> get done => closed.future;
  @override
  void close() => closed.complete();
  @override
  void write(Uint8List data) => input.add(utf8.decode(data));
  @override
  void resizeTerminal(int width, int height,
          [int pixelWidth = 0, int pixelHeight = 0]) =>
      sizes.add((width, height));
}

class _Socket extends Fake implements Socket {
  final read = StreamController<Uint8List>(sync: true);
  final writeDone = Completer<void>();
  final sent = <String>[];
  bool destroyed = false;
  @override
  void destroy() => destroyed = true;
  @override
  Future<void> get done => writeDone.future;
  @override
  void add(List<int> data) => sent.add(utf8.decode(data));
  @override
  StreamSubscription<Uint8List> listen(void Function(Uint8List)? onData,
          {Function? onError, void Function()? onDone, bool? cancelOnError}) =>
      read.stream.listen(onData,
          onError: onError, onDone: onDone, cancelOnError: cancelOnError);
}
