import 'package:flutter/material.dart';

import 'package:expense_tracker/widgets/common/top_notice.dart';

import 'package:expense_tracker/models/agent_message.dart';
import 'package:expense_tracker/services/agent/ask_controller.dart';
import 'package:expense_tracker/services/agent/thread_summary.dart';
import 'package:expense_tracker/services/agent/write_gate.dart';
import 'package:expense_tracker/services/speech/device_transcriber.dart';
import 'package:expense_tracker/services/speech/speech_transcriber.dart';
import 'package:expense_tracker/widgets/chat/answer_text.dart';
import 'package:expense_tracker/widgets/chat/hold_to_talk_button.dart';
import 'package:expense_tracker/widgets/settings/agent_privacy_page.dart';
import 'package:expense_tracker/widgets/settings/agent_setup_page.dart';

/// The conversation screen.
///
/// Everything it does lives in [AskController]; this file is layout. A turn
/// shows the tools it called, because the one thing a person needs to know
/// about an answer is where the figures came from.
///
/// The look follows from one decision: **the two voices are not the same
/// kind of thing.** A question is a short aside and gets a small tinted
/// bubble. An answer is the document the screen exists for — it is the
/// figure somebody is about to act on — so it is not boxed at all. It is
/// set on the page at full measure with a thin rule down its left edge, in
/// tabular figures so the digits do not jitter as they stream in and so
/// two amounts on separate lines line up.
///
/// Everything else is deliberately quiet. The four things that can be
/// said about a turn — an undo, a failure, a figure the check could not
/// account for, a refused undo — share one [_Notice] row instead of four
/// full-bleed coloured bands competing above the composer.
class AskPage extends StatefulWidget {
  const AskPage({
    super.key,
    AskController? controller,
    SpeechTranscriber? transcriber,
  }) : _controller = controller,
       _transcriber = transcriber;

  final AskController? _controller;

  /// Injected by tests, which have no microphone and want none.
  final SpeechTranscriber? _transcriber;

  @override
  State<AskPage> createState() => _AskPageState();
}

class _AskPageState extends State<AskPage> {
  late final AskController _controller = widget._controller ?? AskController();
  late final SpeechTranscriber _transcriber =
      widget._transcriber ?? DeviceSpeechTranscriber();
  final _input = TextEditingController();
  final _scroll = ScrollController();
  late final bool _ownsController = widget._controller == null;
  late final bool _ownsTranscriber = widget._transcriber == null;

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
    // Before the controllers, so a session still open does not outlive the
    // screen holding the microphone.
    if (_ownsTranscriber) _transcriber.dispose();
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

  /// What was heard goes in the field, not to the model.
  ///
  /// The whole session's text replaces what speech put there before, so a
  /// revised guess corrects itself rather than stacking up; anything the
  /// user typed by hand stays in front of it.
  void _onHeard(String text) {
    if (text.isEmpty) return;
    _input
      ..text = _typedBefore == null ? text : '${_typedBefore!} $text'
      ..selection = TextSelection.collapsed(offset: _input.text.length);
  }

  /// What was in the field when this speech session began, so speaking
  /// adds to a half-typed question rather than wiping it.
  String? _typedBefore;

  void _rememberWhatWasTyped() {
    final typed = _input.text.trim();
    _typedBefore = typed.isEmpty ? null : typed;
  }

  void _sayHint(String hint) {
    if (!mounted) return;
    TopNotice.show(context, message: hint, icon: Icons.mic_none_rounded);
  }

  void _saySomethingWentWrong(SpeechException failure) {
    if (!mounted) return;
    // The one failure a message cannot fix on its own: only the system
    // settings can give the microphone back.
    final needsSettings =
        failure.failure == SpeechFailure.permissionPermanentlyDenied;
    TopNotice.show(
      context,
      message: failure.message,
      tone: TopNoticeTone.error,
      actionLabel: needsSettings ? 'Settings' : null,
      onAction: needsSettings
          ? () {
              final transcriber = _transcriber;
              if (transcriber is DeviceSpeechTranscriber) {
                transcriber.openSettings();
              }
            }
          : null,
    );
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
                    padding: const EdgeInsets.fromLTRB(14, 16, 14, 8),
                    itemCount: messages.length,
                    itemBuilder: (ctx, index) =>
                        messages[index].role == MessageRole.user
                        ? _Question(message: messages[index])
                        : _Answer(message: messages[index]),
                  ),
          ),
          // Once the model starts writing, the words are better news
          // than a spinner.
          if (_controller.isSending)
            _controller.streamingText.isEmpty || _controller.isStopping
                ? _Thinking(
                    label: _controller.isStopping
                        ? 'Stopping'
                        : 'Reading your data',
                  )
                : _Answer.streaming(_controller.streamingText),
          for (final write in _controller.pendingWrites)
            _ConfirmCard(
              write: write,
              onConfirm: () => _controller.confirmWrite(write.id),
              onCancel: () => _controller.cancelWrite(write.id),
            ),
          ..._notices(theme),
          _composer(theme),
        ],
      ),
    );
  }

  /// Everything the screen has to say about the last turn, in one shape.
  ///
  /// Four things can need saying and they are not equals, so they are
  /// ordered by what a person should deal with first: a failure stops
  /// them, an undo is time-sensitive, a figure to check is a warning, a
  /// refused undo is an explanation.
  List<Widget> _notices(ThemeData theme) {
    final scheme = theme.colorScheme;
    final notices = <Widget>[];

    final failure = _controller.failure;
    if (failure != null) {
      notices.add(
        _Notice(
          icon: Icons.cloud_off_rounded,
          text: failure,
          tint: scheme.error,
          action: switch (_controller.blocker) {
            AskBlocker.needsKey => ('Set up', _openSetup),
            AskBlocker.dataPolicy => ('Data policy', _openPrivacy),
            AskBlocker.retryable => (
              'Try again',
              _controller.isSending ? null : _controller.retryLast,
            ),
            _ => null,
          },
        ),
      );
    }

    // The moment someone wants a record back is the moment just after it
    // was made, so this sits where their eyes already are.
    final write = _controller.lastWrite;
    if (write != null) {
      notices.add(
        _Notice(
          icon: Icons.check_rounded,
          text: write.summary,
          tint: scheme.primary,
          action: ('Undo', _controller.undoLastWrite),
        ),
      );
    }

    // Not hidden behind a developer flag: the person reading the answer is
    // the one who would act on a made-up number.
    final report = _controller.lastGrounding;
    if (report != null && !report.isGrounded) {
      notices.add(
        _Notice(
          icon: Icons.error_outline_rounded,
          text: 'Check this one: ${report.describe()}',
          tint: scheme.tertiary,
        ),
      );
    }

    final refused = _controller.undoMessage;
    if (refused != null) {
      notices.add(
        _Notice(icon: Icons.history_rounded, text: refused, tint: scheme.error),
      );
    }

    return notices;
  }

  void _openSetup() => Navigator.of(
    context,
  ).push(MaterialPageRoute(builder: (ctx) => const AgentSetupPage()));

  void _openPrivacy() => Navigator.of(
    context,
  ).push(MaterialPageRoute(builder: (ctx) => const AgentPrivacyPage()));

  /// One field, with the microphone and send inside it.
  ///
  /// Three controls side by side were three competing shapes; this is one,
  /// and the field is the shape.
  Widget _composer(ThemeData theme) {
    final scheme = theme.colorScheme;
    final sending = _controller.isSending;

    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 6, 12, 10),
        child: Container(
          decoration: BoxDecoration(
            color: scheme.surfaceContainerHigh,
            borderRadius: BorderRadius.circular(26),
          ),
          padding: const EdgeInsets.fromLTRB(18, 4, 6, 4),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Expanded(
                child: TextField(
                  controller: _input,
                  minLines: 1,
                  maxLines: 5,
                  textInputAction: TextInputAction.send,
                  onSubmitted: (_) => _send(),
                  style: theme.textTheme.bodyLarge,
                  decoration: InputDecoration(
                    hintText: 'Ask about your money',
                    hintStyle: theme.textTheme.bodyLarge?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                    border: InputBorder.none,
                    isDense: true,
                    contentPadding: const EdgeInsets.symmetric(vertical: 12),
                  ),
                ),
              ),
              HoldToTalkButton(
                transcriber: _transcriber,
                enabled: !sending,
                onStart: _rememberWhatWasTyped,
                onText: _onHeard,
                onFailure: (failure) => _saySomethingWentWrong(failure),
                onHint: _sayHint,
              ),
              const SizedBox(width: 2),
              // One button in one place. While a turn is running it is
              // the way out of it, because the thing a person wants when
              // an answer is going wrong is to stop it, and asking them
              // to find a second control to do that is asking too much.
              IconButton.filled(
                tooltip: sending ? 'Stop' : 'Send',
                onPressed: sending
                    ? (_controller.isStopping ? null : _controller.stop)
                    : _send,
                icon: Icon(
                  sending ? Icons.stop_rounded : Icons.arrow_upward_rounded,
                  size: 20,
                ),
                visualDensity: VisualDensity.compact,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// One line about the last turn: what happened, and the one thing to do
/// about it.
///
/// A row rather than a coloured band. A band reads as a system error
/// whatever it says, and three of the four things this shows are not
/// errors at all.
class _Notice extends StatelessWidget {
  const _Notice({
    required this.icon,
    required this.text,
    required this.tint,
    this.action,
  });

  final IconData icon;
  final String text;
  final Color tint;

  /// A label and what it does. Null for a notice that is only news.
  final (String, VoidCallback?)? action;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final deed = action;

    return Padding(
      padding: EdgeInsets.fromLTRB(16, 4, deed == null ? 16 : 6, 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Icon(icon, size: 16, color: tint),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              text,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          if (deed != null) ...[
            const SizedBox(width: 4),
            TextButton(
              onPressed: deed.$2,
              style: TextButton.styleFrom(
                foregroundColor: tint,
                visualDensity: VisualDensity.compact,
              ),
              child: Text(deed.$1),
            ),
          ],
        ],
      ),
    );
  }
}

/// Where the answer is about to appear, saying what is happening there.
///
/// Deliberately on the answer's own rule and measure, so the words take
/// its place rather than arriving somewhere else.
class _Thinking extends StatelessWidget {
  const _Thinking({this.label = 'Reading your data'});

  /// What the wait is for. Changes to 'Stopping' once Stop is pressed,
  /// because a turn takes a moment to reach a tidy end and a line that
  /// still says it is working reads as a button that did nothing.
  final String label;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 2, 14, 10),
      child: Row(
        children: [
          Container(
            width: 2,
            height: 18,
            decoration: BoxDecoration(
              color: theme.colorScheme.primary.withValues(alpha: 0.35),
              borderRadius: BorderRadius.circular(1),
            ),
          ),
          const SizedBox(width: 14),
          SizedBox(
            width: 13,
            height: 13,
            child: CircularProgressIndicator(
              strokeWidth: 1.8,
              color: theme.colorScheme.primary,
            ),
          ),
          const SizedBox(width: 10),
          Text(
            label,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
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
      padding: const EdgeInsets.fromLTRB(24, 48, 24, 24),
      children: [
        Text(
          'Ask about your money',
          style: theme.textTheme.headlineSmall?.copyWith(
            fontWeight: FontWeight.w500,
          ),
        ),
        const SizedBox(height: 8),
        Text(
          'It reads what is on this phone and works the figures out with '
          'the app\'s own calculators. It can record an expense, a bill or '
          'a loan straight away \u2014 you can undo anything it records.',
          style: theme.textTheme.bodyMedium?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
            height: 1.5,
          ),
        ),
        const SizedBox(height: 28),
        // Prompts, not primary actions, so they are the size of prompts.
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final question in _questions)
              ActionChip(
                label: Text(question),
                onPressed: () => onPick(question),
                side: BorderSide(color: theme.colorScheme.outlineVariant),
                backgroundColor: Colors.transparent,
                labelStyle: theme.textTheme.bodyMedium,
              ),
          ],
        ),
      ],
    );
  }
}

/// What the user asked, as an aside.
///
/// Small, tinted, and tight against the right edge. The corner nearest
/// the composer is squared off, which is the only ornament on it: it
/// points at where it was typed.
class _Question extends StatelessWidget {
  const _Question({required this.message});

  final AgentMessage message;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Align(
      alignment: Alignment.centerRight,
      child: Container(
        constraints: const BoxConstraints(maxWidth: 420),
        margin: const EdgeInsets.only(bottom: 18, left: 36),
        padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
        decoration: BoxDecoration(
          color: theme.colorScheme.secondaryContainer,
          borderRadius: const BorderRadius.only(
            topLeft: Radius.circular(18),
            topRight: Radius.circular(18),
            bottomLeft: Radius.circular(18),
            bottomRight: Radius.circular(6),
          ),
        ),
        child: Text(
          message.text,
          style: theme.textTheme.bodyMedium?.copyWith(
            color: theme.colorScheme.onSecondaryContainer,
            height: 1.35,
          ),
        ),
      ),
    );
  }
}

/// The answer, set on the page rather than boxed.
///
/// No bubble. An answer here is a figure somebody is about to spend money
/// on, so it gets the width and the leading of something meant to be
/// read, and a thin rule to say whose words they are. Figures are tabular
/// so they stop shifting as the text streams in, and so two amounts on
/// consecutive lines line up under each other.
class _Answer extends StatelessWidget {
  const _Answer({required this.message}) : streamingText = null;

  /// The same shape, for an answer still arriving. Nothing moves when the
  /// real message takes its place.
  const _Answer.streaming(String text) : message = null, streamingText = text;

  final AgentMessage? message;
  final String? streamingText;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final text = message?.text ?? streamingText ?? '';
    final calls = message?.toolCalls ?? const <ToolCallSummary>[];

    return Padding(
      padding: EdgeInsets.only(bottom: message == null ? 10 : 22, right: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 2,
            constraints: const BoxConstraints(minHeight: 20),
            margin: const EdgeInsets.only(top: 3),
            decoration: BoxDecoration(
              color: theme.colorScheme.primary.withValues(alpha: 0.35),
              borderRadius: BorderRadius.circular(1),
            ),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                AnswerText(
                  text,
                  style: theme.textTheme.bodyLarge?.copyWith(
                    color: theme.colorScheme.onSurface,
                    height: 1.45,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
                if (calls.isNotEmpty) ...[
                  const SizedBox(height: 10),
                  _ToolTrail(calls: calls),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// What the answer was built from.
///
/// One quiet line that opens into a list. It was an ExpansionTile full of
/// monospace, which put developer furniture in the middle of a sentence
/// about somebody's rent; the names are still exact, because the point of
/// showing them is that they can be checked.
class _ToolTrail extends StatefulWidget {
  const _ToolTrail({required this.calls});

  final List<ToolCallSummary> calls;

  @override
  State<_ToolTrail> createState() => _ToolTrailState();
}

class _ToolTrailState extends State<_ToolTrail> {
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final calls = widget.calls;
    final failed = calls.where((call) => !call.ok).length;
    final quiet = theme.textTheme.bodySmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        InkWell(
          onTap: () => setState(() => _open = !_open),
          borderRadius: BorderRadius.circular(6),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 2, horizontal: 2),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  failed == 0
                      ? 'Read ${calls.length} '
                            '${calls.length == 1 ? "thing" : "things"}'
                      : 'Read ${calls.length} things, $failed refused',
                  style: quiet,
                ),
                const SizedBox(width: 2),
                Icon(
                  _open
                      ? Icons.keyboard_arrow_up_rounded
                      : Icons.keyboard_arrow_down_rounded,
                  size: 16,
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ],
            ),
          ),
        ),
        if (_open)
          Padding(
            padding: const EdgeInsets.only(top: 4, left: 2),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final call in calls)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 3),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Padding(
                          padding: const EdgeInsets.only(top: 3),
                          child: Icon(
                            call.ok ? Icons.check_rounded : Icons.close_rounded,
                            size: 13,
                            color: call.ok
                                ? theme.colorScheme.primary
                                : theme.colorScheme.error,
                          ),
                        ),
                        const SizedBox(width: 7),
                        Expanded(
                          child: Text(
                            call.argumentLine.isEmpty
                                ? call.name
                                : '${call.name} — ${call.argumentLine}',
                            style: quiet,
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
      ],
    );
  }
}

/// What the user is agreeing to, field by field.
///
/// Shown for a write that changes or removes an existing record; an
/// addition does not come through here at all. Every value that will be
/// written is on the card. A card that summarises — "re-tag some
/// expenses" — is a card that can hide the wrong row behind a
/// reasonable-sounding sentence, and the whole point of this step is that
/// nothing happens until a person has seen exactly what it is.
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
    // Flat and outlined rather than raised: this is a form somebody is
    // about to sign, not a notification.
    return Container(
      margin: const EdgeInsets.fromLTRB(14, 4, 14, 10),
      decoration: BoxDecoration(
        color: theme.colorScheme.surface,
        border: Border.all(color: theme.colorScheme.outlineVariant),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              write.title,
              style: theme.textTheme.titleSmall?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 12),
            for (final entry in write.preview.entries)
              Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SizedBox(
                      width: 104,
                      child: Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: Text(
                          _label(entry.key),
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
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
                            Text(
                              line,
                              style: theme.textTheme.bodyMedium?.copyWith(
                                fontFeatures: const [
                                  FontFeature.tabularFigures(),
                                ],
                              ),
                            ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            const SizedBox(height: 8),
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
                      '${thread.messageCount} message'
                      '${thread.messageCount == 1 ? '' : 's'}, '
                      '${_when(thread.lastAt).toLowerCase()}',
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
