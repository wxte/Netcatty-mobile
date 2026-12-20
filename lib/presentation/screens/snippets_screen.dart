import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:netcatty_mobile/presentation/localization/localized_widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../../application/session_controller.dart';
import '../../application/vault_controller.dart';
import '../../domain/models/host.dart';
import '../widgets/empty_state.dart';
import '../widgets/glass.dart';

class SnippetsScreen extends ConsumerWidget {
  const SnippetsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final vault = ref.watch(vaultControllerProvider).data;
    final snippets = vault?.snippets ?? const <CommandSnippet>[];
    return SafeArea(
      // The list scrolls under the floating glass tab bar.
      bottom: false,
      child: Scaffold(
        appBar: AppBar(
          title: const LText('命令片段'),
          actions: [
            Padding(
              padding: const EdgeInsets.only(right: 14),
              child: GlassIconButton(
                tooltip: localized('新建片段'),
                onPressed: () => _edit(context),
                icon: const Icon(Icons.add),
              ),
            ),
          ],
        ),
        body: snippets.isEmpty
            ? EmptyState(
                icon: Icons.code,
                title: '还没有命令片段',
                subtitle: '保存常用命令，一次点击即可发送到当前终端。',
                action: FilledButton.icon(
                  onPressed: () => _edit(context),
                  icon: const Icon(Icons.add),
                  label: const LText('新建片段'),
                ),
              )
            : ListView.separated(
                padding: EdgeInsets.fromLTRB(
                  12,
                  12,
                  12,
                  MediaQuery.paddingOf(context).bottom + 12,
                ),
                itemCount: snippets.length,
                separatorBuilder: (_, __) => const SizedBox(height: 8),
                itemBuilder: (_, index) {
                  final snippet = snippets[index];
                  return Card(
                    child: ListTile(
                      leading: const Icon(Icons.code),
                      title: LText(snippet.label),
                      subtitle: LText(
                        snippet.command,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontFamily: 'monospace'),
                      ),
                      onTap: () {
                        final active =
                            ref.read(sessionControllerProvider).visibleSession;
                        if (active == null || !active.connected) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                                content: LText(
                                    active == null ? '请先建立终端会话' : '目标终端连接已断开')),
                          );
                        } else {
                          ref
                              .read(sessionControllerProvider.notifier)
                              .sendToSession(active.id, snippet.command,
                                  enter: snippet.autoRun);
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                              content: LText('已发送到 ${active.host.label}'),
                            ),
                          );
                        }
                      },
                      trailing: PopupMenuButton<_SnippetAction>(
                        key: ValueKey('snippet-actions-${snippet.id}'),
                        tooltip: localized('片段操作'),
                        onSelected: (action) async {
                          switch (action) {
                            case _SnippetAction.copy:
                              var copied = true;
                              try {
                                await Clipboard.setData(
                                    ClipboardData(text: snippet.command));
                              } catch (_) {
                                copied = false;
                              }
                              if (context.mounted) {
                                ScaffoldMessenger.of(context)
                                  ..hideCurrentSnackBar()
                                  ..showSnackBar(SnackBar(
                                      content:
                                          LText(copied ? '已复制' : '复制失败，请重试'),
                                      duration: const Duration(seconds: 2)));
                              }
                            case _SnippetAction.edit:
                              await _edit(context, snippet);
                              break;
                            case _SnippetAction.delete:
                              await _delete(context, ref, snippet);
                              break;
                          }
                        },
                        itemBuilder: (context) => [
                          const PopupMenuItem(
                            value: _SnippetAction.copy,
                            child: Row(children: [
                              Icon(Icons.copy_outlined),
                              SizedBox(width: 12),
                              Flexible(child: LText('复制命令')),
                            ]),
                          ),
                          const PopupMenuItem(
                            value: _SnippetAction.edit,
                            child: Row(
                              children: [
                                Icon(Icons.edit_outlined),
                                SizedBox(width: 12),
                                LText('编辑'),
                              ],
                            ),
                          ),
                          PopupMenuItem(
                            key: ValueKey('delete-snippet-${snippet.id}'),
                            value: _SnippetAction.delete,
                            child: Row(
                              children: [
                                Icon(
                                  Icons.delete_outline,
                                  color: Theme.of(context).colorScheme.error,
                                ),
                                const SizedBox(width: 12),
                                LText(
                                  '删除',
                                  style: TextStyle(
                                    color: Theme.of(context).colorScheme.error,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
      ),
    );
  }

  Future<void> _edit(
    BuildContext context, [
    CommandSnippet? snippet,
  ]) async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => _SnippetEditor(snippet: snippet),
    );
  }

  Future<void> _delete(
    BuildContext context,
    WidgetRef ref,
    CommandSnippet snippet,
  ) async {
    final confirmed = await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            icon: Icon(
              Icons.delete_outline,
              color: Theme.of(context).colorScheme.error,
            ),
            title: const LText('删除命令片段？'),
            content: LText(
              '将删除“${snippet.label}”，此操作可通过云同步传播到其他设备。',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const LText('取消'),
              ),
              FilledButton(
                key: const ValueKey('confirm-delete-snippet'),
                onPressed: () => Navigator.pop(context, true),
                style: FilledButton.styleFrom(
                  backgroundColor: Theme.of(context).colorScheme.error,
                  foregroundColor: Theme.of(context).colorScheme.onError,
                ),
                child: const LText('删除'),
              ),
            ],
          ),
        ) ??
        false;
    if (!confirmed) return;
    final controller = ref.read(vaultControllerProvider.notifier);
    await controller.deleteSnippet(snippet.id);
  }
}

enum _SnippetAction { copy, edit, delete }

class _SnippetEditor extends ConsumerStatefulWidget {
  const _SnippetEditor({required this.snippet});
  final CommandSnippet? snippet;
  @override
  ConsumerState<_SnippetEditor> createState() => _SnippetEditorState();
}

class _SnippetEditorState extends ConsumerState<_SnippetEditor> {
  late String _label = widget.snippet?.label ?? '';
  late String _command = widget.snippet?.command ?? '';
  late bool _autoRun = widget.snippet?.autoRun ?? true;
  bool _saving = false;
  bool _failed = false;
  late final _id = widget.snippet?.id ?? const Uuid().v4();

  Future<void> _save() async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      await ref
          .read(vaultControllerProvider.notifier)
          .upsertSnippet(CommandSnippet({
            ...?widget.snippet?.data,
            'id': _id,
            'label': _label.trim(),
            'command': _command,
            'noAutoRun': !_autoRun,
            'kind': 'snippet',
          }));
      if (mounted) Navigator.pop(context);
    } catch (_) {
      if (mounted) {
        setState(() {
          _saving = false;
          _failed = true;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final enabled =
        !_saving && _label.trim().isNotEmpty && _command.trim().isNotEmpty;
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SafeArea(
          top: false,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(6, 6, 6, 4),
                child: Row(children: [
                  TextButton(
                      onPressed: _saving ? null : () => Navigator.pop(context),
                      child: const LText('取消')),
                  Expanded(
                      child: LText(
                    widget.snippet == null ? '新建命令片段' : '编辑命令片段',
                    style: Theme.of(context).textTheme.titleMedium,
                    textAlign: TextAlign.center,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  )),
                  TextButton(
                      key: const ValueKey('snippet-save'),
                      onPressed: enabled ? _save : null,
                      child: const LText('保存')),
                ]),
              ),
              if (_failed)
                LText('保存失败，请重试',
                    style:
                        TextStyle(color: Theme.of(context).colorScheme.error)),
              Flexible(
                  child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
                keyboardDismissBehavior:
                    ScrollViewKeyboardDismissBehavior.onDrag,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    TextFormField(
                      key: const ValueKey('snippet-name'),
                      initialValue: widget.snippet?.label,
                      enabled: !_saving,
                      textInputAction: TextInputAction.next,
                      onChanged: (text) => setState(() => _label = text),
                      decoration: LInputDecoration(labelText: '名称'),
                    ),
                    const SizedBox(height: 18),
                    TextFormField(
                      key: const ValueKey('snippet-command'),
                      initialValue: widget.snippet?.command,
                      enabled: !_saving,
                      autocorrect: false,
                      enableSuggestions: false,
                      smartQuotesType: SmartQuotesType.disabled,
                      smartDashesType: SmartDashesType.disabled,
                      minLines: 4,
                      maxLines: 10,
                      onChanged: (text) => setState(() => _command = text),
                      style: const TextStyle(fontFamily: 'monospace'),
                      decoration: LInputDecoration(labelText: '命令'),
                    ),
                    SwitchListTile.adaptive(
                      contentPadding: EdgeInsets.zero,
                      title: const LText('发送后立即执行'),
                      value: _autoRun,
                      onChanged: _saving
                          ? null
                          : (value) => setState(() => _autoRun = value),
                    ),
                  ],
                ),
              )),
            ],
          )),
    );
  }
}
