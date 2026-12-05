import 'package:flutter/material.dart';

import 'package:expense_tracker/models/agent_message.dart';
import 'package:expense_tracker/services/agent/ask_controller.dart';
import 'package:expense_tracker/services/agent/thread_summary.dart';
import 'package:expense_tracker/services/agent/write_gate.dart';
import 'package:expense_tracker/widgets/chat/answer_text.dart';
import 'package:expense_tracker/widgets/settings/agent_privacy_page.dart';
import 'package:expense_tracker/widgets/settings/agent_setup_page.dart';

/// The conversation screen.
///
/// Everything it does lives in [AskController]; this file is layout. A turn
/// shows the tools it called, because the one thing a person needs to know
/// about an answer is where the figures came from.
class AskPage extends StatefulWidget {
  const AskPage({super.key, AskController? controller})
    : _controller = controller;

  final AskController? _controller;

  @override
  State<AskPage> createState() => _AskPageState();
}

class _AskPageState extends State<AskPage> {
  late final AskController _controller = widget._controller ?? AskController();
  final _input = TextEditingController();
  final _scroll = ScrollController();
  late final bool _ownsController = widget._controller == null;

  @override
  void initState() {
    super.initState();
    _controller.addListener(_onChange);
    _controller.load();
  }

  @override
  void dispose() {
    _controller.removeListener(_onChange);
    if (_ownsController) _controller.dispose();
    _input.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _onChange() {
    if (!mounted) return;
    setState(() {});
    // Keep the newest turn in view without fighting the user's own scroll
    // mid-gesture.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_scroll.hasClients) return;
      _scroll.animateTo(
        _scroll.position.maxScrollExtent,
        duration: const Duration(milliseconds: 180),
        curve: Curves.easeOut,
      );
    });
  }

  Future<void> _send() async {
    final text = _input.text;
    if (text.trim().isEmpty) return;
    _input.clear();
    await _controller.send(text);
  }

  /// The thread list, as a sheet rather than a drawer: it is a short list
  /// opened to pick one thing from, and a drawer would put it behind a
  /// gesture that fights the chat's own scrolling.
  Future<void> _openThreads() async {
    await _controller.refreshThreads();
    if (!mounted) return;

    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (sheetContext) => _ThreadSheet(
        threads: _controller.threads,
        current: _controller.conversationId,
        onOpen: (id) {
          Navigator.of(sheetContext).pop();
          _controller.openThread(id);
        },
        onDelete: _controller.deleteThread,
        onNew: () {
          Navigator.of(sheetContext).pop();
          _controller.startNew();
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final messages = _controller.messages;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Ask'),
        actions: [
          IconButton(
            tooltip: 'Your conversations',
            icon: const Icon(Icons.forum_outlined),
            onPressed: _controller.isSending ? null : _openThreads,
          ),
          IconButton(
            tooltip: 'New conversation',
            icon: const Icon(Icons.add_comment_outlined),
            onPressed: _controller.isSending ? null : _controller.startNew,
          ),
          IconButton(
            tooltip: 'What gets sent',
            icon: const Icon(Icons.privacy_tip_outlined),
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute(builder: (ctx) => const AgentPrivacyPage()),
            ),
          ),
        ],
      ),
      body: Column(
        children: [
          Expanded(
            child: _controller.isLoading
                ? const Center(child: CircularProgressIndicator())
                : messages.isEmpty
                ? _Empty(onPick: (question) => _controller.send(question))
                : ListView.builder(
                    controller: _scroll,
                    padding: const EdgeInsets.all(12),
                    itemCount: messages.length,
                    itemBuilder: (ctx, index) =>
                        _Bubble(message: messages[index]),
                  ),
          ),
          // Once the model starts writing, the words are better news
          // than a spinner.
          if (_controller.isSending)
            _controller.streamingText.isEmpty
                ? const _Thinking()
                : _StreamingBubble(text: _controller.streamingText),
          for (final write in _controller.pendingWrites)
            _ConfirmCard(
              write: write,
              onConfirm: () => _controller.confirmWrite(write.id),
              onCancel: () => _controller.cancelWrite(write.id),
            ),
          if (_controller.lastWrite != null) _undoBar(theme),
          if (_controller.undoMessage != null)
            Container(
              width: double.infinity,
              color: theme.colorScheme.errorContainer,
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
              child: Text(
                _controller.undoMessage!,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onErrorContainer,
                ),
              ),
            ),
          if (_controller.failure != null) _failureBar(theme),
          _grounding(theme),
          _composer(theme),
        ],
      ),
    );
  }

  /// Offered after a write, because the moment someone wants it back is
  /// the moment just after they agreed to it.
  Widget _undoBar(ThemeData theme) {
    return Container(
      width: double.infinity,
      color: theme.colorScheme.secondaryContainer,
      padding: const EdgeInsets.fromLTRB(16, 6, 8, 6),
      child: Row(
        children: [
          Expanded(
            child: Text(
              _controller.lastWrite!.summary,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSecondaryContainer,
              ),
            ),
          ),
          TextButton(
            onPressed: _controller.undoLastWrite,
            child: const Text('Undo'),
          ),
        ],
      ),
    );
  }

  Widget _failureBar(ThemeData theme) {
    final blocker = _controller.blocker;
    return Container(
      width: double.infinity,
      color: theme.colorScheme.errorContainer,
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
      child: Row(
        children: [
          Expanded(
            child: Text(
              _controller.failure!,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onErrorContainer,
              ),
            ),
          ),
          const SizedBox(width: 8),
          if (blocker == AskBlocker.needsKey)
            TextButton(
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute(builder: (ctx) => const AgentSetupPage()),
              ),
              child: const Text('Set up'),
            )
          else if (blocker == AskBlocker.dataPolicy)
            TextButton(
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute(builder: (ctx) => const AgentPrivacyPage()),
              ),
              child: const Text('Data policy'),
            )
          else if (blocker == AskBlocker.retryable)
            TextButton(
              onPressed: _controller.isSending ? null : _controller.retryLast,
              child: const Text('Try again'),
            ),
        ],
      ),
    );
  }

  /// A quiet note when a figure in the last answer matched no tool result.
  ///
  /// It is not hidden behind a developer flag, because the person reading
  /// the answer is the one who would act on a made-up number.
  Widget _grounding(ThemeData theme) {
    final report = _controller.lastGrounding;
    if (report == null || report.isGrounded) return const SizedBox.shrink();
    return Container(
      width: double.infinity,
      color: theme.colorScheme.tertiaryContainer,
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
      child: Text(
        'Check this one: ${report.describe()}',
        style: theme.textTheme.bodySmall?.copyWith(
          color: theme.colorScheme.onTertiaryContainer,
        ),
      ),
    );
  }

  Widget _composer(ThemeData theme) {
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Expanded(
              child: TextField(
                controller: _input,
                minLines: 1,
                maxLines: 4,
                textInputAction: TextInputAction.send,
                onSubmitted: (_) => _send(),
                decoration: const InputDecoration(
                  hintText: 'Ask about your money',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
              ),
            ),
            const SizedBox(width: 8),
            IconButton.filled(
              onPressed: _controller.isSending ? null : _send,
              icon: const Icon(Icons.arrow_upward_rounded),
            ),
          ],
        ),
      ),
    );
  }
}

class _Thinking extends StatelessWidget {
  const _Thinking();

  @override
  Widget build(BuildContext context) {
    return const Padding(
      padding: EdgeInsets.symmetric(horizontal: 16, vertical: 6),
      child: Row(
        children: [
          SizedBox(
            width: 14,
            height: 14,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
          SizedBox(width: 10),
          Text('Reading your data'),
        ],
      ),
    );
  }
}

class _Empty extends StatelessWidget {
  const _Empty({required this.onPick});

  final void Function(String question) onPick;

  static const _questions = [
    'Where did my money go this month?',
    'Am I inside my budget?',
    'What can I safely spend today?',
    'Who owes me money?',
    'What bills are due this month?',
  ];

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ListView(
      padding: const EdgeInsets.all(24),
      children: [
        const SizedBox(height: 24),
        Icon(
          Icons.auto_awesome_outlined,
          size: 40,
          color: theme.colorScheme.primary,
        ),
        const SizedBox(height: 12),
        Text('Ask about your money', style: theme.textTheme.titleMedium),
        const SizedBox(height: 4),
        Text(
          'It reads what is on this phone and works the figures out with '
          'the app\'s own calculators. It can record something for you, but '
          'only once you have confirmed it.',
          style: theme.textTheme.bodySmall,
        ),
        const SizedBox(height: 20),
        for (final question in _questions)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: OutlinedButton(
              onPressed: () => onPick(question),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(question),
              ),
            ),
          ),
      ],
    );
  }
}

class _Bubble extends StatelessWidget {
  const _Bubble({required this.message});

  final AgentMessage message;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final mine = message.role == MessageRole.user;

    return Align(
      alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
      child: Container(
        constraints: const BoxConstraints(maxWidth: 520),
        margin: const EdgeInsets.only(bottom: 10),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: mine
              ? theme.colorScheme.primaryContainer
              : theme.colorScheme.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(12),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // The user's own words go out as they typed them; the
            // model's are markdown whether or not anyone asked.
            if (mine)
              Text(
                message.text,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.onPrimaryContainer,
                ),
              )
            else
              AnswerText(
                message.text,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.onSurface,
                ),
              ),
            if (message.toolCalls.isNotEmpty) ...[
              const SizedBox(height: 8),
              _ToolTrail(calls: message.toolCalls),
            ],
          ],
        ),
      ),
    );
  }
}

/// What the answer was built from.
class _ToolTrail extends StatelessWidget {
  const _ToolTrail({required this.calls});

  final List<ToolCallSummary> calls;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final failed = calls.where((call) => !call.ok).length;

    return Theme(
      data: theme.copyWith(dividerColor: Colors.transparent),
      child: ExpansionTile(
        tilePadding: EdgeInsets.zero,
        childrenPadding: EdgeInsets.zero,
        dense: true,
        visualDensity: VisualDensity.compact,
        title: Text(
          failed == 0
              ? 'Read ${calls.length} ${calls.length == 1 ? "thing" : "things"}'
              : 'Read ${calls.length} things, $failed refused',
          style: theme.textTheme.bodySmall,
        ),
        children: [
          for (final call in calls)
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(
                    call.ok
                        ? Icons.check_circle_outline_rounded
                        : Icons.error_outline_rounded,
                    size: 14,
                    color: call.ok
                        ? theme.colorScheme.primary
                        : theme.colorScheme.error,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      call.argumentLine.isEmpty
                          ? call.name
                          : '${call.name} — ${call.argumentLine}',
                      style: theme.textTheme.bodySmall?.copyWith(
                        fontFamily: 'monospace',
                      ),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

/// What the user is agreeing to, field by field.
///
/// Every value that will be written is on the card. A card that summarises
/// — "an expense for groceries" — is a card that can hide a wrong amount
/// or a wrong date behind a reasonable-sounding sentence, and the whole
/// point of this step is that nothing is written until a person has seen
/// exactly what it is.
class _ConfirmCard extends StatelessWidget {
  const _ConfirmCard({
    required this.write,
    required this.onConfirm,
    required this.onCancel,
  });

  final PendingWrite write;
  final VoidCallback onConfirm;
  final VoidCallback onCancel;

  static String _label(String key) {
    final words = key.split('_');
    final first = words.first;
    return [
      first[0].toUpperCase() + first.substring(1),
      ...words.skip(1),
    ].join(' ');
  }

  static String _value(Object? value) {
    if (value is bool) return value ? 'Yes' : 'No';
    return '$value';
  }

  /// One line per row of a list field, one line for anything else.
  static List<String> _lines(Object? value) {
    if (value is Iterable) return [for (final item in value) _value(item)];
    return [_value(value)];
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      margin: const EdgeInsets.fromLTRB(12, 4, 12, 8),
      color: theme.colorScheme.surfaceContainerHighest,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  Icons.edit_note_rounded,
                  size: 18,
                  color: theme.colorScheme.primary,
                ),
                const SizedBox(width: 8),
                Text(write.title, style: theme.textTheme.titleSmall),
              ],
            ),
            const SizedBox(height: 10),
            for (final entry in write.preview.entries)
              Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SizedBox(
                      width: 110,
                      child: Text(
                        _label(entry.key),
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                    Expanded(
                      // A list is spelled out line by line rather than
                      // counted: a bulk re-tag that says "10 expenses"
                      // hides the wrong one inside the number.
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          for (final line in _lines(entry.value))
                            Text(line, style: theme.textTheme.bodyMedium),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            const SizedBox(height: 4),
            Text(
              'Nothing has been saved yet.',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextButton(onPressed: onCancel, child: const Text('Cancel')),
                const SizedBox(width: 4),
                FilledButton(
                  onPressed: onConfirm,
                  child: const Text('Confirm'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// The list of saved conversations.
class _ThreadSheet extends StatefulWidget {
  const _ThreadSheet({
    required this.threads,
    required this.current,
    required this.onOpen,
    required this.onDelete,
    required this.onNew,
  });

  final List<ThreadSummary> threads;
  final String current;
  final void Function(String id) onOpen;
  final Future<void> Function(String id) onDelete;
  final VoidCallback onNew;

  @override
  State<_ThreadSheet> createState() => _ThreadSheetState();
}

class _ThreadSheetState extends State<_ThreadSheet> {
  late List<ThreadSummary> _threads = widget.threads;

  static String _when(DateTime at) {
    final now = DateTime.now();
    final day = DateTime(at.year, at.month, at.day);
    final today = DateTime(now.year, now.month, now.day);
    final days = today.difference(day).inDays;
    if (days == 0) {
      final hour = at.hour % 12 == 0 ? 12 : at.hour % 12;
      final minute = at.minute.toString().padLeft(2, '0');
      return '$hour:$minute ${at.hour < 12 ? 'am' : 'pm'}';
    }
    if (days == 1) return 'Yesterday';
    if (days < 7) return '$days days ago';
    return '${at.day}/${at.month}/${at.year}';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 8, 4),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    'Your conversations',
                    style: theme.textTheme.titleMedium,
                  ),
                ),
                TextButton.icon(
                  onPressed: widget.onNew,
                  icon: const Icon(Icons.add_comment_outlined, size: 18),
                  label: const Text('New'),
                ),
              ],
            ),
          ),
          if (_threads.isEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
              child: Text(
                'Nothing saved yet. Ask something and it will be here.',
                style: theme.textTheme.bodySmall,
              ),
            )
          else
            Flexible(
              child: ListView.builder(
                shrinkWrap: true,
                itemCount: _threads.length,
                itemBuilder: (context, index) {
                  final thread = _threads[index];
                  final open = thread.id == widget.current;
                  return ListTile(
                    selected: open,
                    leading: Icon(
                      open
                          ? Icons.chat_bubble
                          : Icons.chat_bubble_outline_rounded,
                      size: 20,
                    ),
                    title: Text(
                      thread.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    subtitle: Text(
                      '${_when(thread.lastAt)} · '
                      '${thread.messageCount} message'
                      '${thread.messageCount == 1 ? '' : 's'}',
                    ),
                    trailing: IconButton(
                      tooltip: 'Delete',
                      icon: const Icon(Icons.delete_outline, size: 20),
                      onPressed: () async {
                        await widget.onDelete(thread.id);
                        if (!context.mounted) return;
                        setState(
                          () => _threads = [
                            for (final item in _threads)
                              if (item.id != thread.id) item,
                          ],
                        );
                      },
                    ),
                    onTap: () => widget.onOpen(thread.id),
                  );
                },
              ),
            ),
        ],
      ),
    );
  }
}

/// The answer as it is being written.
///
/// Deliberately the same shape as a finished one, so nothing moves when
/// the turn ends and the real message takes its place.
class _StreamingBubble extends StatelessWidget {
  const _StreamingBubble({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Align(
      alignment: Alignment.centerLeft,
      child: Container(
        constraints: const BoxConstraints(maxWidth: 520),
        margin: const EdgeInsets.fromLTRB(12, 0, 12, 10),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: theme.colorScheme.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(12),
        ),
        child: AnswerText(
          text,
          style: theme.textTheme.bodyMedium?.copyWith(
            color: theme.colorScheme.onSurface,
          ),
        ),
      ),
    );
  }
}
