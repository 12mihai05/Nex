import 'package:flutter/material.dart';

import '../widgets/nex_dialog.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/theme.dart';
import '../models/chat_message.dart';
import '../models/tv_program.dart';
import '../state/app_controller.dart';
import '../core/date_labels.dart';
import '../core/tv_guide_time.dart';
import '../widgets/content_card.dart';
import '../widgets/top_bar.dart';
import '../widgets/nex_notice.dart';
import '../widgets/chat_library_changes.dart';
import '../widgets/chat_help.dart';
import '../widgets/knowledge_answer.dart';
import '../widgets/assistant_prose.dart';

class ChatScreen extends ConsumerStatefulWidget {
  const ChatScreen({
    super.key,
    this.active = true,
    this.initialDraft = TextEditingValue.empty,
    this.onDraftChanged,
    this.onClose,
    this.onResize,
    this.expanded = false,
  });
  final bool active;
  final TextEditingValue initialDraft;
  final ValueChanged<TextEditingValue>? onDraftChanged;
  final VoidCallback? onClose, onResize;
  final bool expanded;
  @override
  ConsumerState<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends ConsumerState<ChatScreen> {
  late final input = TextEditingController.fromValue(widget.initialDraft)
    ..addListener(_rememberDraft);
  final scroll = ScrollController();
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && widget.active) restore();
    });
  }

  Future<void> restore() async {
    final shouldScroll =
        !ref.read(appControllerProvider).demoMode &&
        ref.read(appControllerProvider).chatMessages.isEmpty;
    await ref.read(appControllerProvider.notifier).restoreChat();
    if (!mounted || !shouldScroll) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && scroll.hasClients) {
        scroll.jumpTo(scroll.position.maxScrollExtent);
      }
    });
  }

  @override
  void didUpdateWidget(ChatScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.active && !oldWidget.active) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) restore();
      });
    }
  }

  @override
  void dispose() {
    input.dispose();
    scroll.dispose();
    super.dispose();
  }

  void _rememberDraft() => widget.onDraftChanged?.call(
    input.value.copyWith(composing: TextRange.empty),
  );

  Future<void> send([String? prompt]) async {
    final controller = ref.read(appControllerProvider.notifier);
    if (controller.chatRestoring || controller.chatRestoreError != null) return;
    if (ref.read(appControllerProvider).busy) return;
    final text = prompt ?? input.text;
    if (text.trim().isEmpty) return;
    if (text.length > 16000) {
      showNexNotice(
        context,
        'This message is too long. Split it into smaller groups of up to 50 titles. Nothing was sent.',
      );
      return;
    }
    if (prompt == null) input.clear();
    final firstMessage = ref.read(appControllerProvider).chatMessages.isEmpty;
    await ref.read(appControllerProvider.notifier).sendChat(text);
    // The first exchange already starts at the top. Scrolling to a long reply
    // here pulls the user's prompt away just as the reply becomes readable.
    if (!mounted || firstMessage) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !scroll.hasClients) return;
      final end = scroll.position.maxScrollExtent;
      if (MediaQuery.disableAnimationsOf(context)) {
        scroll.jumpTo(end);
      } else {
        scroll.animateTo(
          end,
          duration: const Duration(milliseconds: 280),
          curve: Curves.easeOut,
        );
      }
    });
  }

  Future<void> clearChat() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => NexDialog(
        title: 'Clear chat?',
        icon: Icons.chat_bubble_outline_rounded,
        content: const Text(
          'This deletes your chat history and resets the conversation. Your watchlist, Seen titles, ratings, saved taste and reminders stay as they are.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Keep chat'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Clear chat'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    final cleared = await ref.read(appControllerProvider.notifier).clearChat();
    if (!mounted) return;
    if (cleared) input.clear();
    showNexNotice(
      context,
      cleared ? 'Chat cleared' : 'Could not clear chat. Please try again.',
    );
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(appControllerProvider);
    final controller = ref.read(appControllerProvider.notifier);
    return Scaffold(
      appBar: NexTopBar(
        title: widget.onClose == null ? 'Ask Nex' : 'Chat',
        showSearch: false,
        showProfile: widget.onClose == null,
        showMark: widget.onClose == null,
        automaticallyImplyLeading: widget.onClose == null,
        extraActions: [
          IconButton(
            tooltip: 'What can Nex do?',
            onPressed: () => showChatHelp(context),
            icon: const Icon(Icons.help_outline_rounded),
          ),
          IconButton(
            tooltip: 'Clear chat',
            onPressed: state.busy ? null : clearChat,
            icon: const Icon(Icons.delete_outline_rounded),
          ),
          if (widget.onResize != null)
            IconButton(
              tooltip: widget.expanded ? 'Collapse Chat' : 'Expand Chat',
              onPressed: widget.onResize,
              icon: Icon(
                widget.expanded ? Icons.fullscreen_exit : Icons.fullscreen,
              ),
            ),
          if (widget.onClose != null)
            IconButton(
              tooltip: 'Close Chat',
              onPressed: widget.onClose,
              icon: const Icon(Icons.close),
            ),
        ],
      ),
      body: Column(
        children: [
          if (controller.chatRestoring)
            const LinearProgressIndicator(minHeight: 2),
          if (controller.chatRestoreError != null)
            TextButton(
              onPressed: () => controller.restoreChat(
                older: controller.chatRestored && !controller.chatNeedsRecovery,
              ),
              child: Text(controller.chatRestoreError!),
            )
          else if (controller.chatNeedsRecovery)
            TextButton.icon(
              onPressed: controller.chatRestoring
                  ? null
                  : () => controller.restoreChat(),
              icon: const Icon(Icons.sync_rounded),
              label: const Text('Check saved reply'),
            )
          else if (controller.chatHasOlder)
            TextButton(
              onPressed: controller.chatRestoring
                  ? null
                  : () async {
                      final before = scroll.hasClients
                          ? scroll.position.maxScrollExtent
                          : 0.0;
                      final position = scroll.hasClients ? scroll.offset : 0.0;
                      await controller.restoreChat(older: true);
                      WidgetsBinding.instance.addPostFrameCallback((_) {
                        if (mounted && scroll.hasClients) {
                          scroll.jumpTo(
                            position + scroll.position.maxScrollExtent - before,
                          );
                        }
                      });
                    },
              child: const Text('Earlier messages'),
            ),
          Expanded(
            child: state.chatMessages.isEmpty
                ? _EmptyChat(onPrompt: send)
                : ListView.separated(
                    key: const PageStorageKey('chat-conversation'),
                    controller: scroll,
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 20),
                    itemCount: state.chatMessages.length + (state.busy ? 1 : 0),
                    separatorBuilder: (_, _) => const SizedBox(height: 18),
                    itemBuilder: (_, index) {
                      if (index == state.chatMessages.length) {
                        return Align(
                          alignment: Alignment.centerLeft,
                          child: Padding(
                            padding: const EdgeInsets.all(14),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const SizedBox(
                                  width: 16,
                                  height: 16,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                ),
                                const SizedBox(width: 12),
                                Flexible(
                                  child: Text(
                                    controller.chatProgress,
                                    style: Theme.of(context)
                                        .textTheme
                                        .bodyMedium
                                        ?.copyWith(
                                          color: Theme.of(context)
                                              .colorScheme
                                              .onSurfaceVariant,
                                        ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        );
                      }
                      return _Message(
                        message: state.chatMessages[index],
                        onPrompt: send,
                        actionsEnabled:
                            widget.active &&
                            !state.busy &&
                            index == state.chatMessages.length - 1 &&
                            !state.chatMessages[index].fromUser,
                      );
                    },
                  ),
          ),
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Expanded(
                    child: TextField(
                      controller: input,
                      minLines: 1,
                      maxLines: 5,
                      textCapitalization: TextCapitalization.sentences,
                      onSubmitted: (_) => send(),
                      decoration: const InputDecoration(
                        hintText: 'What are you in the mood for?',
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  IconButton.filled(
                    tooltip: 'Send',
                    onPressed:
                        state.busy ||
                            controller.chatRestoring ||
                            controller.chatRestoreError != null
                        ? null
                        : send,
                    icon: const Icon(Icons.arrow_upward_rounded),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _EmptyChat extends StatelessWidget {
  const _EmptyChat({required this.onPrompt});
  final ValueChanged<String> onPrompt;
  @override
  Widget build(BuildContext context) => Center(
    child: SingleChildScrollView(
      padding: const EdgeInsets.all(28),
      child: Column(
        children: [
          Icon(
            Icons.forum_outlined,
            size: 42,
            color: Theme.of(context).colorScheme.primary,
          ),
          const SizedBox(height: 20),
          Text(
            'Say what you actually mean.',
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.displaySmall,
          ),
          const SizedBox(height: 10),
          Text(
            'Nex turns the messy version of your mood into real options you can watch.',
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.bodyLarge,
          ),
          const SizedBox(height: 28),
          for (final prompt in [
            'I have 1 hour 45 and want something tense.',
            'What’s good on TV tonight?',
            'Something like Arrival, but less slow.',
          ])
            Padding(
              padding: const EdgeInsets.only(bottom: 9),
              child: OutlinedButton(
                onPressed: () => onPrompt(prompt),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Text(prompt),
                ),
              ),
            ),
        ],
      ),
    ),
  );
}

class _Message extends StatelessWidget {
  const _Message({
    required this.message,
    required this.onPrompt,
    required this.actionsEnabled,
  });
  final ChatMessage message;
  final ValueChanged<String> onPrompt;
  final bool actionsEnabled;

  Widget _prose(BuildContext context, String text) {
    final scheme = Theme.of(context).colorScheme;
    final style = TextStyle(
      fontSize: 16,
      height: 1.5,
      color: message.fromUser ? scheme.onPrimary : scheme.onSurface,
    );
    if (!message.fromUser) return AssistantProse(text, style: style);
    return NexTheme.accentSelection(
      foreground: scheme.onPrimary,
      background: scheme.primary,
      child: SelectableText(text, style: style),
    );
  }

  @override
  Widget build(BuildContext context) => Align(
    alignment: message.fromUser ? Alignment.centerRight : Alignment.centerLeft,
    child: ConstrainedBox(
      constraints: BoxConstraints(maxWidth: message.fromUser ? 330 : 600),
      child: Column(
        crossAxisAlignment: message.fromUser
            ? CrossAxisAlignment.end
            : CrossAxisAlignment.start,
        children: message.blocks
            .map(
              (block) => Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: switch (block) {
                  KnowledgeChatBlock() => KnowledgeAnswer(block: block),
                  LibraryChangesChatBlock() => ChatLibraryChanges(block: block),
                  TextChatBlock() => Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 13,
                    ),
                    decoration: BoxDecoration(
                      color: message.fromUser
                          ? Theme.of(context).colorScheme.primary
                          : Colors.transparent,
                      borderRadius: BorderRadius.circular(19),
                    ),
                    child: _prose(context, block.text),
                  ),
                  ConfirmationChatBlock() => Container(
                    padding: const EdgeInsets.all(15),
                    decoration: BoxDecoration(
                      color: Theme.of(context).colorScheme.primaryContainer,
                      borderRadius: BorderRadius.circular(18),
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.check_circle_outline,
                          color: Theme.of(context)
                              .colorScheme
                              .onPrimaryContainer,
                        ),
                        const SizedBox(width: 9),
                        Flexible(
                          child: NexTheme.accentSelection(
                            foreground: Theme.of(context)
                                .colorScheme
                                .onPrimaryContainer,
                            background: Theme.of(context)
                                .colorScheme
                                .primaryContainer,
                            child: SelectableText(
                              block.text,
                              style: TextStyle(
                                fontSize: 16,
                                height: 1.5,
                                color: Theme.of(context)
                                    .colorScheme
                                    .onPrimaryContainer,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  CarouselChatBlock() => SizedBox(
                    height: ContentCard.shelfHeight(context),
                    width: MediaQuery.sizeOf(context).width - 32,
                    child: ListView.separated(
                      scrollDirection: Axis.horizontal,
                      itemCount: block.items.length,
                      separatorBuilder: (_, _) => const SizedBox(width: 12),
                      itemBuilder: (_, index) =>
                          ContentCard(item: block.items[index], width: 140),
                    ),
                  ),
                  TvCarouselChatBlock() => SizedBox(
                    height: 150,
                    width: MediaQuery.sizeOf(context).width - 32,
                    child: ListView.separated(
                      scrollDirection: Axis.horizontal,
                      itemCount: block.items.length,
                      separatorBuilder: (_, _) => const SizedBox(width: 10),
                      itemBuilder: (_, index) =>
                          _ChatTvCard(program: block.items[index]),
                    ),
                  ),
                  ActionsChatBlock() => Wrap(
                    spacing: 8,
                    runSpacing: 7,
                    children: block.actions
                        .map(
                          (action) => _Suggestion(
                            label: chatActionLabel(action),
                            onPressed: actionsEnabled
                                ? () => onPrompt(action)
                                : null,
                          ),
                        )
                        .toList(),
                  ),
                },
              ),
            )
            .toList(),
      ),
    ),
  );
}

class _Suggestion extends StatelessWidget {
  const _Suggestion({required this.label, this.onPressed});
  final String label;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    const padding = EdgeInsets.symmetric(horizontal: 14, vertical: 10);
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final text = Text(label, softWrap: true);
    if (onPressed != null) {
      return OutlinedButton(
        onPressed: onPressed,
        style: OutlinedButton.styleFrom(
          minimumSize: const Size(48, 48),
          padding: padding,
        ),
        child: text,
      );
    }
    return DecoratedBox(
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Padding(
        padding: padding,
        child: DefaultTextStyle(
          style: theme.textTheme.labelLarge!.copyWith(
            color: scheme.onSurfaceVariant,
          ),
          child: text,
        ),
      ),
    );
  }
}

class _ChatTvCard extends StatelessWidget {
  const _ChatTvCard({required this.program});
  final TvProgram program;
  @override
  Widget build(BuildContext context) {
    final country = program.country;
    final zone = country == null ? null : TvGuideTime.forCountry(country);
    final start =
        zone?.time(program.startsAt) ?? localTimeLabel(program.startsAt);
    final end =
        zone?.time(program.endsAt, withZone: true) ??
        localTimeLabel(program.endsAt);
    return Container(
      width: 230,
      padding: const EdgeInsets.all(15),
      decoration: BoxDecoration(
        color: Theme.of(context).cardTheme.color,
        borderRadius: BorderRadius.circular(18),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                program.isLive ? Icons.sensors : Icons.schedule,
                size: 17,
                color: Theme.of(context).colorScheme.primary,
              ),
              const SizedBox(width: 7),
              Expanded(
                child: Text(
                  program.isLive
                      ? 'LIVE · ${program.channel}'
                      : program.channel,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.labelLarge,
                ),
              ),
            ],
          ),
          const Spacer(),
          Text(
            program.title,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: Theme.of(context).textTheme.titleLarge,
          ),
          const SizedBox(height: 5),
          Text(
            ['$start – $end', ?program.durationLabel].join(' · '),
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ],
      ),
    );
  }
}
