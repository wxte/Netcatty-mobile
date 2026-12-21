import 'dart:async';

import 'package:dartssh2/dartssh2.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../domain/models/host.dart';
import '../infrastructure/ssh/ssh_service.dart';
import '../infrastructure/ssh/server_monitor_service.dart';
import '../infrastructure/ssh/shell_command_capture.dart';
import '../presentation/localization/localized_widgets.dart' show localized;
import 'vault_controller.dart';

enum PendingConnectionPhase { connecting, failed }

class PendingTerminalConnection {
  const PendingTerminalConnection({
    required this.id,
    required this.host,
    this.phase = PendingConnectionPhase.connecting,
    this.error,
  });

  final String id;
  final HostProfile host;
  final PendingConnectionPhase phase;
  final Object? error;

  PendingTerminalConnection copyWith({
    PendingConnectionPhase? phase,
    Object? error,
  }) =>
      PendingTerminalConnection(
        id: id,
        host: host,
        phase: phase ?? this.phase,
        error: error ?? this.error,
      );
}

class SessionState {
  const SessionState({
    this.sessions = const [],
    this.reconnectingIds = const {},
    this.activeIndex = 0,
    this.pendingConnections = const [],
    this.activePendingId,
    this.error,
  });

  static const _notProvided = Object();

  final List<ActiveTerminalSession> sessions;
  final Set<String> reconnectingIds;
  final int activeIndex;
  final List<PendingTerminalConnection> pendingConnections;
  final String? activePendingId;
  final Object? error;

  ActiveTerminalSession? get active => sessions.isEmpty
      ? null
      : sessions[activeIndex.clamp(0, sessions.length - 1)];

  /// A pending tab hides the previous session, even after it fails to connect.
  ActiveTerminalSession? get visibleSession =>
      selectedPending == null ? active : null;

  PendingTerminalConnection? get selectedPending {
    for (final pending in pendingConnections) {
      if (pending.id == activePendingId) return pending;
    }
    return null;
  }

  int get tabCount => sessions.length + pendingConnections.length;

  SessionState copyWith({
    List<ActiveTerminalSession>? sessions,
    Set<String>? reconnectingIds,
    int? activeIndex,
    List<PendingTerminalConnection>? pendingConnections,
    Object? activePendingId = _notProvided,
    Object? error = _notProvided,
  }) =>
      SessionState(
        sessions: sessions ?? this.sessions,
        reconnectingIds: reconnectingIds ?? this.reconnectingIds,
        activeIndex: activeIndex ?? this.activeIndex,
        pendingConnections: pendingConnections ?? this.pendingConnections,
        activePendingId: identical(activePendingId, _notProvided)
            ? this.activePendingId
            : activePendingId as String?,
        error: identical(error, _notProvided) ? this.error : error,
      );
}

final sshServiceProvider = Provider((ref) => SshService());

final sessionControllerProvider =
    StateNotifierProvider<SessionController, SessionState>(
  (ref) => SessionController(
    ref.watch(sshServiceProvider),
    ref.watch(vaultControllerProvider.notifier),
    ref,
  ),
);

class _Recovery {
  int attempt = 0;
  Timer? timer;
  bool paused = false;
}

class SessionController extends StateNotifier<SessionState> {
  SessionController(this.service, this.vaultController, this.ref)
      : super(const SessionState());

  final SshService service;
  final VaultController vaultController;
  final Ref ref;
  bool _backgrounded = false;
  Timer? _healthTimer;
  final _probing = <ActiveTerminalSession>{};
  final _recoveries = Map<ActiveTerminalSession, _Recovery>.identity();
  final _cancelledConnectionIds = <String>{};
  final _lastCommands = <String, String>{};

  /// Called after a shell command is submitted; the Live Activity listens.
  void Function()? onCommandCaptured;

  /// The last command typed at a shell prompt in [sessionId] (kept across
  /// reconnects of the same tab).
  String? lastCommandFor(String sessionId) => _lastCommands[sessionId];

  static const _reconnectDelays = <Duration>[
    Duration(seconds: 1),
    Duration(seconds: 2),
    Duration(seconds: 5),
    Duration(seconds: 10),
    Duration(seconds: 15),
    Duration(seconds: 30),
  ];

  Future<void> connect(
    HostProfile host,
    HostKeyVerifier verifyHostKey, {
    KeyboardInteractiveHandler? keyboardInteractive,
    KeyPassphraseHandler? requestPassphrase,
  }) async {
    final sessionId = const Uuid().v4();
    final pending = PendingTerminalConnection(id: sessionId, host: host);
    state = state.copyWith(
      pendingConnections: [...state.pendingConnections, pending],
      activePendingId: sessionId,
      error: null,
    );
    try {
      final vault = await vaultController.ready();
      if (!mounted || _cancelledConnectionIds.remove(sessionId)) return;
      final connectionHost = host.data['_ephemeralTerminal'] == true
          ? host
          : vault.hosts.firstWhere(
              (value) => value.id == host.id,
              orElse: () => host,
            );
      final session = await service.connect(
        sessionId: sessionId,
        host: connectionHost,
        hosts: vault.hosts,
        keys: vault.keys,
        proxyProfiles: vault.proxyProfiles,
        verifyHostKey: verifyHostKey,
        keyboardInteractive: keyboardInteractive,
        requestPassphrase: requestPassphrase,
      );
      if (!mounted || _cancelledConnectionIds.remove(sessionId)) {
        await session.close();
        return;
      }
      final sessions = [...state.sessions, session];
      final wasSelected = state.activePendingId == sessionId;
      state = state.copyWith(
        sessions: sessions,
        activeIndex: wasSelected ? sessions.length - 1 : state.activeIndex,
        pendingConnections: state.pendingConnections
            .where((value) => value.id != sessionId)
            .toList(growable: false),
        activePendingId: wasSelected ? null : state.activePendingId,
        error: null,
      );
      _watchSession(session);
      _ensureHealthChecks();
      if (connectionHost.data['_ephemeralTerminal'] == true) {
        session.systemInfo = connectionHost.systemInfo;
      } else {
        unawaited(vaultController.markConnected(connectionHost));
        unawaited(_detectSystem(session, connectionHost));
      }
    } catch (error) {
      if (!mounted) return;
      if (_cancelledConnectionIds.remove(sessionId) ||
          error is ConnectionCancelledException) {
        state = state.copyWith(
          pendingConnections: state.pendingConnections
              .where((value) => value.id != sessionId)
              .toList(growable: false),
          activePendingId:
              state.activePendingId == sessionId ? null : state.activePendingId,
          error: null,
        );
        return;
      }
      state = state.copyWith(
        pendingConnections: state.pendingConnections
            .map(
              (value) => value.id == sessionId
                  ? value.copyWith(
                      phase: PendingConnectionPhase.failed,
                      error: error,
                    )
                  : value,
            )
            .toList(growable: false),
        error: error,
      );
      rethrow;
    }
  }

  Future<void> openManagedTerminal(
    ActiveTerminalSession parent, {
    required String label,
    required String command,
  }) {
    final host = HostProfile({
      ...parent.host.data,
      'id': 'managed-${const Uuid().v4()}',
      'label': label,
      'startupCommand': command,
      '_ephemeralTerminal': true,
    });
    return connect(
      host,
      parent.verifyHostKey,
      keyboardInteractive: parent.keyboardInteractive,
    );
  }

  int _reconnectIndex(ActiveTerminalSession old) {
    if (!mounted || old.closedByUser || old.connected) return -1;
    return state.sessions.indexWhere((session) => identical(session, old));
  }

  /// A reconnect belongs to one tab and one disconnected transport. A slow
  /// host must not delay recovery of the other selected terminals.
  Future<void> reconnectDisconnected() async {
    if (!mounted) return;
    await Future.wait([
      for (final session in [...state.sessions])
        if (!session.connected) _reconnect(session),
    ]);
  }

  Future<void> retry(ActiveTerminalSession session) =>
      _reconnect(session, manual: true);

  void _scheduleRetry(ActiveTerminalSession old, _Recovery recovery) {
    if (_reconnectIndex(old) < 0 || recovery.paused) return;
    recovery.timer?.cancel();
    final delay = _reconnectDelays[
        recovery.attempt.clamp(0, _reconnectDelays.length - 1)];
    recovery.timer = Timer(delay, () => unawaited(_reconnect(old)));
  }

  bool _needsAttention(Object error) =>
      error is ConnectionCancelledException ||
      error is SshKeyException ||
      error is SSHAuthFailError ||
      error is SSHHostkeyError ||
      error is SSHKeyDecodeError ||
      (error is SSHAuthAbortError && error.reason is SSHHostkeyError);

  void _notice(ActiveTerminalSession session, String message,
      {int color = 33}) {
    final text = localized(message);
    session.terminal.write('\r\n\x1b[${color}m$text\x1b[0m\r\n');
  }

  Future<void> _reconnect(ActiveTerminalSession old,
      {bool manual = false}) async {
    if (_reconnectIndex(old) < 0 || state.reconnectingIds.contains(old.id)) {
      return;
    }
    final recovery = _recoveries.putIfAbsent(old, _Recovery.new);
    if (recovery.paused && !manual) return;
    recovery.paused = false;
    recovery.timer?.cancel();
    recovery.timer = null;
    state = state.copyWith(reconnectingIds: {...state.reconnectingIds, old.id});
    Set<String> finished() => {...state.reconnectingIds}..remove(old.id);
    try {
      final vault = await vaultController.ready();
      if (_reconnectIndex(old) < 0) return;
      final replacement = await service.connect(
        sessionId: old.id,
        host: old.host,
        hosts: vault.hosts,
        keys: vault.keys,
        proxyProfiles: vault.proxyProfiles,
        verifyHostKey: old.verifyHostKey,
        keyboardInteractive: old.keyboardInteractive,
        terminal: old.terminal,
      );
      // Tabs can close or move while the transport is opening.
      final current = _reconnectIndex(old);
      if (current < 0) {
        await replacement.close();
        return;
      }
      _recoveries.remove(old);
      final sessions = [...state.sessions]..[current] = replacement;
      _watchSession(replacement);
      state = state.copyWith(
          sessions: sessions, reconnectingIds: finished(), error: null);
      if (!identical(replacement.input, old.input)) old.input.dispose();
      unawaited(_detectSystem(replacement, old.host));
    } catch (error) {
      if (_reconnectIndex(old) < 0) return;
      recovery.attempt++;
      recovery.paused = _needsAttention(error);
      if (recovery.paused) {
        _notice(old, '重连已暂停，请检查认证或服务器指纹，按回车重试。', color: 31);
      } else if (recovery.attempt == 1 || manual) {
        _notice(old, '暂时无法连接，将继续自动重试。');
      }
      state = state.copyWith(reconnectingIds: finished(), error: error);
      _scheduleRetry(old, recovery);
    }
  }

  void _watchSession(ActiveTerminalSession session) {
    _captureCommands(session);
    if (session.isSsh) {
      session.monitor ??= SessionMonitor(session);
      session.monitor!
        ..setPaused(_backgrounded)
        ..start();
    }
    unawaited(session.done.then<void>(
      (_) => _markDisconnected(session),
      onError: (Object _) => _markDisconnected(session),
    ));
  }

  void _captureCommands(ActiveTerminalSession session) {
    final forward = session.terminal.onOutput;
    if (forward == null) return;
    session.terminal.onOutput = (data) {
      // Read the prompt line before the shell receives Enter and echoes the
      // newline; this keeps tab completion / history recall accurate.
      if (data.contains('\r')) {
        final command = captureShellCommand(session.terminal);
        if (command != null && _lastCommands[session.id] != command) {
          _lastCommands[session.id] = command;
          onCommandCaptured?.call();
        }
      }
      forward(data);
    };
  }

  void setBackgrounded(bool backgrounded) {
    if (_backgrounded == backgrounded) return;
    _backgrounded = backgrounded;
    for (final session in state.sessions) {
      session.monitor?.setPaused(backgrounded);
    }
    _healthTimer?.cancel();
    _healthTimer = null;
    _ensureHealthChecks();
    _checkConnections();
    if (!backgrounded) unawaited(reconnectDisconnected());
  }

  // A network change can leave the socket open without a usable SSH channel.
  // Probe each connection separately, including immediately after iOS resumes.
  void _ensureHealthChecks() {
    if (_healthTimer != null || state.sessions.isEmpty) return;
    _healthTimer = Timer.periodic(
      Duration(seconds: _backgrounded ? 8 : 30),
      (_) => _checkConnections(),
    );
  }

  void _checkConnections() {
    if (!mounted) return;
    for (final session in state.sessions) {
      if (!session.connected ||
          session.closedByUser ||
          !_probing.add(session)) {
        continue;
      }
      unawaited(_probe(session));
    }
  }

  Future<void> _probe(ActiveTerminalSession session) async {
    try {
      await session.ping();
    } catch (_) {
      _markDisconnected(session);
    } finally {
      _probing.remove(session);
    }
  }

  static bool _isEnter(String data) =>
      data == '\r' || data == '\n' || data == '\r\n';

  void _markDisconnected(ActiveTerminalSession session) {
    if (!mounted ||
        session.closedByUser ||
        !session.connected ||
        !state.sessions.any((s) => identical(s, session))) {
      return;
    }
    // Detach the old transport before publishing the state. Never queue
    // keystrokes, pasted commands or an Enter for the replacement shell.
    session.connected = false;
    session.terminal
      ..onResize = null
      ..onOutput = (text) {
        if (_isEnter(text)) unawaited(retry(session));
      }
      ..useMainBuffer()
      ..softReset();
    session.input.clearModifiers();
    session.abort();
    _notice(session, '连接已断开，正在自动重连。按回车或轻点标签立即重试。');
    state = state.copyWith(sessions: [...state.sessions]);
    if (_reconnectIndex(session) < 0) return;
    if (_backgrounded) {
      unawaited(_reconnect(session));
    } else {
      _scheduleRetry(session, _recoveries.putIfAbsent(session, _Recovery.new));
    }
  }

  Future<void> _detectSystem(
    ActiveTerminalSession session,
    HostProfile host,
  ) async {
    if (!session.isSsh) return;
    if (host.data['_ephemeralTerminal'] == true) {
      session.systemInfo = host.systemInfo;
      return;
    }
    try {
      final info = await ServerMonitorService().detect(session);
      session.systemInfo = info;
      await vaultController.recordSystemInfo(host.id, {
        'os': info.platform,
        'distro': info.distro,
        'systemInfo': info.toJson(),
      });
      if (!mounted) return;
      state = state.copyWith(
        sessions: [...state.sessions],
      );
    } on Object {
      // Detection is best effort and must never interrupt an SSH session.
    }
  }

  void activate(int index) {
    if (index < 0 || index >= state.tabCount) return;
    if (index < state.sessions.length) {
      state = state.copyWith(activeIndex: index, activePendingId: null);
      return;
    }
    final pending = state.pendingConnections[index - state.sessions.length];
    state = state.copyWith(activePendingId: pending.id);
  }

  void dismissPending(String id) {
    final pending =
        state.pendingConnections.where((value) => value.id == id).firstOrNull;
    if (pending == null || pending.phase == PendingConnectionPhase.connecting) {
      return;
    }
    state = state.copyWith(
      pendingConnections: state.pendingConnections
          .where((value) => value.id != id)
          .toList(growable: false),
      activePendingId:
          state.activePendingId == id ? null : state.activePendingId,
      error: null,
    );
  }

  void cancelPendingConnection(String id) {
    final exists = state.pendingConnections.any(
      (value) =>
          value.id == id && value.phase == PendingConnectionPhase.connecting,
    );
    if (!exists) return;
    _cancelledConnectionIds.add(id);
    service.cancelConnection(id);
    state = state.copyWith(
      pendingConnections: state.pendingConnections
          .where((value) => value.id != id)
          .toList(growable: false),
      activePendingId:
          state.activePendingId == id ? null : state.activePendingId,
      error: null,
    );
  }

  void reorderSessionTab(int oldIndex, int newIndex) {
    final sessions = [...state.sessions];
    if (oldIndex < 0 || oldIndex >= sessions.length) return;
    final activeId = state.active?.id;
    final insertionIndex = newIndex.clamp(0, sessions.length - 1);
    if (insertionIndex == oldIndex) return;
    final moved = sessions.removeAt(oldIndex);
    sessions.insert(insertionIndex, moved);
    final activeIndex = activeId == null
        ? 0
        : sessions.indexWhere((session) => session.id == activeId);
    state = state.copyWith(
      sessions: sessions,
      activeIndex: activeIndex < 0 ? 0 : activeIndex,
    );
  }

  Future<void> close(int index) async {
    if (index < 0 || index >= state.sessions.length) return;
    final sessions = [...state.sessions];
    final removed = sessions.removeAt(index);
    _lastCommands.remove(removed.id);
    _recoveries.remove(removed)?.timer?.cancel();
    var activeIndex = state.activeIndex;
    if (index < activeIndex) {
      activeIndex--;
    } else if (index == activeIndex && activeIndex >= sessions.length) {
      activeIndex = sessions.length - 1;
    }
    state = state.copyWith(
      sessions: sessions,
      reconnectingIds: {...state.reconnectingIds}..remove(removed.id),
      activeIndex:
          sessions.isEmpty ? 0 : activeIndex.clamp(0, sessions.length - 1),
    );
    if (sessions.isEmpty) {
      _healthTimer?.cancel();
      _healthTimer = null;
    }
    // Publish the removal before yielding, so concurrent closes and new
    // connections cannot be overwritten by an old tab list.
    service.cancelConnection(removed.id);
    await removed.close();
  }

  void send(String text, {bool enter = false}) {
    final session = state.visibleSession;
    if (session == null) return;
    if (!session.connected) {
      if (_isEnter(text) || (text.isEmpty && enter)) unawaited(retry(session));
      return;
    }
    sendToSession(session.id, text, enter: enter);
  }

  void sendToSession(String sessionId, String text, {bool enter = false}) {
    final session =
        state.sessions.where((value) => value.id == sessionId).firstOrNull;
    if (session == null) {
      throw StateError('目标终端会话已关闭');
    }
    if (!session.connected) {
      throw StateError('目标终端连接已断开');
    }
    session.terminal.textInput(enter ? '$text\r' : text);
  }

  @override
  void dispose() {
    for (final session in state.sessions) {
      session.monitor?.stop();
    }
    _healthTimer?.cancel();
    for (final recovery in _recoveries.values) {
      recovery.timer?.cancel();
    }
    for (final id in state.reconnectingIds) {
      service.cancelConnection(id);
    }
    _recoveries.clear();
    super.dispose();
  }
}
