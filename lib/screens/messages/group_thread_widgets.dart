import 'package:flutter/material.dart';

import '../../services/group_messaging_service.dart';
import '../../theme/app_theme.dart';

/// Shared thread widgets for group conversations (Circle conversations
/// now, free-form group chats next). Group threads show no delivery or
/// read state at all: a message the backend accepted is simply there.

String formatGroupMessageTime(int createdAtMs) {
  if (createdAtMs <= 0) return '';
  final value = DateTime.fromMillisecondsSinceEpoch(createdAtMs).toLocal();
  final hour = value.hour == 0
      ? 12
      : value.hour > 12
          ? value.hour - 12
          : value.hour;
  final minute = value.minute.toString().padLeft(2, '0');
  final period = value.hour >= 12 ? 'PM' : 'AM';
  return '$hour:$minute $period';
}

class GroupMessageBubble extends StatelessWidget {
  const GroupMessageBubble({
    super.key,
    required this.message,
    required this.senderName,
    required this.isMine,
  });

  final GroupMessage message;
  final String senderName;
  final bool isMine;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final semantic = PolycircleColors.of(context);
    final time = formatGroupMessageTime(message.createdAtMs);

    return Align(
      alignment: isMine ? Alignment.centerRight : Alignment.centerLeft,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: MediaQuery.sizeOf(context).width * 0.78,
        ),
        child: Container(
          margin: const EdgeInsets.symmetric(
            horizontal: AppSpacing.md,
            vertical: AppSpacing.xxs,
          ),
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.md,
            vertical: AppSpacing.sm,
          ),
          decoration: BoxDecoration(
            color: isMine ? theme.colorScheme.primary : semantic.surfaceMuted,
            borderRadius: BorderRadius.circular(AppRadius.lg),
          ),
          child: Column(
            crossAxisAlignment:
                isMine ? CrossAxisAlignment.end : CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (!isMine && senderName.isNotEmpty) ...[
                Text(
                  senderName,
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: semantic.textPrimary,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: AppSpacing.xxs),
              ],
              Text(
                message.text,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: isMine ? Colors.white : semantic.textPrimary,
                ),
              ),
              if (time.isNotEmpty) ...[
                const SizedBox(height: AppSpacing.xxs),
                Text(
                  time,
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: isMine
                        ? Colors.white.withValues(alpha: 0.75)
                        : semantic.textMuted,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class GroupThreadList extends StatelessWidget {
  const GroupThreadList({
    super.key,
    required this.messages,
    required this.currentUid,
    required this.senderNameFor,
  });

  final List<GroupMessage> messages;
  final String currentUid;
  final String Function(String senderUid) senderNameFor;

  @override
  Widget build(BuildContext context) {
    return ListView.builder(
      reverse: true,
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
      itemCount: messages.length,
      itemBuilder: (context, index) {
        final message = messages[messages.length - 1 - index];
        return GroupMessageBubble(
          message: message,
          senderName: senderNameFor(message.senderUid),
          isMine: message.senderUid == currentUid,
        );
      },
    );
  }
}

class GroupMessageComposer extends StatefulWidget {
  const GroupMessageComposer({
    super.key,
    required this.onSend,
    this.sending = false,
  });

  /// Sends the draft and reports whether the backend accepted it.
  /// The composer clears the draft only on a confirmed success, so a
  /// failed send never destroys what the member typed.
  final Future<bool> Function(String text) onSend;
  final bool sending;

  @override
  State<GroupMessageComposer> createState() => _GroupMessageComposerState();
}

class _GroupMessageComposerState extends State<GroupMessageComposer> {
  final TextEditingController _controller = TextEditingController();
  bool _sendingLocal = false;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final text = _controller.text.trim();
    if (text.isEmpty || _sendingLocal || widget.sending) return;
    setState(() => _sendingLocal = true);
    try {
      final sent = await widget.onSend(text);
      if (sent) _controller.clear();
    } finally {
      if (mounted) setState(() => _sendingLocal = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final semantic = PolycircleColors.of(context);
    final busy = _sendingLocal || widget.sending;
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(
          AppSpacing.md,
          AppSpacing.xs,
          AppSpacing.md,
          AppSpacing.sm,
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Expanded(
              child: TextField(
                controller: _controller,
                maxLength: 2000,
                minLines: 1,
                maxLines: 5,
                textCapitalization: TextCapitalization.sentences,
                decoration: InputDecoration(
                  hintText: 'Message',
                  filled: true,
                  fillColor: semantic.surfaceMuted,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(AppRadius.lg),
                    borderSide: BorderSide(color: semantic.border),
                  ),
                ),
                onSubmitted: (_) => _submit(),
              ),
            ),
            const SizedBox(width: AppSpacing.sm),
            IconButton.filled(
              tooltip: 'Send message',
              onPressed: busy ? null : _submit,
              icon: const Icon(Icons.send_rounded),
            ),
          ],
        ),
      ),
    );
  }
}
