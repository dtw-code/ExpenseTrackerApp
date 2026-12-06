import 'package:flutter/material.dart';

import 'package:expense_tracker/widgets/common/top_notice.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

import 'package:expense_tracker/services/agent/transport/agent_settings.dart';
import 'package:expense_tracker/services/agent/transport/request_log.dart';

/// What left the phone, and the switch that stops anything leaving.
///
/// The payload shown here is the body that was actually sent, not a
/// description of it, because a privacy screen that paraphrases is worth
/// nothing. The key never appears: header values are masked at the point the
/// record is built.
class AgentPrivacyPage extends StatefulWidget {
  const AgentPrivacyPage({super.key, RequestLog? log, AgentSettings? settings})
    : _log = log,
      _settings = settings;

  final RequestLog? _log;
  final AgentSettings? _settings;

  @override
  State<AgentPrivacyPage> createState() => _AgentPrivacyPageState();
}

class _AgentPrivacyPageState extends State<AgentPrivacyPage> {
  late final RequestLog _log = widget._log ?? RequestLog.instance;
  late final AgentSettings _settings = widget._settings ?? AgentSettings();

  final _timestamp = DateFormat('d MMM, h:mm:ss a');

  bool _isLoading = true;
  bool _onDeviceOnly = false;
  bool _denyDataCollection = true;

  @override
  void initState() {
    super.initState();
    _log.addListener(_onLogChanged);
    _load();
  }

  @override
  void dispose() {
    _log.removeListener(_onLogChanged);
    super.dispose();
  }

  void _onLogChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _load() async {
    final onDeviceOnly = await _settings.onDeviceOnly();
    final deny = await _settings.denyDataCollection();
    if (!mounted) return;
    setState(() {
      _onDeviceOnly = onDeviceOnly;
      _denyDataCollection = deny;
      _isLoading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final last = _log.last;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Assistant privacy'),
        actions: [
          if (!_log.isEmpty)
            IconButton(
              tooltip: 'Clear this list',
              icon: const Icon(Icons.delete_sweep_rounded),
              onPressed: () => setState(_log.clear),
            ),
        ],
      ),
      body: _isLoading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.only(bottom: 32),
              children: [
                SwitchListTile(
                  value: _onDeviceOnly,
                  title: const Text('On-device only'),
                  subtitle: const Text(
                    'Nothing is sent anywhere. Expenses, budgets, history '
                    'and every calculation keep working; the conversation '
                    'does not.',
                  ),
                  onChanged: (value) async {
                    setState(() => _onDeviceOnly = value);
                    await _settings.setOnDeviceOnly(value);
                  },
                ),
                const Divider(height: 1),
                SwitchListTile(
                  value: _denyDataCollection,
                  title: const Text('Refuse providers that keep data'),
                  subtitle: const Text(
                    'Sent with every request as data_collection: deny. Your '
                    'OpenRouter account settings are yours, so the app does '
                    'not rely on them.',
                  ),
                  onChanged: (value) async {
                    setState(() => _denyDataCollection = value);
                    await _settings.setDenyDataCollection(value);
                  },
                ),
                const Divider(height: 1),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 20, 16, 8),
                  child: Text(
                    'Last request',
                    style: theme.textTheme.titleSmall,
                  ),
                ),
                if (last == null)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: Text(
                      _onDeviceOnly
                          ? 'Nothing has been sent, and nothing can be while '
                                'on-device only is on.'
                          : 'Nothing has been sent yet.',
                      style: theme.textTheme.bodySmall,
                    ),
                  )
                else
                  _requestCard(theme, last, expandedByDefault: true),
                if (_log.entries.length > 1) ...[
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 20, 16, 8),
                    child: Text(
                      'Earlier in this session',
                      style: theme.textTheme.titleSmall,
                    ),
                  ),
                  for (final entry in _log.entries.skip(1))
                    _requestCard(theme, entry),
                ],
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 24, 16, 0),
                  child: Text(
                    'This list is kept in memory only and is gone when the '
                    'app closes. Nothing here is written to the database.',
                    style: theme.textTheme.bodySmall?.copyWith(
                      fontStyle: FontStyle.italic,
                    ),
                  ),
                ),
              ],
            ),
    );
  }

  Widget _requestCard(
    ThemeData theme,
    SentRequest request, {
    bool expandedByDefault = false,
  }) {
    final failed = request.failure != null;

    return Card(
      margin: const EdgeInsets.fromLTRB(16, 4, 16, 4),
      child: ExpansionTile(
        initiallyExpanded: expandedByDefault,
        tilePadding: const EdgeInsets.symmetric(horizontal: 16),
        title: Text(request.model, style: theme.textTheme.titleSmall),
        subtitle: Text(
          '${_timestamp.format(request.at)} · '
          '${_kilobytes(request.byteCount)} sent'
          '${failed ? ' · failed' : ''}',
          style: theme.textTheme.bodySmall?.copyWith(
            color: failed ? theme.colorScheme.error : null,
          ),
        ),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _row(theme, 'Sent to', request.endpoint),
                _row(
                  theme,
                  'Providers that keep data',
                  request.dataCollectionDenied ? 'Refused' : 'Allowed',
                ),
                _row(theme, 'Tools offered', '${request.toolNames.length}'),
                if (request.stopReason != null)
                  _row(theme, 'Stopped because', request.stopReason!),
                if (request.inputTokens != null)
                  _row(
                    theme,
                    'Tokens',
                    '${request.inputTokens} in, ${request.outputTokens} out',
                  ),
                if (request.cacheReadTokens != null)
                  _row(
                    theme,
                    'Read from cache',
                    request.cacheHit
                        ? '${request.cacheReadTokens} tokens'
                        : 'none — the prefix did not match',
                  ),
                if (request.costUsd != null)
                  _row(
                    theme,
                    'Cost',
                    '\$${request.costUsd!.toStringAsFixed(5)}',
                  ),
                if (failed)
                  _row(theme, 'Failure', request.failure!, isError: true),
                const SizedBox(height: 12),
                Text('Headers', style: theme.textTheme.labelMedium),
                const SizedBox(height: 4),
                for (final entry in request.headers.entries)
                  Text(
                    '${entry.key}: ${entry.value}',
                    style: const TextStyle(
                      fontFamily: 'monospace',
                      fontSize: 11,
                    ),
                  ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Text('Body', style: theme.textTheme.labelMedium),
                    const Spacer(),
                    IconButton(
                      tooltip: 'Copy',
                      icon: const Icon(Icons.copy_rounded, size: 16),
                      onPressed: () {
                        Clipboard.setData(ClipboardData(text: request.body));
                        TopNotice.show(
                          context,
                          message: 'Payload copied',
                          icon: Icons.copy_rounded,
                          tone: TopNoticeTone.success,
                        );
                      },
                    ),
                  ],
                ),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: theme.colorScheme.surfaceContainerHighest,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: SelectableText(
                    request.body,
                    style: const TextStyle(
                      fontFamily: 'monospace',
                      fontSize: 11,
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

  Widget _row(
    ThemeData theme,
    String label,
    String value, {
    bool isError = false,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 150,
            child: Text(label, style: theme.textTheme.bodySmall),
          ),
          Expanded(
            child: Text(
              value,
              style: theme.textTheme.bodySmall?.copyWith(
                fontWeight: FontWeight.w600,
                color: isError ? theme.colorScheme.error : null,
              ),
            ),
          ),
        ],
      ),
    );
  }

  static String _kilobytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    return '${(bytes / 1024).toStringAsFixed(1)} KB';
  }
}
