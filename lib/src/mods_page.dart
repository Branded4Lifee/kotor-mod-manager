import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'access_test_page.dart';
import 'games.dart';
import 'mod_details_page.dart';
import 'base_files_page.dart';
import 'folder_test_page.dart';
import 'conflicts_page.dart';
import 'mods/game_tools.dart';
import 'mods/installer.dart';
import 'patcher/patch_runner.dart';
import 'mods/layout.dart';
import 'mods/mod.dart';
import 'mods/mod_store.dart';
import 'mods/sync_plan.dart';
import 'profiles_page.dart';
import 'save_backups_page.dart';
import 'shizuku_bridge.dart';

/// Main screen: the mod list in load order, and the button that makes the
/// game's override folder match it.
class ModsPage extends StatefulWidget {
  const ModsPage({super.key});

  @override
  State<ModsPage> createState() => _ModsPageState();
}

class _ModsPageState extends State<ModsPage> with WidgetsBindingObserver {
  final _bridge = ShizukuBridge();
  final _game = kotorGames.firstWhere((g) => g.id == 'k1');

  ModStore? _store;
  ShizukuStatus? _status;
  String? _package;
  String? _gameVersion;
  Map<String, InstalledFile> _installed = const {};
  SyncPlan? _plan;

  bool _busy = false;
  String? _progressText;
  double? _progress;
  ApplyResult? _lastResult;
  String? _error;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _load();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _refreshStatus();
  }

  Future<void> _load() async {
    try {
      final store = ModStore(await _bridge.appDir());
      await store.load();
      _store = store;
      await _refreshStatus();
      await _replan();
    } catch (e) {
      if (mounted) setState(() => _error = 'Could not load the mod list: $e');
    }
  }

  Future<void> _refreshStatus() async {
    try {
      final status = await _bridge.status();
      final versions = await _bridge.packages(_game.packages);
      final package = _game.packages.where((p) => versions[p] != null).firstOrNull;
      if (!mounted) return;
      setState(() {
        _status = status;
        _package = package;
        _gameVersion = package == null ? null : versions[package];
      });
    } on PlatformException catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
  }

  Future<void> _replan() async {
    final store = _store;
    if (store == null) return;
    final installed = await store.installed(_game.id);
    final patched = await PatchRunner(store, _game.id).lastOutputs(store.mods);
    if (!mounted) return;
    setState(() {
      _installed = installed;
      _plan = SyncPlan.build(store.mods, installed, patched: patched);
    });
  }

  Future<void> _run(String label, Future<void> Function(ModStore store) action) async {
    final store = _store;
    if (store == null || _busy) return;
    setState(() {
      _busy = true;
      _progressText = label;
      _progress = null;
    });
    try {
      await action(store);
    } on PlatformException catch (e) {
      _snack(e.message ?? e.code);
    } on FsException catch (e) {
      _snack(e.message);
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _progressText = null;
          _progress = null;
        });
      }
      await _replan();
    }
  }

  Future<void> _import() => _run('Importing…', (store) async {
        final archive = await _bridge.importArchive();
        if (archive == null) return;
        final mod = Mod(
          id: archive.id,
          name: archive.name,
          source: archive.source,
          addedAt: DateTime.now().millisecondsSinceEpoch,
          files: [for (final f in archive.files) ModFile.fromJson(f)],
        );
        mod.enabled = mod.installable;
        await store.add(mod);
        _snack(switch (mod.layout.kind) {
          ModKind.loose when mod.roots.isEmpty => '${mod.name} has options. Open it to choose.',
          ModKind.loose => 'Added ${mod.name}. Switch it on, then tap Apply to game to install it.',
          ModKind.patcher => 'Added ${mod.name}. Switch it on, then tap Apply to game to run its installer.',
          ModKind.unsupported => '${mod.name} has no files the game loads.',
        });
      });

  Future<bool> _ensureShizuku() async {
    var status = await _bridge.status();
    if (!status.running) {
      _snack('Shizuku isn\'t running. Start it in the Shizuku app first.');
      return false;
    }
    if (!status.granted && !await _bridge.requestPermission()) {
      _snack('This app needs Shizuku permission to reach the game folder.');
      return false;
    }
    await _bridge.bind();
    status = await _bridge.status();
    if (mounted) setState(() => _status = status);
    return true;
  }

  Future<void> _apply() => _run('Applying…', (store) async {
        final package = _package;
        if (package == null) {
          _snack('${_game.title} isn\'t installed.');
          return;
        }
        if (!await _ensureShizuku()) return;
        final result = await Installer(_bridge, store).apply(
          game: _game,
          package: package,
          onProgress: (done, total, message) {
            if (!mounted) return;
            setState(() {
              _progressText = message;
              _progress = total == 0 ? null : done / total;
            });
          },
        );
        if (mounted) setState(() => _lastResult = result);
      });

  Future<void> _uninstallAll() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Remove all mods from the game?'),
        content: const Text(
          'This turns every mod off and removes their files from the override folder. '
          'Files that were there before are put back. Your mod list stays.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Remove')),
        ],
      ),
    );
    if (ok != true) return;
    for (final m in _store?.mods ?? const <Mod>[]) {
      m.enabled = false;
    }
    await _store?.save();
    await _apply();
  }

  Future<void> _toggle(Mod mod, bool on) async {
    mod.enabled = on;
    await _store?.save();
    await _replan();
  }

  Future<void> _move(Mod mod, int offset) async {
    await _store?.move(mod, offset);
    await _replan();
  }

  Future<void> _remove(Mod mod) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Delete ${mod.name}?'),
        content: const Text(
          'This deletes the mod from the app. If it\'s installed, tap Apply afterwards to take its files '
          'out of the game.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Delete')),
        ],
      ),
    );
    if (ok != true) return;
    await _run('Deleting…', (store) => store.remove(mod));
  }

  Future<void> _openDetails(Mod mod) async {
    await Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => ModDetailsPage(
        mod: mod,
        runner: _store == null ? null : PatchRunner(_store!, _game.id),
        installed: _installed,
        plan: () => _plan,
        onChanged: () async {
          await _store?.save();
          await _replan();
        },
      ),
    ));
    await _replan();
  }

  Future<void> _reorder(int oldIndex, int newIndex) async {
    await _store?.reorder(oldIndex, newIndex);
    await _replan();
  }

  /// Checks that Shizuku and the game are ready and returns the tools.
  Future<GameTools?> _tools() async {
    final store = _store;
    final package = _package;
    if (store == null) return null;
    if (package == null) {
      _snack('${_game.title} isn\'t installed.');
      return null;
    }
    if (!await _ensureShizuku()) return null;
    return GameTools(_bridge, store, _game, package);
  }

  Future<void> _check() => _run('Checking the override folder…', (store) async {
        final tools = await _tools();
        if (tools == null) return;
        final r = await tools.check();
        if (!mounted) return;
        await showDialog<void>(
          context: context,
          builder: (context) => AlertDialog(
            title: const Text('Installed files'),
            content: SingleChildScrollView(
              child: Text([
                '${r.ok} files are as the app left them.',
                if (r.missing.isNotEmpty)
                  '${r.missing.length} are missing, maybe after a game update. Tap Apply to put them back: '
                      '${r.missing.take(10).join(', ')}${r.missing.length > 10 ? '…' : ''}',
                if (r.changed.isNotEmpty)
                  '${r.changed.length} were changed outside the app and are left alone: '
                      '${r.changed.take(10).join(', ')}${r.changed.length > 10 ? '…' : ''}',
                if (r.other > 0) '${r.other} other files in override weren\'t put there by the app.',
              ].join('\n\n')),
            ),
            actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('OK'))],
          ),
        );
      });

  void _openPage(Widget page) {
    Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => page)).then((_) async {
      await _refreshStatus();
      await _replan();
    });
  }

  void _snack(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  @override
  Widget build(BuildContext context) {
    final mods = _store?.mods ?? const <Mod>[];
    final plan = _plan;
    final store = _store;
    return Scaffold(
      appBar: AppBar(
        title: const Text('KOTOR Mod Manager'),
        actions: [
          PopupMenuButton<String>(
            enabled: !_busy && store != null,
            onSelected: (v) {
              switch (v) {
                case 'profiles':
                  _openPage(ProfilesPage(store: store!));
                case 'conflicts':
                  if (plan != null) _openPage(ConflictsPage(plan: plan));
                case 'check':
                  _check();
                case 'saves':
                  _openPage(SaveBackupsPage(store: store!, game: _game, tools: _tools));
                case 'base':
                  _openPage(BaseFilesPage(store: store!, game: _game, tools: _tools));
                case 'folders':
                  _openPage(FolderTestPage(store: store!, game: _game, tools: _tools));
                case 'test':
                  _openPage(const AccessTestPage());
                case 'removeAll':
                  _uninstallAll();
              }
            },
            itemBuilder: (_) => [
              const PopupMenuItem(value: 'profiles', child: Text('Profiles')),
              if (plan != null && plan.conflicts.isNotEmpty)
                const PopupMenuItem(value: 'conflicts', child: Text('Conflicts')),
              const PopupMenuItem(value: 'saves', child: Text('Save backups')),
              const PopupMenuItem(value: 'base', child: Text('Base game files')),
              const PopupMenuItem(value: 'folders', child: Text('Game folder test')),
              if (_installed.isNotEmpty)
                const PopupMenuItem(value: 'check', child: Text('Check installed files')),
              if (_installed.isNotEmpty)
                const PopupMenuItem(value: 'removeAll', child: Text('Remove all mods from the game')),
              const PopupMenuItem(value: 'test', child: Text('Access test')),
            ],
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _busy || store == null ? null : _import,
        icon: const Icon(Icons.add),
        label: const Text('Import mod'),
      ),
      body: CustomScrollView(
        slivers: [
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(12, 12, 12, 0),
            sliver: SliverList(
              delegate: SliverChildListDelegate([
                if (_error != null) _Notice(text: _error!, color: Colors.red),
                _GameCard(
                  game: _game,
                  version: _gameVersion,
                  status: _status,
                  onOpenTest: () => _openPage(const AccessTestPage()),
                ),
                if (_busy)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        LinearProgressIndicator(value: _progress),
                        if (_progressText != null)
                          Padding(padding: const EdgeInsets.only(top: 6), child: Text(_progressText!)),
                      ],
                    ),
                  )
                else if (plan != null)
                  _PlanCard(
                    plan: plan,
                    installedCount: _installed.length,
                    installers: _store?.mods.where((m) => m.enabled && m.patcherDir != null).length ?? 0,
                    canApply: _package != null,
                    onApply: _apply,
                    onConflicts: () => _openPage(ConflictsPage(plan: plan)),
                  ),
                if (_lastResult != null && !_busy) _ResultCard(result: _lastResult!),
                const SizedBox(height: 8),
                if (mods.isEmpty)
                  const Padding(
                    padding: EdgeInsets.all(24),
                    child: Text(
                      'No mods yet. Tap Import mod and pick a .zip, .7z or .rar you downloaded.',
                      textAlign: TextAlign.center,
                    ),
                  )
                else
                  Padding(
                    padding: const EdgeInsets.all(4),
                    child: Text(
                      'Load order: drag the handles to reorder. When two mods have the same file, '
                      'the one lower in the list wins.',
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ),
              ]),
            ),
          ),
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 96),
            sliver: SliverReorderableList(
              itemCount: mods.length,
              onReorderItem: (from, to) {
                if (!_busy) _reorder(from, to);
              },
              itemBuilder: (context, i) => _ModTile(
                key: ValueKey(mods[i].id),
                index: i,
                mod: mods[i],
                busy: _busy,
                first: i == 0,
                last: i == mods.length - 1,
                lost: plan?.lostBy(mods[i]).length ?? 0,
                onToggle: (on) => _toggle(mods[i], on),
                onOpen: () => _openDetails(mods[i]),
                onUp: () => _move(mods[i], -1),
                onDown: () => _move(mods[i], 1),
                onDelete: () => _remove(mods[i]),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _Notice extends StatelessWidget {
  const _Notice({required this.text, required this.color});

  final String text;
  final Color color;

  @override
  Widget build(BuildContext context) => Card(
        color: color.withValues(alpha: 0.15),
        child: Padding(padding: const EdgeInsets.all(12), child: Text(text)),
      );
}

class _GameCard extends StatelessWidget {
  const _GameCard({required this.game, required this.version, required this.status, required this.onOpenTest});

  final KotorGame game;
  final String? version;
  final ShizukuStatus? status;
  final VoidCallback onOpenTest;

  @override
  Widget build(BuildContext context) {
    final s = status;
    final shizukuOk = s != null && s.running && s.granted;
    final lines = <String>[
      version == null ? '${game.title} isn\'t installed' : '${game.title} $version',
      if (s == null)
        'Checking Shizuku…'
      else if (!s.shizukuInstalled)
        'Shizuku isn\'t installed'
      else if (!s.running)
        'Shizuku isn\'t running'
      else if (!s.granted)
        'Shizuku is running; permission is asked when you apply'
      else
        'Shizuku is ready',
      'KOTOR 2 support comes in a later stage.',
    ];
    return Card(
      child: ListTile(
        leading: Icon(shizukuOk && version != null ? Icons.check_circle : Icons.info_outline),
        title: Text(lines.first),
        subtitle: Text(lines.skip(1).join('\n')),
        isThreeLine: true,
        trailing: s != null && (!s.running || !s.shizukuInstalled)
            ? TextButton(onPressed: onOpenTest, child: const Text('Set up'))
            : null,
      ),
    );
  }
}

class _PlanCard extends StatelessWidget {
  const _PlanCard({
    required this.plan,
    required this.installedCount,
    required this.installers,
    required this.canApply,
    required this.onApply,
    required this.onConflicts,
  });

  final SyncPlan plan;
  final int installedCount;

  /// Switched-on installer mods. They run on every apply, so Apply stays
  /// available even when no loose files have changed.
  final int installers;
  final bool canApply;
  final VoidCallback onApply;
  final VoidCallback onConflicts;

  @override
  Widget build(BuildContext context) {
    final text = [
      if (plan.isEmpty && installers == 0)
        installedCount == 0 ? 'Nothing is installed in the game.' : 'The game is up to date: $installedCount files installed.',
      if (plan.copies.isNotEmpty) '${plan.copies.length} files to copy into the game',
      if (plan.deletes.isNotEmpty) '${plan.deletes.length} files to remove from the game',
      if (installers > 0) '$installers installer ${installers == 1 ? 'mod runs' : 'mods run'} when you apply',
    ].join('\n');
    final showApply = !plan.isEmpty || installers > 0;
    final conflicts = plan.conflicts.length;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(text),
            if (conflicts > 0)
              TextButton.icon(
                onPressed: onConflicts,
                icon: const Icon(Icons.call_split, size: 18),
                label: Text('$conflicts files are in more than one mod'),
              ),
            if (showApply)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: FilledButton.icon(
                  onPressed: canApply ? onApply : null,
                  icon: const Icon(Icons.sync),
                  label: const Text('Apply to game'),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _ResultCard extends StatelessWidget {
  const _ResultCard({required this.result});

  final ApplyResult result;

  @override
  Widget build(BuildContext context) {
    final summary = [
      'Copied ${result.copied}',
      'removed ${result.removed}',
      if (result.restored > 0) 'put back ${result.restored} original files',
    ].join(', ');
    return Card(
      child: ExpansionTile(
        leading: Icon(result.ok ? Icons.done_all : Icons.warning_amber),
        title: Text(result.ok ? 'Applied' : 'Applied with ${result.problems.length} problems'),
        subtitle: Text(summary),
        children: [
          for (final p in result.problems)
            ListTile(dense: true, title: SelectableText(p)),
        ],
      ),
    );
  }
}

class _ModTile extends StatelessWidget {
  const _ModTile({
    super.key,
    required this.index,
    required this.lost,
    required this.mod,
    required this.busy,
    required this.first,
    required this.last,
    required this.onToggle,
    required this.onOpen,
    required this.onUp,
    required this.onDown,
    required this.onDelete,
  });

  final int index;

  /// How many of this mod's files a later mod replaces.
  final int lost;
  final Mod mod;
  final bool busy;
  final bool first;
  final bool last;
  final ValueChanged<bool> onToggle;
  final VoidCallback onOpen;
  final VoidCallback onUp;
  final VoidCallback onDown;
  final VoidCallback onDelete;

  String get _subtitle {
    final layout = mod.layout;
    return switch (layout.kind) {
      ModKind.loose when mod.roots.isEmpty => 'Has options: tap to choose',
      ModKind.loose => [
          '${mod.installFiles.length} files',
          if (mod.enabled && lost > 0) '$lost replaced by mods below',
          if (layout.hasPatcher) 'plus an installer',
        ].join(' · '),
      ModKind.patcher => 'Installer mod: runs on Apply',
      ModKind.unsupported => 'Nothing to install',
    };
  }

  @override
  Widget build(BuildContext context) {
    return Card(
      child: ListTile(
        onTap: busy ? null : onOpen,
        leading: Switch(
          value: mod.enabled && mod.installable,
          onChanged: busy || !mod.installable ? null : onToggle,
        ),
        title: Text(mod.name, maxLines: 2, overflow: TextOverflow.ellipsis),
        subtitle: Text(_subtitle),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            PopupMenuButton<String>(
          enabled: !busy,
          onSelected: (v) => switch (v) {
            'up' => onUp(),
            'down' => onDown(),
            'details' => onOpen(),
            _ => onDelete(),
          },
          itemBuilder: (_) => [
            if (!first) const PopupMenuItem(value: 'up', child: Text('Move up')),
            if (!last) const PopupMenuItem(value: 'down', child: Text('Move down')),
            const PopupMenuItem(value: 'details', child: Text('Details')),
            const PopupMenuItem(value: 'delete', child: Text('Delete')),
          ],
            ),
            if (!busy)
              ReorderableDragStartListener(
                index: index,
                child: const Padding(padding: EdgeInsets.all(8), child: Icon(Icons.drag_handle)),
              ),
          ],
        ),
      ),
    );
  }
}
