import 'dart:convert';

import 'package:flutter/material.dart';

import 'package:expense_tracker/widgets/common/top_notice.dart';
import 'package:flutter/services.dart';

import 'package:expense_tracker/services/agent/agent_tool.dart';
import 'package:expense_tracker/services/agent/tool_registry.dart';

/// A developer screen for running any tool by hand.
///
/// Every tool the agent will be given is listed here with its schema, takes
/// JSON arguments and shows exactly the JSON the model would see, timing
/// included. If a tool misbehaves, it misbehaves here first — this is where
/// the tool layer is checked on a real device against real data, before any
/// model is wired to it.
class ToolBenchPage extends StatefulWidget {
  const ToolBenchPage({super.key, ToolRegistry? registry, this.initialTool})
    : _registry = registry;

  final ToolRegistry? _registry;

  /// Which tool to open on, by name. Null opens on the first one.
  final String? initialTool;

  @override
  State<ToolBenchPage> createState() => _ToolBenchPageState();
}

class _ToolBenchPageState extends State<ToolBenchPage> {
  late final ToolRegistry _registry = widget._registry ?? ToolRegistry();
  static const _encoder = JsonEncoder.withIndent('  ');

  late AgentTool _selected =
      _registry.tool(widget.initialTool ?? '') ?? _registry.tools.first;
  final _argsController = TextEditingController();

  bool _isRunning = false;
  String? _output;
  Duration? _elapsed;
  bool _failed = false;

  @override
  void dispose() {
    _argsController.dispose();
    super.dispose();
  }

  Future<void> _run() async {
    Map<String, Object?>? args;
    final text = _argsController.text.trim();
    if (text.isNotEmpty) {
      try {
        final decoded = jsonDecode(text);
        if (decoded is! Map) {
          throw const FormatException('Arguments must be a JSON object.');
        }
        args = decoded.map((key, value) => MapEntry(key.toString(), value));
      } on FormatException catch (error) {
        setState(() {
          _failed = true;
          _elapsed = null;
          _output = 'Arguments are not valid JSON.\n\n${error.message}';
        });
        return;
      }
    }

    setState(() {
      _isRunning = true;
      _output = null;
      _elapsed = null;
    });

    final stopwatch = Stopwatch()..start();
    final result = await _registry.invoke(_selected.name, args);
    stopwatch.stop();
    if (!mounted) return;

    setState(() {
      _isRunning = false;
      _failed = !result.ok;
      _elapsed = stopwatch.elapsed;
      _output = _encoder.convert(result.toJson());
    });
  }

  void _showSchema() {
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(_selected.name),
        content: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(_selected.description),
              const SizedBox(height: 16),
              SelectableText(
                _encoder.convert(_selected.schema),
                style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final required =
        (_selected.schema['required'] as List?)?.cast<String>() ?? const [];

    return Scaffold(
      appBar: AppBar(
        title: const Text('Tool bench'),
        actions: [
          IconButton(
            tooltip: 'Schema',
            icon: const Icon(Icons.data_object_rounded),
            onPressed: _showSchema,
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
        children: [
          Text(
            '${_registry.tools.length} tools. Pick one, give it JSON '
            'arguments and see exactly what the model would see.',
            style: theme.textTheme.bodySmall,
          ),
          const SizedBox(height: 16),
          DropdownButtonFormField<String>(
            initialValue: _selected.name,
            isExpanded: true,
            decoration: const InputDecoration(
              labelText: 'Tool',
              border: OutlineInputBorder(),
            ),
            items: [
              for (final kind in ToolKind.values)
                ..._registry
                    .ofKind(kind)
                    .map(
                      (tool) => DropdownMenuItem(
                        value: tool.name,
                        child: Text(
                          '${_kindMark(tool.kind)}  ${tool.name}',
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ),
            ],
            onChanged: _isRunning
                ? null
                : (name) {
                    final tool = _registry.tool(name ?? '');
                    if (tool == null) return;
                    setState(() {
                      _selected = tool;
                      _output = null;
                      _elapsed = null;
                      _failed = false;
                    });
                  },
          ),
          const SizedBox(height: 8),
          Text(_selected.description, style: theme.textTheme.bodySmall),
          if (required.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              'Required: ${required.join(', ')}',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.primary,
              ),
            ),
          ],
          const SizedBox(height: 16),
          TextField(
            controller: _argsController,
            minLines: 3,
            maxLines: 10,
            keyboardType: TextInputType.multiline,
            style: const TextStyle(fontFamily: 'monospace', fontSize: 13),
            decoration: const InputDecoration(
              labelText: 'Arguments (JSON)',
              hintText: '{"from": "2026-01-01", "to": "2026-01-31"}',
              border: OutlineInputBorder(),
              alignLabelWithHint: true,
            ),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              FilledButton.icon(
                onPressed: _isRunning ? null : _run,
                icon: _isRunning
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.play_arrow_rounded),
                label: Text(_isRunning ? 'Running' : 'Run'),
              ),
              const SizedBox(width: 8),
              TextButton(
                onPressed: _isRunning
                    ? null
                    : () => setState(_argsController.clear),
                child: const Text('Clear args'),
              ),
              const Spacer(),
              if (_elapsed != null)
                Text(
                  '${_elapsed!.inMilliseconds} ms',
                  style: theme.textTheme.bodySmall,
                ),
            ],
          ),
          if (_output != null) ...[
            const SizedBox(height: 16),
            Row(
              children: [
                Icon(
                  _failed
                      ? Icons.error_outline_rounded
                      : Icons.check_circle_outline_rounded,
                  size: 18,
                  color: _failed
                      ? theme.colorScheme.error
                      : theme.colorScheme.primary,
                ),
                const SizedBox(width: 8),
                Text(
                  _failed ? 'Failed' : 'OK',
                  style: theme.textTheme.labelLarge,
                ),
                const Spacer(),
                IconButton(
                  tooltip: 'Copy',
                  icon: const Icon(Icons.copy_rounded, size: 18),
                  onPressed: () {
                    Clipboard.setData(ClipboardData(text: _output!));
                    TopNotice.show(
                      context,
                      message: 'Result copied',
                      icon: Icons.copy_rounded,
                      tone: TopNoticeTone.success,
                    );
                  },
                ),
              ],
            ),
            const SizedBox(height: 8),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: theme.colorScheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(8),
              ),
              child: SelectableText(
                _output!,
                style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
              ),
            ),
          ],
        ],
      ),
    );
  }

  static String _kindMark(ToolKind kind) => switch (kind) {
    ToolKind.read => 'R',
    ToolKind.write => 'W',
    ToolKind.calculation => 'C',
  };
}
