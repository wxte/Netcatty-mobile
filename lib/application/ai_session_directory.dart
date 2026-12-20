import '../infrastructure/ai/ai_agent.dart';
import '../infrastructure/ssh/ssh_service.dart';
import '../infrastructure/ssh/terminal_picture_in_picture_service.dart';

/// A panel-local handle refers to an actual connection, never a tab index or
/// host ID. A reconnect gets a fresh handle even if it reuses the tab ID.
class AiSessionDirectory {
  AiSessionDirectory(this._primary, this._sessions);

  final ActiveTerminalSession _primary;
  final List<ActiveTerminalSession> Function() _sessions;
  final _handles = Map<ActiveTerminalSession, AiSessionTarget>.identity();
  late final primary = _target(_primary);

  bool _live(ActiveTerminalSession session) =>
      session.connected &&
      !session.closedByUser &&
      _sessions().any((s) => identical(s, session));

  AiSessionTarget _target(ActiveTerminalSession session) =>
      _handles.putIfAbsent(session, () {
        final client = session.sshClient;
        bool connected() =>
            _live(session) && identical(client, session.sshClient);
        return AiSessionTarget(
          alias: 'T${_handles.length + 1}',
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

  List<AiSessionTarget> available() => [
        primary,
        for (final s in _sessions())
          if (!identical(s, _primary) && s.connected && !s.closedByUser)
            _target(s),
      ];

  /// Explicit user paste/execute uses the selected interactive terminal.
  void send(AiSessionTarget target, String text, bool execute) {
    final session = _handles.entries
        .where((entry) => identical(entry.value, target))
        .firstOrNull
        ?.key;
    if (session == null || !target.isConnected()) {
      throw StateError('目标终端连接已断开');
    }
    session.terminal.textInput(execute ? '$text\r' : text);
  }
}
