import 'package:flutter/material.dart';

import 'games.dart';
import 'mods/android_convert.dart';
import 'mods/layout.dart';
import 'mods/mod.dart';
import 'mods/sync_plan.dart';
import 'patcher/namespaces.dart';
import 'patcher/installer_summary.dart';
import 'patcher/patch_runner.dart';
import 'patcher/patcher.dart';
import 'ui/theme.dart';
import 'ui/widgets.dart';

/// Shows what's in a mod and lets the user pick which folders to install
/// when the mod has options.
class ModDetailsPage extends StatefulWidget {
  const ModDetailsPage({
    super.key,
    required this.mod,
    this.runner,
    required this.installed,
    required this.plan,
    required this.onChanged,
  });

  final Mod mod;

  /// Reads the mod's install options and its last installer log.
  final PatchRunner? runner;
  final Map<String, InstalledFile> installed;

  /// The current plan, read again after each change.
  final SyncPlan? Function() plan;
  final Future<void> Function() onChanged;

  @override
  State<ModDetailsPage> createState() => _ModDetailsPageState();
}

class _ModDetailsPageState extends State<ModDetailsPage> {
  Mod get mod => widget.mod;

  List<PatchOption> _options = const [];
  SavedPatchLog? _log;
  InstallerSummary? _summary;

  @override
  void initState() {
    super.initState();
    _loadPatcher();
  }

  Future<void> _loadPatcher() async {
    final runner = widget.runner;
    if (runner == null || mod.patcherDir == null) return;
    final options = await runner.options(mod);
    final log = await runner.savedLog(mod);
    final summary = await runner.summary(mod);
    if (mounted) {
      setState(() {
        _options = options;
        _log = log;
        _summary = summary;
      });
    }
  }

  Future<void> _setOption(String? id) async {
    if (id == null) return;
    setState(() => mod.patchOption = id);
    await widget.onChanged();
    final summary = await widget.runner?.summary(mod);
    if (mounted) setState(() => _summary = summary);
  }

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
    final (IconData kindIcon, String kindName, String kindText) = switch (layout.kind) {
      ModKind.loose => (
          Icons.folder_zip_outlined,
          'Loose-file mod',
          'Its files are copied into the game\'s override folder, and into its modules, movies and lips folders '
              'when it has files for those. Music, sound and voice go into the game\'s patch OBB, with the '
              'original kept in the app.'
        ),
      ModKind.patcher => (
          Icons.auto_fix_high_outlined,
          'Installer mod',
          'It has an installer (a changes.ini). The app runs it on Apply, starting from the game\'s base files, '
              'and copies what it makes into override.'
        ),
      ModKind.unsupported => (Icons.block_outlined, 'Nothing to install', 'This archive has no files the game loads.'),
    };
    return Scaffold(
      appBar: AppBar(
        title: Text(mod.name, overflow: TextOverflow.ellipsis),
        actions: [IconButton(onPressed: _rename, icon: const Icon(Icons.edit_outlined), tooltip: 'Rename')],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(12, 4, 12, 24),
        children: [
          Panel(
            title: kindName,
            icon: kindIcon,
            children: [
              Text(kindText),
              if (layout.kind == ModKind.loose && layout.hasPatcher)
                const Padding(
                  padding: EdgeInsets.only(top: 6),
                  child: Text('It also has an installer, which runs on Apply after its loose files are copied.'),
                ),
              const SizedBox(height: 12),
              Wrap(spacing: 8, runSpacing: 8, children: [
                StatusPill(mod.enabled ? 'On' : 'Off', tone: mod.enabled ? Tone.good : Tone.info),
                if (files.isNotEmpty || layout.kind != ModKind.patcher) StatusPill('${files.length} files'),
                if (mod.patcherDir != null) const StatusPill('Runs its installer'),
                if (installedHere > 0) StatusPill('$installedHere in the game', tone: Tone.good),
              ]),
              const SizedBox(height: 8),
              Text('From ${mod.source.isEmpty ? 'an archive' : mod.source}', style: small),
            ],
          ),
          if (_options.isNotEmpty) ...[
            const SectionTitle('Install option'),
            Card(
              child: RadioGroup<String>(
                groupValue: _options.any((o) => o.id == mod.patchOption) ? mod.patchOption : _options.first.id,
                onChanged: _setOption,
                child: Column(
                  children: [
                    for (final o in _options)
                      RadioListTile<String>(
                        value: o.id,
                        title: Text(o.name),
                        subtitle: o.description.isEmpty ? null : Text(o.description),
                      ),
                  ],
                ),
              ),
            ),
          ],
          if (_summary case final sum? when !sum.isEmpty) ...[
            const SectionTitle('What its installer does'),
            Panel(children: [
              BulletList(sum.lines),
              const SizedBox(height: 8),
              Text('This runs when you tap Apply to game. The files it makes then show in the game\'s override '
                  'or modules folder.', style: small),
            ]),
          ],
          if (_log case final log?) ...[
            SectionTitle(log.failed ? 'Last install failed' : 'Last install · ${log.optionName}'),
            if (log.files.isNotEmpty)
              Notice('Made ${log.files.length} files: ${log.files.join(', ')}', tone: log.failed ? Tone.bad : Tone.good),
            for (final line in log.log)
              if (line.level != PatchLevel.info)
                Notice(line.text, tone: line.level == PatchLevel.error ? Tone.bad : Tone.warn),
            ReportPanel(
              title: 'Full installer log',
              text: log.log.map((l) => l.toString()).join('\n'),
              subject: '${mod.name} installer log',
              maxHeight: 280,
            ),
          ],
          if (plannedConversions(mod) case (textures: final t, scripts: final sc) when t + sc > 0) ...[
            const SectionTitle('Changes for the phone'),
            Notice(
              [
                if (t > 0) '$t PC texture${t == 1 ? '' : 's'} (.tpc) will go in as .tga, which the phone game reads.',
                if (sc > 0)
                  '$sc script${sc == 1 ? '' : 's'} (.nss) with no ready .ncs will be compiled. Include files are skipped.',
                'This happens on Apply; the mod\'s own files stay as they are.',
              ].join(' '),
            ),
          ],
          if (layout.roots.length > 1) ...[
            const SectionTitle('Folders to install'),
            if (layout.needsChoice)
              const Notice(
                'Some folders have files with the same names, so they\'re probably options. Check the mod\'s readme '
                'and pick the ones you want. If two picked folders share a file, the lower folder wins.',
                tone: Tone.warn,
              ),
            Card(
              child: Column(
                children: [
                  for (final root in layout.roots)
                    CheckboxListTile(
                      value: mod.roots.contains(root),
                      onChanged: (v) => _setRoot(root, v ?? false),
                      title: Text(root.isEmpty ? '(top level)' : root),
                      subtitle: Text('${mod.layout.installFilesFrom(mod.files, [root]).length} files'
                          '${layout.collisions.values.any((d) => d.contains(root)) ? ' · overlaps another folder' : ''}'),
                    ),
                ],
              ),
            ),
          ],
          if (lost.isNotEmpty || won.isNotEmpty) ...[
            const SectionTitle('Conflicts'),
            Card(
              child: Column(
                children: [
                  for (final e in lost.entries)
                    ListTile(
                      dense: true,
                      leading: const Icon(Icons.arrow_downward, size: 18, color: AppColors.warn),
                      title: Text(e.key),
                      subtitle: Text('Replaced by ${e.value.name}, which is lower in the list'),
                    ),
                  for (final e in won.entries)
                    ListTile(
                      dense: true,
                      leading: const Icon(Icons.arrow_upward, size: 18, color: AppColors.good),
                      title: Text(e.key),
                      subtitle: Text('Replaces ${e.value.map((m) => m.name).join(', ')}'),
                    ),
                ],
              ),
            ),
          ],
          if (files.isNotEmpty || layout.kind != ModKind.patcher) SectionTitle('Files it installs (${files.length})'),
          if (files.isNotEmpty || layout.kind != ModKind.patcher) Card(
            child: ExpansionTile(
              title: Text(files.isEmpty ? 'No files' : 'Show all ${files.length} files'),
              initiallyExpanded: files.length <= 8,
              children: [
                for (final e in files)
                  ListTile(
                    dense: true,
                    title: Text(e.key),
                    subtitle: Text('${formatBytes(e.value.size)} · ${e.value.path}', style: small),
                  ),
              ],
            ),
          ),
          if (layout.skipped.isNotEmpty) ...[
            SectionTitle(mod.patcherDir != null ? 'Extra files (${layout.skipped.length})' : 'Not installed (${layout.skipped.length})'),
            Card(
              child: ExpansionTile(
                title: Text(mod.patcherDir != null
                    ? 'Not copied. The installer brings what the game needs.'
                    : 'Files the game doesn\'t load'),
                children: [
                  for (final path in layout.skipped.take(100))
                    ListTile(
                      dense: true,
                      title: Text(baseOf(path)),
                      subtitle: Text(skippedReasons[extOf(path)] ?? '', style: small),
                    ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}
