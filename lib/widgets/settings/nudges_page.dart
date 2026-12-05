/// Which summaries the app may send, and what each one would say.
///
/// Every switch starts off. An app that begins sending notifications
/// because it was updated has taken something nobody offered it, so the
/// absence of a setting means no.
///
/// Each row can also be fired on the spot, with the real composed text.
/// A notification you cannot see without waiting until 8am is a
/// notification nobody will check, and the wording is worth reading before
/// agreeing to it.
library;

import 'package:flutter/material.dart';

import 'package:expense_tracker/services/nudges/nudge.dart';
import 'package:expense_tracker/services/nudges/nudge_service.dart';

class NudgesPage extends StatefulWidget {
  const NudgesPage({super.key, NudgeService? service}) : _service = service;

  final NudgeService? _service;

  @override
  State<NudgesPage> createState() => _NudgesPageState();
}

class _NudgesPageState extends State<NudgesPage> {
  late final NudgeService _service = widget._service ?? NudgeService();

  Set<NudgeKind> _on = const {};
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final on = await _service.settings.enabled();
    if (!mounted) return;
    setState(() {
      _on = on;
      _loading = false;
    });
  }

  Future<void> _toggle(NudgeKind kind, bool value) async {
    await _service.settings.setOn(kind, value);
    final on = {..._on};
    value ? on.add(kind) : on.remove(kind);
    if (!mounted) return;
    setState(() => _on = on);

    // Re-planning after every change is cheap and means the schedule can
    // never be left describing switches that have moved.
    await _service.sync();
  }

  Future<void> _fire(NudgeKind kind) async {
    final nudge = await _service.fireNow(kind);
    if (!mounted) return;

    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(
        SnackBar(
          content: Text(
            nudge == null
                ? 'Nothing to say for ${kind.label.toLowerCase()} right now.'
                : '${nudge.title} — ${nudge.body}',
          ),
        ),
      );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Scaffold(
      appBar: AppBar(title: const Text('Summaries')),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
                  child: Text(
                    'All of these are off until you turn them on. They are '
                    'worked out on this phone from your own figures — '
                    'nothing is sent anywhere to write them.',
                    style: theme.textTheme.bodySmall,
                  ),
                ),
                for (final kind in NudgeKind.values) ...[
                  SwitchListTile(
                    value: _on.contains(kind),
                    onChanged: (value) => _toggle(kind, value),
                    title: Text(kind.label),
                    subtitle: Text(kind.describedAs),
                    isThreeLine: true,
                    secondary: IconButton(
                      tooltip: 'Send now',
                      icon: const Icon(Icons.send_outlined),
                      onPressed: () => _fire(kind),
                    ),
                  ),
                  const Divider(height: 1),
                ],
              ],
            ),
    );
  }
}
