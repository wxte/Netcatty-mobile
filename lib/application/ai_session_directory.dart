import '../infrastructure/ai/ai_agent.dart';
import '../infrastructure/ssh/ssh_service.dart';
import '../infrastructure/ssh/terminal_picture_in_picture_service.dart';

/// Aliases follow a terminal tab. Every handle (including its SSH runner) is
/// specific to a single transport, so old approvals cannot follow a reconnect.
class AiSessionDirectory {
  AiSessionDirectory(ActiveTerminalSession first, this._sessions) {
    _primary = _target(first);
  }

  final List<ActiveTerminalSession> Function() _sessions;
  final _handles = Map<ActiveTerminalSession, AiSessionTarget>.identity();
  late AiSessionTarget _primary;
  int _nextAlias = 1;

  // SessionController keeps the original tab ID, terminal buffer and host
  // when replacing a transport. Reopening the same host creates a new tab.
  void _refresh(List<ActiveTerminalSession> sessions) {
    for (final session in sessions) {
      if (_handles.containsKey(session)) continue;
      final old = _handles.keys
          .where((old) =>
              !old.connected &&
              !old.closedByUser &&
              old.id == session.id &&
              identical(old.terminal, session.terminal) &&
              identical(old.host, session.host))
          .firstOrNull;
      if (old == null) continue;
      final previous = _handles.remove(old)!;
      final next = _target(session, alias: previous.alias);
      if (identical(previous, _primary)) _primary = next;
    }
    _handles.removeWhere((session, target) =>
        !identical(target, _primary) && !sessions.contains(session));
  }

  AiSessionTarget get primary {
    _refresh(_sessions());
    return _primary;
  }

  ActiveTerminalSession? sessionFor(AiSessionTarget target) => _sessions()
      .where((session) =>
          identical(_handles[session], target) && !session.closedByUser)
      .firstOrNull;

  AiSessionTarget _target(ActiveTerminalSession session, {String? alias}) =>
      _handles.putIfAbsent(session, () {
        final client = session.sshClient;
        bool connected() =>
            session.connected &&
            !session.closedByUser &&
            identical(client, session.sshClient) &&
            _sessions().any((s) => identical(s, session));
        return AiSessionTarget(
          alias: alias ?? 'T${_nextAlias++}',
          label: session.host.label,
          host: session.host,
          readTerminal: () =>
              connected() ? terminalAiContextText(session.terminal) : '',
          isConnected: connected,
          runner: client == null
              ? null
              : SshAgentCommandRunner(() => connected() ? client : null),
        );
      });

  List<AiSessionTarget> available() {
    final sessions = _sessions();
    _refresh(sessions);
    return [
      _primary,
      for (final s in sessions)
        if (!identical(_handles[s], _primary) && s.connected && !s.closedByUser)
          _target(s),
    ];
  }

  /// Explicit user paste/execute uses the selected interactive terminal.
  void send(AiSessionTarget target, String text, bool execute) {
    final session = sessionFor(target);
    if (session == null || !target.isConnected()) {
      throw StateError('目标终端连接已断开');
    }
    session.terminal.textInput(execute ? '$text\r' : text);
  }
}
