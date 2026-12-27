import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:netcatty_mobile/application/session_controller.dart';
import 'package:netcatty_mobile/application/settings_controller.dart';
import 'package:netcatty_mobile/application/vault_controller.dart';
import 'package:netcatty_mobile/domain/models/host.dart';
import 'package:netcatty_mobile/domain/models/settings.dart';
import 'package:netcatty_mobile/infrastructure/ssh/ssh_service.dart';
import 'package:netcatty_mobile/infrastructure/storage/vault_repository.dart';
import 'package:netcatty_mobile/presentation/localization/localized_widgets.dart';
import 'package:netcatty_mobile/presentation/screens/terminal_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xterm2/xterm.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('pending connections remain separate selectable tabs', () {
    final host = _host('pending', '新服务器');
    final pending = PendingTerminalConnection(id: 'pending-1', host: host);
    final state = SessionState(
      pendingConnections: [pending],
      activePendingId: pending.id,
    );

    expect(state.tabCount, 1);
    expect(state.selectedPending, same(pending));
    expect(state.copyWith(activePendingId: null).selectedPending, isNull);
    expect(state.copyWith(activePendingId: null).pendingConnections, [pending]);
  });

  test('cancelling a pending connection removes its tab and stops transport',
      () async {
    SharedPreferences.setMockInitialValues({});
    final repository = await VaultRepository.open();
    final host = _host('cancel', '等待连接');
    final pending = PendingTerminalConnection(id: 'pending-cancel', host: host);
    final service = _TrackingSshService();
    final container = ProviderContainer(
      overrides: [
        vaultRepositoryProvider.overrideWithValue(repository),
        sessionControllerProvider.overrideWith(
          (ref) => _SeededSessionController(
            ref.read(vaultControllerProvider.notifier),
            ref,
            SessionState(
              pendingConnections: [pending],
              activePendingId: pending.id,
            ),
            service: service,
          ),
        ),
      ],
    );
    addTearDown(container.dispose);

    container
        .read(sessionControllerProvider.notifier)
        .cancelPendingConnection(pending.id);

    expect(service.cancelledIds, [pending.id]);
    expect(
      container.read(sessionControllerProvider).pendingConnections,
      isEmpty,
    );
    expect(container.read(sessionControllerProvider).activePendingId, isNull);
  });

  for (final lateSuccess in [true, false]) {
    test(
        'closing the last tab during reconnect ignores a late ${lateSuccess ? "success" : "failure"}',
        () async {
      SharedPreferences.setMockInitialValues({});
      final repository = await VaultRepository.open();
      final service = _DelayedSshService();
      ActiveTerminalSession session() => ActiveTerminalSession(
            id: 'reconnecting',
            host: _host('host', 'Test'),
            terminal: Terminal(),
            verifyHostKey: _acceptHostKey,
            keyboardInteractive: null,
          );
      final old = session()..connected = false;
      final container = ProviderContainer(overrides: [
        vaultRepositoryProvider.overrideWithValue(repository),
        sessionControllerProvider
            .overrideWith((ref) => _SeededSessionController(
                  ref.read(vaultControllerProvider.notifier),
                  ref,
                  SessionState(sessions: [old]),
                  service: service,
                )),
      ]);
      addTearDown(container.dispose);
      final controller = container.read(sessionControllerProvider.notifier);
      final pending = controller.reconnectDisconnected();
      await service.started.future;
      final closing = controller.close(0);
      expect(container.read(sessionControllerProvider).sessions, isEmpty);
      expect(service.cancelledIds, [old.id]);
      final replacement = session();
      if (lateSuccess) {
        service.result.complete(replacement);
      } else {
        service.result.completeError(const ConnectionCancelledException());
      }
      await Future.wait([closing, pending]);
      final state = container.read(sessionControllerProvider);
      expect(state.sessions, isEmpty);
      expect(state.error, isNull);
      if (lateSuccess) expect(replacement.closedByUser, isTrue);
    });
  }

  test('commands can target a captured session instead of the active tab',
      () async {
    SharedPreferences.setMockInitialValues({});
    final repository = await VaultRepository.open();
    final firstOutput = <String>[];
    final secondOutput = <String>[];
    final firstTerminal = Terminal()..onOutput = firstOutput.add;
    final secondTerminal = Terminal()..onOutput = secondOutput.add;
    final first = ActiveTerminalSession(
      id: 'session-first',
      host: HostProfile.create(
        id: 'first',
        label: 'First',
        hostname: 'first.example.com',
        username: 'root',
        port: 22022,
      ),
      terminal: firstTerminal,
      verifyHostKey: _acceptHostKey,
      keyboardInteractive: null,
    );
    final second = ActiveTerminalSession(
      id: 'session-second',
      host: _host('second', 'Second'),
      terminal: secondTerminal,
      verifyHostKey: _acceptHostKey,
      keyboardInteractive: null,
    );
    final container = ProviderContainer(
      overrides: [
        vaultRepositoryProvider.overrideWithValue(repository),
        sessionControllerProvider.overrideWith(
          (ref) => _SeededSessionController(
            ref.read(vaultControllerProvider.notifier),
            ref,
            SessionState(sessions: [first, second], activeIndex: 1),
          ),
        ),
      ],
    );
    addTearDown(container.dispose);
    final controller = container.read(sessionControllerProvider.notifier);

    controller.sendToSession(first.id, 'ss -lntp');
    controller.send('pwd', enter: true);

    expect(firstOutput, ['ss -lntp']);
    expect(secondOutput, ['pwd\r']);
    expect(
      () => controller.sendToSession('closed-session', 'whoami'),
      throwsStateError,
    );
  });

  test('terminal session tabs reorder without changing the active session',
      () async {
    SharedPreferences.setMockInitialValues({});
    final repository = await VaultRepository.open();
    final first = ActiveTerminalSession(
      id: 'session-first',
      host: _host('first', 'First'),
      terminal: Terminal(),
      verifyHostKey: _acceptHostKey,
      keyboardInteractive: null,
    );
    final second = ActiveTerminalSession(
      id: 'session-second',
      host: _host('second', 'Second'),
      terminal: Terminal(),
      verifyHostKey: _acceptHostKey,
      keyboardInteractive: null,
    );
    final pending = PendingTerminalConnection(
      id: 'pending-third',
      host: _host('third', 'Third'),
    );
    final container = ProviderContainer(
      overrides: [
        vaultRepositoryProvider.overrideWithValue(repository),
        sessionControllerProvider.overrideWith(
          (ref) => _SeededSessionController(
            ref.read(vaultControllerProvider.notifier),
            ref,
            SessionState(
              sessions: [first, second],
              activeIndex: 1,
              pendingConnections: [pending],
            ),
          ),
        ),
      ],
    );
    addTearDown(container.dispose);
    final controller = container.read(sessionControllerProvider.notifier);

    controller.reorderSessionTab(0, 1);
    var state = container.read(sessionControllerProvider);
    expect(state.sessions.map((session) => session.id), [second.id, first.id]);
    expect(state.active?.id, second.id);

    controller.reorderSessionTab(0, 2);
    state = container.read(sessionControllerProvider);
    expect(state.sessions.map((session) => session.id), [first.id, second.id]);
    expect(state.active?.id, second.id);
    expect(state.pendingConnections.single.id, pending.id);

    controller.reorderSessionTab(2, 0);
    expect(
      container
          .read(sessionControllerProvider)
          .sessions
          .map((session) => session.id),
      [first.id, second.id],
    );
  });

  Future<void> pumpTerminals(
    WidgetTester tester,
    List<ActiveTerminalSession> sessions, {
    bool tapToKeyboard = true,
  }) async {
    SharedPreferences.setMockInitialValues({});
    final repository = await VaultRepository.open();
    if (!tapToKeyboard) {
      await repository
          .saveSettings(const AppSettings(terminalTapToKeyboard: false));
    }
    await tester.pumpWidget(ProviderScope(
      overrides: [
        vaultRepositoryProvider.overrideWithValue(repository),
        sessionControllerProvider
            .overrideWith((ref) => _SeededSessionController(
                  ref.read(vaultControllerProvider.notifier),
                  ref,
                  SessionState(sessions: sessions),
                )),
      ],
      child: const MaterialApp(home: Scaffold(body: TerminalScreen())),
    ));
    await tester.pump();
  }

  ActiveTerminalSession session(String name) => ActiveTerminalSession(
        id: name,
        host: _host(name, name),
        terminal: Terminal(),
        verifyHostKey: _acceptHostKey,
        keyboardInteractive: null,
      );

  testWidgets('landscape keyboard leaves usable terminal space and all tools',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(844, 390);
    tester.view.padding = const FakeViewPadding(left: 47, right: 47);
    tester.view.viewInsets = const FakeViewPadding(bottom: 205);
    addTearDown(tester.view.reset);
    final first = session('long-host-name-' * 12);
    await pumpTerminals(tester, [first, session('second')]);
    await tester.pumpAndSettle();
    final pane = tester.getRect(find.byType(TerminalView));
    expect(pane.height, greaterThan(80));
    expect(pane.left, greaterThanOrEqualTo(47));
    expect(pane.right, lessThanOrEqualTo(797));
    expect(find.text('second').hitTestable(), findsOneWidget);
    expect(find.text('Ctrl+C').hitTestable(), findsOneWidget);
    await tester
        .tap(find.byKey(const ValueKey('terminal-action-toggle-tools')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('terminal-action-ai')).hitTestable(),
        findsOneWidget);
    expect(
        find
            .byKey(const ValueKey('terminal-action-hide-keyboard'))
            .hitTestable(),
        findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('terminal-action-edit')));
    await tester.pumpAndSettle();
    expect(find.text('保存快捷键').hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('holding text keeps the keyboard hidden until a fresh tap',
      (tester) async {
    final first = session('First');
    await pumpTerminals(tester, [first]);
    final view = find.byType(TerminalView);
    final keyboard =
        find.byKey(const ValueKey('terminal-action-hide-keyboard'));
    final copy = find.byKey(const ValueKey('copy-terminal-selection'));
    final paste = find.byKey(const ValueKey('paste-terminal-clipboard'));
    final terminal = first.terminal;
    terminal.write('\r\n' * (terminal.viewHeight - 1));
    terminal.write('bottom');
    await tester.pump();
    await tester.tap(keyboard);
    await tester.pumpAndSettle();
    expect(tester.testTextInput.isVisible, isFalse);

    final render = tester.state<TerminalViewState>(view).renderTerminal;
    final word = render.localToGlobal(
      render.getOffset(CellOffset(2, terminal.buffer.height - 1)) +
          Offset(0, render.cellSize.height / 2),
    );
    final hold = await tester.startGesture(word);
    await tester.pump(const Duration(milliseconds: 200));
    expect(tester.testTextInput.isVisible, isFalse);
    await tester.pump(const Duration(milliseconds: 400));
    await hold.up();
    await tester.pump();
    expect(copy, findsOneWidget);
    expect(tester.testTextInput.isVisible, isFalse);
    await tester.tapAt(tester.getCenter(view));
    await tester.pump();
    expect(copy, findsNothing);
    expect(tester.testTextInput.isVisible, isFalse);

    final blank = tester.getTopRight(view) + const Offset(-30, 30);
    await tester.longPressAt(blank);
    await tester.pump();
    expect(paste, findsOneWidget);
    expect(copy, findsNothing);
    expect(tester.testTextInput.isVisible, isFalse);
    await tester.tapAt(tester.getCenter(view));
    await tester.pumpAndSettle();
    expect(paste, findsNothing);
    expect(tester.testTextInput.isVisible, isTrue);
  });

  testWidgets('a wrapped selection spanning the viewport keeps its menu',
      (tester) async {
    final first = session('First');
    await pumpTerminals(tester, [first]);
    final view = find.byType(TerminalView);
    final terminal = first.terminal;
    final word = 'x' * (terminal.viewWidth * terminal.viewHeight * 3);
    terminal.write(word);
    await tester.pumpAndSettle();
    final terminalView = tester.widget<TerminalView>(view);
    final scroll = terminalView.scrollController!;
    final halfway = scroll.position.maxScrollExtent / 2;
    scroll.jumpTo(halfway);
    await tester.pump();
    final middle = tester.getCenter(view);
    await tester.longPressAt(middle);
    await tester.pump();
    final selection = terminalView.controller!.selectionFor(terminal.buffer);
    expect(selection, isNotNull);
    expect(terminal.buffer.getText(selection), word);
    expect(find.byKey(const ValueKey('terminal-selection-handle-start')),
        findsNothing);
    expect(find.byKey(const ValueKey('terminal-selection-handle-end')),
        findsNothing);
    final copy = find.byKey(const ValueKey('copy-terminal-selection'));
    final paste = find.byKey(const ValueKey('paste-terminal-clipboard'));
    expect(copy, findsOneWidget);
    expect(paste, findsOneWidget);
    expect(tester.getRect(view).contains(tester.getCenter(copy)), isTrue);
    await tester
        .tap(find.byKey(const ValueKey('terminal-action-hide-keyboard')));
    await tester.pumpAndSettle();
    expect(terminalView.controller!.selection, isNull);
    expect(copy, findsNothing);
    await tester.tapAt(middle);
    await tester.pumpAndSettle();
    expect(tester.testTextInput.isVisible, isFalse);
    expect(scroll.offset, closeTo(halfway, 1));

    scroll.jumpTo(scroll.position.maxScrollExtent);
    // Start a new gesture outside the preceding tap's double-tap window.
    await tester.pump(const Duration(milliseconds: 400));
    final swipe = await tester.startGesture(middle);
    await tester.pump(const Duration(milliseconds: 200));
    await swipe.moveBy(const Offset(0, 30));
    await tester.pump(const Duration(milliseconds: 50));
    await swipe.moveBy(const Offset(0, 90));
    await swipe.up();
    await tester.pumpAndSettle();
    expect(scroll.offset, lessThan(scroll.position.maxScrollExtent));
    expect(tester.testTextInput.isVisible, isFalse);
    expect(paste, findsNothing);
  });

  testWidgets(
      'split target follows taps with keyboard disabled and stays vertical in portrait',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(393, 852);
    addTearDown(tester.view.reset);
    final first = session('First');
    final second = session('Second');
    final sent = <String>[];
    second.terminal.onOutput = sent.add;
    await pumpTerminals(tester, [first, second], tapToKeyboard: false);
    await tester.tap(find.byKey(const ValueKey('terminal-action-split')));
    await tester.pumpAndSettle();
    final panes = find.byType(TerminalView);
    await tester.tap(panes.last);
    await tester.pumpAndSettle();
    expect(tester.testTextInput.isVisible, isFalse);
    await tester.tap(find.text('Ctrl+C'));
    await tester.pump();
    expect(sent, ['\x03']);
    tester.view.viewInsets = const FakeViewPadding(bottom: 366);
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 200));
    expect(tester.getCenter(panes.first).dy,
        lessThan(tester.getCenter(panes.last).dy));
    expect(tester.getCenter(panes.first).dx, tester.getCenter(panes.last).dx);
  });

  testWidgets('long press in a split pane preserves keyboard focus',
      (tester) async {
    final first = session('First');
    final second = session('Second');
    await pumpTerminals(tester, [first, second]);
    await tester.tap(find.byKey(const ValueKey('terminal-action-split')));
    await tester.pumpAndSettle();
    final panes = find.byType(TerminalView);
    expect(panes, findsNWidgets(2));
    await tester.tap(panes.first);
    await tester.pumpAndSettle();
    final firstFocus = tester.widget<TerminalView>(panes.first).focusNode!;
    expect(firstFocus.hasFocus, isTrue);
    await tester.longPress(panes.last);
    await tester.pump();
    final paste = find.byKey(const ValueKey('paste-terminal-clipboard'));
    expect(
        tester.getRect(panes.last).contains(tester.getCenter(paste)), isTrue);
    expect(firstFocus.hasFocus, isTrue);
    await tester.tap(panes.first);
    await tester.pump();
    expect(paste, findsNothing);
    await tester.tap(panes.last);
    await tester.pumpAndSettle();
    expect(tester.widget<TerminalView>(panes.last).focusNode!.hasFocus, isTrue);
    expect(tester.widget<TerminalView>(panes.first).terminal,
        same(first.terminal));
    final primaryOutput = <String>[], secondaryOutput = <String>[];
    first.terminal.onOutput = primaryOutput.add;
    second.terminal.onOutput = secondaryOutput.add;
    await tester.tap(find.text('Ctrl+C'));
    await tester.pump();
    expect(primaryOutput, isEmpty);
    expect(secondaryOutput, ['\x03']);
    await tester.tap(panes.first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Esc'));
    await tester.pump();
    expect(primaryOutput, ['\x1b']);
    expect(secondaryOutput, ['\x03']);
  });

  List<String> captureCopies(WidgetTester tester) {
    final messenger = tester.binding.defaultBinaryMessenger;
    final copied = <String>[];
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied.add(call.arguments['text'] as String);
      }
      if (call.method == 'Clipboard.getData') fail('unexpected paste');
      return null;
    });
    addTearDown(() =>
        messenger.setMockMethodCallHandler(SystemChannels.platform, null));
    return copied;
  }

  testWidgets('iPhone Select Line copies one complete soft-wrapped command',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    tester.view.viewInsets = const FakeViewPadding(bottom: 336);
    addTearDown(tester.view.reset);
    final target = session('First');
    final sent = <String>[];
    final terminal = target.terminal..onOutput = sent.add;
    await pumpTerminals(tester, [target]);
    await tester.pumpAndSettle();
    final width = terminal.viewWidth;
    final command = '  echo ${'x' * width} middle ${'z' * (width * 2)} 中文  ';
    terminal.write('before\r\n$command\r\nafter');
    await tester.pumpAndSettle();
    final copied = captureCopies(tester);
    final pane = find.byType(TerminalView);
    final render = tester.state<TerminalViewState>(pane).renderTerminal;
    // The word "middle" starts eight cells into the first continuation row.
    final word = render.localToGlobal(render.getOffset(const CellOffset(9, 2)) +
        Offset(0, render.cellSize.height / 2));
    await tester.longPressAt(word);
    await tester.pump();
    final controller = tester.widget<TerminalView>(pane).controller!;
    String selectedText() =>
        terminal.buffer.getText(controller.selectionFor(terminal.buffer)!);
    expect(selectedText(), 'middle');
    final selectLine = find.byKey(const ValueKey('select-terminal-line'));
    expect(selectLine.hitTestable(), findsOneWidget);
    await tester.tap(selectLine);
    await tester.pump();
    expect(selectedText(), command);
    expect(copied, isEmpty);
    await tester.tap(find.byKey(const ValueKey('copy-terminal-selection')));
    await tester.pump();
    expect(copied, [command]);
    expect(sent, isEmpty);
    expect(controller.selection, isNull);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('snapshot Select All fits narrow iPhones with large English text',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 568);
    addTearDown(tester.view.reset);
    final language = NetcattyLocalizations.language;
    NetcattyLocalizations.use('en');
    addTearDown(() => NetcattyLocalizations.use(language));
    final first = session('First');
    await pumpTerminals(tester, [first], tapToKeyboard: false);
    first.terminal.write('\x1b[?1049h\x1b[Halpha beta');
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('copy-terminal-selection')));
    await tester.pumpAndSettle();
    tester.platformDispatcher.textScaleFactorTestValue = 1.6;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final snapshot = tester
        .widget<TextField>(find.byKey(const ValueKey('terminal-copy-snapshot')))
        .controller!;
    snapshot.selection = const TextSelection(baseOffset: 0, extentOffset: 5);
    await tester.pumpAndSettle();
    final selectAll =
        find.byKey(const ValueKey('select-all-terminal-snapshot'));
    expect(selectAll.hitTestable(), findsOneWidget);
    expect(find.descendant(of: selectAll, matching: find.text('Select all')),
        findsOneWidget);
    await tester.tap(selectAll);
    await tester.pumpAndSettle();
    expect(snapshot.selection.textInside(snapshot.text), snapshot.text);
    expect(tester.takeException(), isNull);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  for (final split in [false, true]) {
    testWidgets(
      split
          ? 'iPhone Select All on blank space only copies the held split pane'
          : 'iPhone Select All expands a word to include offscreen history and soft wraps',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize =
            split ? const Size(568, 320) : const Size(390, 844);
        if (split) {
          tester.view.padding = const FakeViewPadding(left: 47, right: 47);
        } else {
          tester.view.viewInsets = const FakeViewPadding(bottom: 336);
        }
        addTearDown(tester.view.reset);
        final first = session('First'), second = session('Second');
        final sent = <String>[];
        first.terminal.onOutput = sent.add;
        second.terminal.onOutput = sent.add;
        await pumpTerminals(tester, [first, second], tapToKeyboard: !split);
        if (split) {
          await tester.tap(find.byKey(const ValueKey('terminal-action-split')));
        }
        await tester.pumpAndSettle();
        final views = find.byType(TerminalView);
        expect(views, findsNWidgets(split ? 2 : 1));
        final pane = views.last;
        final view = tester.widget<TerminalView>(pane);
        final terminal = view.terminal;
        expect(terminal, same(split ? second.terminal : first.terminal));
        (split ? first : second).terminal.write('unrelated output');
        final lines = [
          'start',
          if (!split) ...[
            'echo ${'x' * (terminal.viewWidth * 3 + 1)}',
            for (var i = 0; i < 3 * terminal.viewHeight; i++) 'line $i',
          ],
          '',
          'end 中文',
        ];
        terminal.write(lines.join('\r\n'));
        await tester.pumpAndSettle();
        final copied = captureCopies(tester);
        final scroll = view.scrollController!;
        if (split) {
          await tester
              .longPressAt(tester.getBottomRight(pane) - const Offset(24, 20));
        } else {
          expect(tester.testTextInput.isVisible, isTrue);
          expect(scroll.position.maxScrollExtent, greaterThan(0));
          scroll.jumpTo(scroll.position.maxScrollExtent / 2);
          await tester.pump();
          // Both ends of the complete buffer are outside the viewport.
          final render = tester.state<TerminalViewState>(pane).renderTerminal;
          final row = render.getCellOffset(render.size.center(Offset.zero)).y;
          await tester.longPressAt(render.localToGlobal(
              render.getOffset(CellOffset(2, row)) +
                  Offset(0, render.cellSize.height / 2)));
        }
        await tester.pump();
        final selectAll = find.byKey(const ValueKey('select-all-terminal'));
        final copy = find.byKey(const ValueKey('copy-terminal-selection'));
        expect(copy, split ? findsNothing : findsOneWidget);
        expect(selectAll.hitTestable(), findsOneWidget);
        expect(
            tester.getRect(pane).contains(tester.getCenter(selectAll)), isTrue);
        final offset = scroll.offset;
        await tester.tap(selectAll);
        await tester.pump();
        final selection = view.controller!.selectionFor(terminal.buffer);
        expect(selection, isNotNull);
        expect(terminal.buffer.getText(selection), lines.join('\n'));
        expect(copied, isEmpty);
        expect(scroll.offset, closeTo(offset, 1));
        expect(copy.hitTestable(), findsOneWidget);
        expect(tester.getRect(pane).contains(tester.getCenter(copy)), isTrue);
        await tester.tap(copy);
        await tester.pump();
        expect(copied, [lines.join('\n')]);
        expect(sent, isEmpty);
        expect(view.controller!.selection, isNull);
        expect(copy, findsNothing);
        expect(tester.takeException(), isNull);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.iOS),
    );
  }

  testWidgets('long press pastes on blank cells and copies next to a selection',
      (tester) async {
    final first = session('First');
    final second = session('Second');
    final sent = <String>[];
    first.terminal.onOutput = sent.add;
    second.terminal.onOutput = sent.add;
    first.terminal.write('alpha beta\x1b[?2004h');
    await pumpTerminals(tester, [first, second]);

    final messenger = tester.binding.defaultBinaryMessenger;
    String? copied;
    var reads = 0;
    final delayed = Completer<void>();
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied = call.arguments['text'] as String;
      }
      if (call.method == 'Clipboard.getData') {
        reads++;
        if (reads > 1) await delayed.future;
        return {'text': 'hello'};
      }
      return null;
    });
    addTearDown(() =>
        messenger.setMockMethodCallHandler(SystemChannels.platform, null));
    final view = find.byType(TerminalView);
    final paste = find.byKey(const ValueKey('paste-terminal-clipboard'));
    final copy = find.byKey(const ValueKey('copy-terminal-selection'));
    final blank = tester.getBottomRight(view) - const Offset(18, 18);
    await tester.longPressAt(blank);
    await tester.pump();
    expect(paste, findsOneWidget);
    expect(copy, findsNothing);
    expect(tester.getRect(view).contains(tester.getCenter(paste)), isTrue);
    expect(reads, 0);
    await tester.tapAt(tester.getCenter(view));
    await tester.pump();
    expect(paste, findsNothing);
    await tester.longPressAt(blank);
    await tester.pump();
    first.input.setModifiers({'ctrl'});
    await tester.tap(paste);
    await tester.pump();
    expect(sent, ['\x1b[200~hello\x1b[201~']);
    expect(first.input.modifiers, isEmpty);
    expect(paste, findsNothing);

    final render = tester.state<TerminalViewState>(view).renderTerminal;
    final word = render.localToGlobal(render.getOffset(const CellOffset(2, 0)) +
        Offset(0, render.cellSize.height / 2));
    await tester.longPressAt(word);
    await tester.pump();
    expect(paste, findsOneWidget);
    expect(copy, findsOneWidget);
    expect((tester.getCenter(copy) - word).distance, lessThan(110));
    await tester.tap(copy);
    await tester.pump();
    expect(copied, 'alpha');
    expect(copy, findsNothing);
    expect(reads, 1);

    // An iOS permission prompt can resolve after switching tabs.
    await tester.tap(find.byTooltip('粘贴'));
    await tester.pump();
    expect(reads, 2);
    await tester.tap(find.text('Second'));
    await tester.pump();
    delayed.complete();
    await tester.pump();
    expect(sent, hasLength(1));
  });

  testWidgets(
    'connection progress is a dialog in its tab and existing terminal stays usable',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final repository = await VaultRepository.open();
      final existingHost = _host('existing', '已有终端');
      final pendingHost = _host('pending', '正在连接');
      final existing = ActiveTerminalSession(
        id: 'session-1',
        host: existingHost,
        terminal: Terminal(),
        verifyHostKey: _acceptHostKey,
        keyboardInteractive: null,
      );
      existing.terminal.write('alpha beta gamma');
      final pending = PendingTerminalConnection(
        id: 'pending-1',
        host: pendingHost,
      );
      final initialState = SessionState(
        sessions: [existing],
        pendingConnections: [pending],
        activePendingId: pending.id,
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            vaultRepositoryProvider.overrideWithValue(repository),
            sessionControllerProvider.overrideWith(
              (ref) => _SeededSessionController(
                ref.read(vaultControllerProvider.notifier),
                ref,
                initialState,
              ),
            ),
          ],
          child: const MaterialApp(
            home: Scaffold(body: TerminalScreen()),
          ),
        ),
      );
      await tester.pump();

      expect(
        find.byKey(const ValueKey('terminal-connection-status-dialog')),
        findsOneWidget,
      );
      expect(find.text('正在建立安全连接…'), findsOneWidget);
      expect(
        find.text('连接会在此标签页中完成，其他终端会话不会受到影响。'),
        findsNothing,
      );
      expect(find.text('已有终端'), findsOneWidget);
      expect(find.text('正在连接'), findsWidgets);
      expect(find.byType(ReorderableListView), findsOneWidget);
      expect(
        find.byKey(const ValueKey('terminal-tab-session-1')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('pending-terminal-tab-pending-1')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('cancel-pending-connection')),
        findsOneWidget,
      );

      await tester.tap(
        find.byKey(const ValueKey('cancel-pending-connection')),
      );
      await tester.pump();

      expect(
        find.byKey(const ValueKey('terminal-connection-status-dialog')),
        findsNothing,
      );
      expect(find.byType(TerminalView), findsOneWidget);

      await tester.tap(find.text('已有终端'));
      await tester.pump();

      expect(
        find.byKey(const ValueKey('terminal-connection-status-dialog')),
        findsNothing,
      );
      expect(find.byType(TerminalView), findsOneWidget);
      expect(find.text('正在连接'), findsNothing);
      expect(
        tester.widget<TerminalView>(find.byType(TerminalView)).deleteDetection,
        isTrue,
      );

      final terminalState = tester.state<TerminalViewState>(
        find.byType(TerminalView),
      );
      final renderTerminal = terminalState.renderTerminal;
      final wordPosition = renderTerminal.localToGlobal(
        renderTerminal.getOffset(const CellOffset(2, 0)) +
            Offset(
              renderTerminal.cellSize.width / 2,
              renderTerminal.cellSize.height / 2,
            ),
      );
      await tester.longPressAt(wordPosition);
      await tester.pump();

      final startHandle = find.byKey(
        const ValueKey('terminal-selection-handle-start'),
      );
      final endHandle = find.byKey(
        const ValueKey('terminal-selection-handle-end'),
      );
      expect(startHandle, findsOneWidget);
      expect(endHandle, findsOneWidget);
      final endBeforeDrag = tester.getCenter(endHandle);

      await tester.drag(
        endHandle,
        Offset(renderTerminal.cellSize.width * 4, 0),
      );
      await tester.pump();

      expect(tester.getCenter(endHandle).dx, greaterThan(endBeforeDrag.dx));
      expect(
        find.byKey(const ValueKey('copy-terminal-selection')),
        findsOneWidget,
      );

      // tmux uses the alternate screen. A swipe must never become arrow keys,
      // including when the remote application has not enabled mouse reporting.
      final sent = <String>[];
      existing.terminal.onOutput = sent.add;
      existing.terminal.write('\x1b[?1049h\x1b[Halpha beta gamma');
      await tester.pump();
      sent.clear();
      await tester.drag(find.byType(TerminalView), const Offset(0, -100));
      await tester.pump();
      expect(sent, isEmpty);

      // With tmux mouse reporting enabled, scroll events still reach tmux,
      // but touching text does not send a remote click that disrupts selection.
      existing.terminal.write('\x1b[?1000h\x1b[?1006h');
      await tester.pump();
      final viewBeforeScroll =
          tester.widget<TerminalView>(find.byType(TerminalView));
      await tester.drag(find.byType(TerminalView), const Offset(0, -100));
      await tester.pump();
      expect(tester.widget<TerminalView>(find.byType(TerminalView)),
          same(viewBeforeScroll));
      expect(sent, isNotEmpty);
      expect(sent.every((event) => event.startsWith('\x1b[<')), isTrue);
      expect(
          find.byKey(const ValueKey('terminal-copy-snapshot')), findsNothing);
      sent.clear();
      final hold = await tester.startGesture(wordPosition);
      await tester.pump(const Duration(milliseconds: 200));
      existing.terminal.write('\x1b[Halpha beta updated');
      await tester.pump(const Duration(milliseconds: 400));
      await hold.up();
      await tester.pumpAndSettle();
      expect(sent, isEmpty);
      expect(find.byKey(const ValueKey('copy-terminal-selection')),
          findsOneWidget);
      String? copiedText;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copiedText = (call.arguments as Map)['text'] as String;
          }
          return null;
        },
      );
      addTearDown(() => tester.binding.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null));
      final snapshot = tester.widget<TextField>(
          find.byKey(const ValueKey('terminal-copy-snapshot')));
      expect(snapshot.readOnly, isTrue);
      final captured = snapshot.controller!.text;
      // Snapshot is captured after recognizing a hold, not on every touch-down.
      expect(captured, contains('alpha beta updated'));
      // A tmux redraw must not change the text being selected/copied.
      existing.terminal.write('\x1b[2J\x1b[Hnew tmux output');
      await tester.pump();
      expect(snapshot.controller!.text, captured);
      snapshot.controller!.selection =
          const TextSelection(baseOffset: 0, extentOffset: 5);
      await tester.pump();
      await tester
          .tap(find.byKey(const ValueKey('select-all-terminal-snapshot')));
      await tester.pump();
      expect(
          snapshot.controller!.selection.textInside(snapshot.controller!.text),
          captured);
      expect(copiedText, isNull);
      expect(sent, isEmpty);
      snapshot.controller!.selection =
          const TextSelection(baseOffset: 0, extentOffset: 5);
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('copy-terminal-snapshot')));
      await tester.pumpAndSettle();
      expect(copiedText, 'alpha');
      // Explicit entry also works without an xterm selection, and supports copy all.
      await tester.tap(find.byKey(const ValueKey('copy-terminal-selection')));
      await tester.pumpAndSettle();
      final updated = tester
          .widget<TextField>(
              find.byKey(const ValueKey('terminal-copy-snapshot')))
          .controller!
          .text;
      expect(updated, contains('new tmux output'));
      await tester.tap(find.byKey(const ValueKey('copy-terminal-snapshot')));
      await tester.pumpAndSettle();
      expect(copiedText, updated);
      existing.terminal.write('\x1b[?1000l\x1b[?1006l\x1b[?1049l');
      await tester.pump();

      expect(
        find.byKey(const ValueKey('terminal-tab-strip')),
        findsOneWidget,
      );
      await tester.tap(
        find.byKey(const ValueKey('terminal-action-fullscreen')),
      );
      await tester.pump();

      expect(
        find.byKey(const ValueKey('terminal-tab-strip')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('terminal-floating-performance')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('terminal-performance-monitor')),
        findsOneWidget,
      );
      expect(find.byTooltip('退出全屏'), findsOneWidget);
    },
  );

  for (final brightness in Brightness.values) {
    testWidgets(
      'custom background makes the xterm canvas transparent in ${brightness.name} mode',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final repository = await VaultRepository.open();
        final settingsController = _SeededSettingsController(
          repository,
          const AppSettings(
            customBackgroundEnabled: true,
            customBackgroundPath: '/app/background.jpg',
            customBackgroundScope: 'terminal',
          ),
        );
        final session = ActiveTerminalSession(
          id: 'transparent-${brightness.name}',
          host: _host('transparent', '透明终端'),
          terminal: Terminal(),
          verifyHostKey: _acceptHostKey,
          keyboardInteractive: null,
        );

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              vaultRepositoryProvider.overrideWithValue(repository),
              settingsControllerProvider.overrideWith(
                (ref) => settingsController,
              ),
              sessionControllerProvider.overrideWith(
                (ref) => _SeededSessionController(
                  ref.read(vaultControllerProvider.notifier),
                  ref,
                  SessionState(sessions: [session]),
                ),
              ),
            ],
            child: MaterialApp(
              theme: ThemeData(brightness: brightness),
              home: const Scaffold(body: TerminalScreen()),
            ),
          ),
        );
        await tester.pump();

        final terminalView = tester.widget<TerminalView>(
          find.byType(TerminalView),
        );
        expect(terminalView.backgroundOpacity, 0);
        expect(terminalView.theme.background, isNot(Colors.transparent));
        expect(terminalView.theme.background.toARGB32() >>> 24, 255);
        expect(
          tester
              .widget<Material>(
                find.byKey(
                  const ValueKey('terminal-special-keys-surface'),
                ),
              )
              .color,
          Colors.transparent,
        );
      },
    );
  }

  testWidgets('secure keyboard change recreates and persists the IME mode',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final repository = await VaultRepository.open();
    await repository.saveSettings(
      const AppSettings(uiThemeId: 'catppuccin', terminalFontSize: 18),
    );
    final settingsController = _SeededSettingsController(repository);
    final host = _host('secure', '安全终端');
    final session = ActiveTerminalSession(
      id: 'secure-session',
      host: host,
      terminal: Terminal(),
      verifyHostKey: _acceptHostKey,
      keyboardInteractive: null,
    );
    final initialState = SessionState(sessions: [session]);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          vaultRepositoryProvider.overrideWithValue(repository),
          settingsControllerProvider.overrideWith(
            (ref) => settingsController,
          ),
          sessionControllerProvider.overrideWith(
            (ref) => _SeededSessionController(
              ref.read(vaultControllerProvider.notifier),
              ref,
              initialState,
            ),
          ),
        ],
        child: const MaterialApp(
          home: Scaffold(body: TerminalScreen()),
        ),
      ),
    );
    await tester.pump();

    final normalView = find.byType(TerminalView);
    // Keyboard suggestions are on by default: plain text keyboard (no
    // email-style completions) that keeps the typed word.
    expect(
      tester.widget<TerminalView>(normalView).keyboardType,
      TextInputType.text,
    );
    expect(tester.widget<TerminalView>(normalView).keepImeContext, isTrue);
    expect(tester.widget<TerminalView>(normalView).backgroundOpacity, 1);
    expect(
      tester
          .widget<Material>(
            find.byKey(const ValueKey('terminal-special-keys-surface')),
          )
          .color,
      isNot(Colors.transparent),
    );
    final normalState = tester.state<TerminalViewState>(normalView);

    await settingsController.updateTerminalSecureKeyboard(true);
    await tester.pump();

    final secureView = find.byType(TerminalView);
    expect(
      tester.widget<TerminalView>(secureView).keyboardType,
      TextInputType.visiblePassword,
    );
    expect(
        tester.state<TerminalViewState>(secureView), isNot(same(normalState)));
    final persisted = await repository.loadSettings();
    expect(persisted.terminalSecureKeyboard, isTrue);
    expect(persisted.uiThemeId, 'catppuccin');
    expect(persisted.terminalFontSize, 18);
  });
}

class _SeededSessionController extends SessionController {
  _SeededSessionController(
    VaultController vaultController,
    Ref ref,
    SessionState initialState, {
    SshService? service,
  }) : super(service ?? SshService(), vaultController, ref) {
    state = initialState;
  }
}

class _TrackingSshService extends SshService {
  final cancelledIds = <String>[];

  @override
  void cancelConnection(String sessionId) => cancelledIds.add(sessionId);
}

class _DelayedSshService extends _TrackingSshService {
  final started = Completer<void>();
  final result = Completer<ActiveTerminalSession>();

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
  }) {
    started.complete();
    return result.future;
  }
}

class _SeededSettingsController extends SettingsController {
  _SeededSettingsController(
    super.repository, [
    AppSettings initialState = const AppSettings(),
  ]) {
    state = initialState;
  }
}

HostProfile _host(String id, String label) => HostProfile.create(
      id: id,
      label: label,
      hostname: '$id.example.com',
      username: 'root',
    );

Future<bool> _acceptHostKey(
  HostProfile host,
  String algorithm,
  String fingerprint,
) async =>
    true;
