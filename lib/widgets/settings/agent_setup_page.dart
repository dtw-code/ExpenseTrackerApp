import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:expense_tracker/services/agent/agent_runner.dart';
import 'package:expense_tracker/services/agent/transport/api_key_store.dart';
import 'package:expense_tracker/services/agent/transport/openrouter_client.dart';

/// Where the user hands over their own OpenRouter key.
///
/// Their key, their account, their credits. Nothing is shipped in the app
/// and there is no server in between, which also means the app never sees a
/// bill and never holds anybody else's secret.
///
/// The key is checked here, against `GET /api/v1/key`, so a typo fails on
/// this screen instead of halfway through a conversation.
class AgentSetupPage extends StatefulWidget {
  const AgentSetupPage({super.key, ApiKeyStore? keys, AgentRunner? runner})
    : _keys = keys,
      _runner = runner;

  final ApiKeyStore? _keys;

  /// Injected by the test that drives the round trip.
  final AgentRunner? _runner;

  @override
  State<AgentSetupPage> createState() => _AgentSetupPageState();
}

class _AgentSetupPageState extends State<AgentSetupPage> {
  late final ApiKeyStore _keys = widget._keys ?? ApiKeyStore();
  final _controller = TextEditingController();

  bool _isLoading = true;
  bool _isBusy = false;
  bool _obscured = true;
  bool _hasKey = false;
  String? _maskedKey;
  KeyStatus? _status;
  String? _message;
  bool _messageIsError = false;
  String? _testAnswer;
  String? _testFailure;
  bool _isTesting = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final stored = await _keys.read();
    if (!mounted) return;
    setState(() {
      _hasKey = stored != null && stored.trim().isNotEmpty;
      _maskedKey = _hasKey ? maskSecret(stored) : null;
      _isLoading = false;
    });
    if (_hasKey) _refreshStatus();
  }

  Future<void> _refreshStatus() async {
    setState(() => _isBusy = true);
    final result = await _keys.checkStored();
    if (!mounted) return;
    setState(() {
      _isBusy = false;
      _status = result.status;
      _message = result.isOk ? null : result.message;
      _messageIsError = !result.isOk && result.check == KeyCheck.invalid;
    });
  }

  Future<void> _saveTypedKey() async {
    final typed = _controller.text.trim();
    setState(() {
      _isBusy = true;
      _message = null;
    });

    final result = await _keys.check(typed);
    if (!mounted) return;

    if (!result.isOk) {
      setState(() {
        _isBusy = false;
        _message = result.message;
        // A rate limit or a dead connection says nothing about the key, so
        // it is not shown as the user's mistake.
        _messageIsError = result.check == KeyCheck.invalid;
      });
      return;
    }

    await _keys.save(typed);
    if (!mounted) return;
    _controller.clear();
    setState(() {
      _isBusy = false;
      _hasKey = true;
      _maskedKey = maskSecret(typed);
      _status = result.status;
      _message = 'Key saved.';
      _messageIsError = false;
    });
  }

  Future<void> _removeKey() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Remove key?'),
        content: const Text(
          'The conversation stops working until you enter a key again. '
          'Nothing else in the app is affected, and your OpenRouter account '
          'is untouched.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Keep'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Remove'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    await _keys.remove();
    if (!mounted) return;
    setState(() {
      _hasKey = false;
      _maskedKey = null;
      _status = null;
      _testAnswer = null;
      _testFailure = null;
      _message = 'Key removed from this device.';
      _messageIsError = false;
    });
  }

  /// One real round trip: a question, a tool call, an answer.
  ///
  /// This is the only way to know the whole path works — key, transport,
  /// tool definitions, the loop — and it is cheap, because it asks the fast
  /// model for one sentence off one trivial tool. Whatever it sends is on
  /// the privacy screen afterwards like any other request.
  Future<void> _sendTestRequest() async {
    setState(() {
      _isTesting = true;
      _testAnswer = null;
      _testFailure = null;
    });

    final runner = widget._runner ?? AgentRunner();
    try {
      final answer = await runner.selfTest();
      if (!mounted) return;
      setState(() {
        _isTesting = false;
        _testAnswer = answer.trim().isEmpty
            ? 'The model answered, but with no text.'
            : answer.trim();
      });
    } on TransportException catch (error) {
      if (!mounted) return;
      setState(() {
        _isTesting = false;
        _testFailure = error.userMessage;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Scaffold(
      appBar: AppBar(title: const Text('Assistant key')),
      body: _isLoading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
              children: [
                Text(
                  'The assistant talks to a model through OpenRouter using '
                  'your own key. It is billed to your OpenRouter account, '
                  'and it is stored only on this phone.',
                  style: theme.textTheme.bodyMedium,
                ),
                const SizedBox(height: 16),
                if (_hasKey) _storedKeyCard(theme) else _pasteCard(theme),
                if (_message != null) ...[
                  const SizedBox(height: 16),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(
                        _messageIsError
                            ? Icons.error_outline_rounded
                            : Icons.info_outline_rounded,
                        size: 18,
                        color: _messageIsError
                            ? theme.colorScheme.error
                            : theme.colorScheme.primary,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          _message!,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: _messageIsError
                                ? theme.colorScheme.error
                                : null,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
                const SizedBox(height: 24),
                Text('Getting a key', style: theme.textTheme.titleSmall),
                const SizedBox(height: 8),
                Text(
                  'Create one on OpenRouter, then paste it here. Set a '
                  'credit limit on the key while you are there — that is the '
                  'ceiling on what this app can ever spend.',
                  style: theme.textTheme.bodySmall,
                ),
                const SizedBox(height: 8),
                SelectableText(
                  ApiKeyStore.keysPageUrl,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.primary,
                  ),
                ),
              ],
            ),
    );
  }

  Widget _pasteCard(ThemeData theme) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TextField(
          controller: _controller,
          obscureText: _obscured,
          autocorrect: false,
          enableSuggestions: false,
          maxLines: 1,
          decoration: InputDecoration(
            labelText: 'OpenRouter API key',
            hintText: 'sk-or-v1-…',
            border: const OutlineInputBorder(),
            suffixIcon: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  tooltip: _obscured ? 'Show' : 'Hide',
                  icon: Icon(
                    _obscured
                        ? Icons.visibility_rounded
                        : Icons.visibility_off_rounded,
                  ),
                  onPressed: () => setState(() => _obscured = !_obscured),
                ),
                IconButton(
                  tooltip: 'Paste',
                  icon: const Icon(Icons.content_paste_rounded),
                  onPressed: () async {
                    final data = await Clipboard.getData(Clipboard.kTextPlain);
                    final text = data?.text?.trim();
                    if (text == null || text.isEmpty) return;
                    _controller.text = text;
                  },
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),
        FilledButton.icon(
          onPressed: _isBusy ? null : _saveTypedKey,
          icon: _isBusy
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.check_rounded),
          label: Text(_isBusy ? 'Checking' : 'Check and save'),
        ),
      ],
    );
  }

  Widget _storedKeyCard(ThemeData theme) {
    final status = _status;
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(Icons.key_rounded, size: 18),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    _maskedKey ?? '••••',
                    style: theme.textTheme.titleSmall,
                  ),
                ),
                IconButton(
                  tooltip: 'Check again',
                  icon: const Icon(Icons.refresh_rounded, size: 18),
                  onPressed: _isBusy ? null : _refreshStatus,
                ),
              ],
            ),
            if (status != null) ...[
              const SizedBox(height: 12),
              if (status.label != null && status.label!.isNotEmpty)
                _row(theme, 'Name on OpenRouter', status.label!),
              _row(theme, 'Spent with this key', _dollars(status.usage)),
              if (status.isUnlimited)
                _row(theme, 'Credit limit', 'None set')
              else ...[
                _row(theme, 'Credit limit', _dollars(status.limit)),
                if (status.limitRemaining != null)
                  _row(theme, 'Left', _dollars(status.limitRemaining)),
                if (status.limitReset != null)
                  _row(theme, 'Resets', status.limitReset!),
              ],
              if (status.isUnlimited) ...[
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: theme.colorScheme.errorContainer,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    'This key has no credit limit, so the app can spend '
                    'your whole OpenRouter balance. Setting a limit on the '
                    'key is worth two minutes.',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onErrorContainer,
                    ),
                  ),
                ),
              ],
            ],
            const SizedBox(height: 12),
            OutlinedButton.icon(
              onPressed: _isTesting ? null : _sendTestRequest,
              icon: _isTesting
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.send_rounded, size: 18),
              label: Text(_isTesting ? 'Sending' : 'Send a test request'),
            ),
            if (_testAnswer != null) ...[
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: theme.colorScheme.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'The model answered, using a tool on this phone:',
                      style: theme.textTheme.bodySmall,
                    ),
                    const SizedBox(height: 4),
                    Text(_testAnswer!, style: theme.textTheme.bodyMedium),
                  ],
                ),
              ),
            ],
            if (_testFailure != null) ...[
              const SizedBox(height: 12),
              Text(
                _testFailure!,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.error,
                ),
              ),
            ],
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: _isBusy ? null : _removeKey,
                icon: const Icon(Icons.delete_outline_rounded, size: 18),
                label: const Text('Remove key'),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _row(ThemeData theme, String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(label, style: theme.textTheme.bodySmall),
          Text(
            value,
            style: theme.textTheme.bodySmall?.copyWith(
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }

  static String _dollars(double? amount) {
    if (amount == null) return '—';
    return '\$${amount.toStringAsFixed(2)}';
  }
}
