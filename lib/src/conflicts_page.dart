import 'package:flutter/material.dart';

import 'mods/sync_plan.dart';

/// Every file that more than one enabled mod provides, and which mod wins.
class ConflictsPage extends StatelessWidget {
  const ConflictsPage({super.key, required this.plan});

  final SyncPlan plan;

  @override
  Widget build(BuildContext context) {
    final names = plan.conflicts.keys.toList()..sort();
    final small = Theme.of(context).textTheme.bodySmall;
    return Scaffold(
      appBar: AppBar(title: Text('Conflicts (${names.length})')),
      body: names.isEmpty
          ? const Center(child: Text('No two enabled mods share a file.'))
          : ListView(
              padding: const EdgeInsets.all(12),
              children: [
                Text(
                  'The mod lower in your list wins. To change the winner, drag it lower on the main screen.',
                  style: small,
                ),
                const SizedBox(height: 8),
                for (final name in names)
                  ListTile(
                    dense: true,
                    title: Text(name),
                    subtitle: Text(
                      '${plan.conflicts[name]!.last.name} wins over '
                      '${plan.conflicts[name]!.reversed.skip(1).map((m) => m.name).join(', ')}',
                    ),
                  ),
              ],
            ),
    );
  }
}
