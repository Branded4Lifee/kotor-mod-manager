import 'package:flutter/material.dart';

import 'mods/sync_plan.dart';
import 'ui/theme.dart';
import 'ui/widgets.dart';

/// Every file that more than one enabled mod provides, and which mod wins.
class ConflictsPage extends StatelessWidget {
  const ConflictsPage({super.key, required this.plan});

  final SyncPlan plan;

  @override
  Widget build(BuildContext context) {
    final names = plan.conflicts.keys.toList()..sort();
    final small = Theme.of(context).textTheme.bodySmall;
    return Scaffold(
      appBar: AppBar(title: const Text('Conflicts')),
      body: names.isEmpty
          ? const EmptyState(
              icon: Icons.check_circle_outline,
              title: 'No conflicts',
              text: 'No two mods that are on share a file.',
            )
          : ListView(
              padding: const EdgeInsets.all(12),
              children: [
                const Notice('The mod lower in your list wins. To change the winner, drag it lower on the main screen.'),
                const SizedBox(height: 4),
                Card(
                  child: Column(
                    children: [
                      for (final name in names)
                        ListTile(
                          dense: true,
                          leading: const Icon(Icons.call_split, size: 18, color: AppColors.gold),
                          title: Text(name),
                          subtitle: Text(
                            '${plan.conflicts[name]!.last.name} wins over '
                            '${plan.conflicts[name]!.reversed.skip(1).map((m) => m.name).join(', ')}',
                            style: small,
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
