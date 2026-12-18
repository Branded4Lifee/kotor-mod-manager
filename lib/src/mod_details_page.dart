import 'package:flutter/material.dart';

import 'games.dart';
import 'mods/layout.dart';
import 'mods/mod.dart';
import 'mods/sync_plan.dart';

/// Shows what's in a mod and lets the user pick which folders to install
/// when the mod has options.
class ModDetailsPage extends StatefulWidget {
  const ModDetailsPage({
    super.key,
    required this.mod,
    required this.installed,
    required this.plan,
    required this.onChanged,
  });

  final Mod mod;
  final Map<String, InstalledFile> installed;

  /// The current plan, read again after each change.
  final SyncPlan? Function() plan;
  final Future<void> Function() onChanged;

  @override
  State<ModDetailsPage> createState() => _ModDetailsPageState();
}

class _ModDetailsPageState extends State<ModDetailsPage> {
  Mod get mod => widget.mod;

  Future<void> _setRoot(String root, bool on) async {
    final layout = mod.layout;
    final selected = {...mod.roots};
    on ? selected.add(root) : selected.remove(root);
    setState(() {
      mod.roots = [for (final r in layout.roots) if (selected.contains(r)) r];
      if (mod.roots.isEmpty) mod.enabled = false;
    });
    await widget.onChanged();
  }

  Future<void> _rename() async {
    final controller = TextEditingController(text: mod.name);
    final name = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Rename'),
        content: TextField(controller: controller, autofocus: true),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(context, controller.text.trim()), child: const Text('Save')),
        ],
      ),
    );
    controller.dispose();
    if (name == null || name.isEmpty) return;
    setState(() => mod.name = name);
    await widget.onChanged();
  }

  @override
  Widget build(BuildContext context) {
    final layout = mod.layout;
    final files = mod.installFiles.entries.toList()..sort((a, b) => a.key.compareTo(b.key));
    final installedHere = widget.installed.values.where((f) => f.modId == mod.id).length;
    final small = Theme.of(context).textTheme.bodySmall;
    final plan = widget.plan();
    final lost = mod.enabled ? plan?.lostBy(mod) ?? const {} : const <String, Mod>{};
    final won = mod.enabled ? plan?.wonBy(mod) ?? const {} : const <String, List<Mod>>{};
    return Scaffold(
      appBar: AppBar(
        title: Text(mod.name, overflow: TextOverflow.ellipsis),
        actions: [IconButton(onPressed: _rename, icon: const Icon(Icons.edit), tooltip: 'Rename')],
      ),
      body: ListView(
        padding: const EdgeInsets.all(12),
        children: [
          Text('From ${mod.source.isEmpty ? 'an archive' : mod.source}', style: small),
          const SizedBox(height: 8),
          Text(switch (layout.kind) {
            ModKind.loose => 'Loose-file mod. Its files are copied into the game\'s override folder.',
            ModKind.patcher => 'This mod uses an installer (TSLPatcher/HoloPatcher). Installer support comes in a '
                'later stage, so it can\'t be installed yet.',
            ModKind.unsupported => 'This archive has no files that the game loads from the override folder.',
          }),
          if (layout.kind == ModKind.loose && layout.hasPatcher)
            const Padding(
              padding: EdgeInsets.only(top: 6),
              child: Text('It also has an installer. Only the loose files are used for now.'),
            ),
          if (installedHere > 0)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text('$installedHere of its files are in the game now.'),
            ),
          if (layout.roots.length > 1) ...[
            const SizedBox(height: 16),
            Text('Folders to install', style: Theme.of(context).textTheme.titleMedium),
            if (layout.needsChoice)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  'Some folders have files with the same names, so they\'re probably options. '
                  'Check the mod\'s readme and pick the ones you want. If two picked folders share a file, '
                  'the lower folder wins.',
                  style: small,
                ),
              ),
            for (final root in layout.roots)
              CheckboxListTile(
                value: mod.roots.contains(root),
                onChanged: (v) => _setRoot(root, v ?? false),
                title: Text(root.isEmpty ? '(top level)' : root),
                subtitle: Text('${mod.layout.installFilesFrom(mod.files, [root]).length} files'
                    '${layout.collisions.values.any((d) => d.contains(root)) ? ' · overlaps another folder' : ''}'),
              ),
          ],
          if (lost.isNotEmpty || won.isNotEmpty) ...[
            const SizedBox(height: 16),
            Text('Conflicts', style: Theme.of(context).textTheme.titleMedium),
            for (final e in lost.entries)
              ListTile(
                dense: true,
                leading: const Icon(Icons.arrow_downward, size: 18),
                title: Text(e.key),
                subtitle: Text('Replaced by ${e.value.name}, which is lower in the list'),
              ),
            for (final e in won.entries)
              ListTile(
                dense: true,
                leading: const Icon(Icons.arrow_upward, size: 18),
                title: Text(e.key),
                subtitle: Text('Replaces ${e.value.map((m) => m.name).join(', ')}'),
              ),
          ],
          const SizedBox(height: 16),
          Text('Files it installs (${files.length})', style: Theme.of(context).textTheme.titleMedium),
          for (final e in files)
            ListTile(
              dense: true,
              title: Text(e.key),
              subtitle: Text('${formatBytes(e.value.size)} · ${e.value.path}'),
            ),
          if (layout.skipped.isNotEmpty) ...[
            const SizedBox(height: 16),
            Text('Not installed (${layout.skipped.length})', style: Theme.of(context).textTheme.titleMedium),
            for (final path in layout.skipped.take(100))
              ListTile(
                dense: true,
                title: Text(baseOf(path)),
                subtitle: Text(skippedReasons[extOf(path)] ?? ''),
              ),
          ],
        ],
      ),
    );
  }
}
