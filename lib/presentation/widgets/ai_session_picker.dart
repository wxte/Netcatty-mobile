import 'package:flutter/material.dart';

import '../../domain/models/host.dart';
import '../../infrastructure/ai/ai_agent.dart';
import '../localization/localized_widgets.dart';
import 'ai_approval.dart';

/// The first terminal belongs to this Catty panel and cannot be removed.
Future<List<AiSessionTarget>?> pickAiSessions(
  BuildContext context, {
  required List<AiSessionTarget> available,
  required List<AiSessionTarget> selected,
  required AiApprovalMode mode,
  required bool uploadsEnabled,
}) {
  final primary = available.first;
  final byAlias = {for (final target in available) target.alias: target};
  final chosen = <AiSessionTarget>{};
  final missing = <AiSessionTarget>[];
  for (final previous in selected.skip(1)) {
    final target = byAlias[previous.alias];
    if (target == null) {
      missing.add(previous);
    } else if (target.host.id == previous.host.id &&
        previous.isConnected() &&
        target.isConnected()) {
      chosen.add(target);
    }
  }
  var needsReview = chosen.length < selected.length - 1;

  return showModalBottomSheet<List<AiSessionTarget>>(
    context: context,
    useSafeArea: true,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (context) => StatefulBuilder(builder: (context, setState) {
      final theme = Theme.of(context);
      final scheme = theme.colorScheme;

      void apply() {
        // Never silently reduce the group if a terminal went offline while
        // this sheet was open. Show the change before accepting it.
        final lost = chosen.where((target) => !target.isConnected()).toList();
        if (lost.isNotEmpty) {
          setState(() {
            chosen.removeAll(lost);
            needsReview = true;
          });
          return;
        }
        Navigator.pop(
            context, [primary, ...available.skip(1).where(chosen.contains)]);
      }

      Widget option(AiSessionTarget target) {
        final locked = target == primary;
        final connected =
            byAlias.containsKey(target.alias) && target.isConnected();
        return CheckboxListTile(
          key: ValueKey('ai-session-${target.alias}'),
          value: locked || (connected && chosen.contains(target)),
          onChanged: locked || !connected
              ? null
              : (value) => setState(() {
                    if (value == true) {
                      chosen.add(target);
                    } else {
                      chosen.remove(target);
                    }
                  }),
          title: Row(
            children: [
              DecoratedBox(
                decoration: BoxDecoration(
                  color: scheme.primaryContainer,
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  child: Text(target.alias,
                      style: theme.textTheme.labelMedium
                          ?.copyWith(color: scheme.onPrimaryContainer)),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(target.label,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleMedium),
              ),
            ],
          ),
          subtitle: _SessionDetails(
            target: target,
            mode: mode,
            connected: connected,
            locked: locked,
          ),
        );
      }

      return SafeArea(
        top: false,
        child: ConstrainedBox(
          constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(context).height * .82),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(
                child: ListView(
                  shrinkWrap: true,
                  padding: EdgeInsets.zero,
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          LText('选择终端', style: theme.textTheme.titleLarge),
                          const SizedBox(height: 8),
                          const LText('所选终端沿用当前权限。收起后保留分组和对话，关闭 Catty 后清除。'),
                          const SizedBox(height: 6),
                          LText(
                            uploadsEnabled
                                ? '提问时会将所选终端的近期输出发送给 AI。'
                                : '终端输出上传已关闭。开启后会将所选终端的近期输出发送给 AI。',
                            style: theme.textTheme.bodyMedium?.copyWith(
                              color: uploadsEnabled
                                  ? scheme.primary
                                  : scheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const Divider(height: 1),
                    for (final target in [...available, ...missing])
                      option(target),
                  ],
                ),
              ),
              const Divider(height: 1),
              if (needsReview)
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
                  child: Semantics(
                    liveRegion: true,
                    child: LText(
                      '分组中的终端已断开，请重新选择终端',
                      style: theme.textTheme.bodyMedium
                          ?.copyWith(color: scheme.error),
                    ),
                  ),
                ),
              Padding(
                padding:
                    const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                child: Row(
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        onPressed: () => Navigator.pop(context),
                        child: const LText('取消'),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: FilledButton(
                        key: const ValueKey('ai-sessions-apply'),
                        onPressed: apply,
                        child: const LText('完成'),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      );
    }),
  );
}

class _SessionDetails extends StatelessWidget {
  const _SessionDetails({
    required this.target,
    required this.mode,
    required this.connected,
    required this.locked,
  });

  final AiSessionTarget target;
  final AiApprovalMode mode;
  final bool connected;
  final bool locked;

  @override
  Widget build(BuildContext context) {
    final host = target.host;
    final user = host.username.isEmpty ? '' : '${host.username}@';
    final address =
        host.hostname.contains(':') && !host.hostname.startsWith('[')
            ? '[${host.hostname}]'
            : host.hostname;
    final outputOnly =
        host.protocol == HostProtocol.telnet || target.runner == null;
    final scheme = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('$user$address:${host.port}',
            style: TextStyle(color: scheme.onSurfaceVariant)),
        Wrap(
          spacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(host.protocol == HostProtocol.telnet
                ? 'Telnet'
                : host.protocol.name.toUpperCase()),
            if (!connected)
              LText('已断开', style: TextStyle(color: scheme.error))
            else if (outputOnly)
              const LText('仅查看输出')
            else
              LText(mode.label, style: TextStyle(color: mode.color(scheme))),
            if (locked) ...[
              const Icon(Icons.lock_outline, size: 14),
              const LText('当前终端'),
            ],
          ],
        ),
      ],
    );
  }
}
