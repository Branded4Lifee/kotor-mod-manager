import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'access_test_page.dart';
import 'access_setup_page.dart';
import 'games.dart';
import 'mod_details_page.dart';
import 'base_files_page.dart';
import 'folder_test_page.dart';
import 'conflicts_page.dart';
import 'mods/game_tools.dart';
import 'mods/installer.dart';
import 'patcher/patch_runner.dart';
import 'mods/android_convert.dart';
import 'mods/layout.dart';
import 'mods/mod.dart';
import 'mods/mod_store.dart';
import 'mods/obb_mods.dart';
import 'mods/sync_plan.dart';
import 'profiles_page.dart';
import 'save_backups_page.dart';
import 'nexus/downloads.dart';
import 'nexus/nexus.dart';
import 'nexus_page.dart';
import 'shizuku_bridge.dart';
import 'ui/theme.dart';
import 'ui/widgets.dart';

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
  NexusAccount? _nexus;
  StreamSubscription<(int, int)>? _progressSub;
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
    ShizukuBridge.listen(onIncoming: _takeIncoming);
    _progressSub = ShizukuBridge.downloadProgress.stream.listen((p) {
      if (!mounted || !_busy) return;
      final (done, total) = p;
      setState(() {
        _progress = total > 0 ? done / total : null;
        _progressText = total > 0
            ? 'Downloading… ${formatBytes(done)} of ${formatBytes(total)}'
            : 'Downloading… ${formatBytes(done)}';
      });
    });
    _load();
  }

  @override
  void dispose() {
    _progressSub?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _refreshStatus();
      _store?.reloadIfChanged().then((changed) {
        if (changed) _replan();
      });
    }
  }

  Future<void> _load() async {
    try {
      final store = ModStore(await _bridge.appDir());
      await store.load();
      _store = store;
      final nexus = NexusAccount(await _bridge.privateDir());
      await nexus.load();
      _nexus = nexus;
      await _refreshStatus();
      // Downloads that finished while the app was closed.
      final finished = await NexusDownloads.collectFinished(_bridge, store);
      if (finished.isNotEmpty) _snack('Downloaded while you were away: ${finished.join(', ')}');
      // Mods an older build lost from the list come back, switched off.
      final back = await store.recoverOrphans();
      if (back.isNotEmpty) _snack('Back in your list (switched off): ${back.join(', ')}');
      await _replan();
      await _takeIncoming();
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

  /// In the game, waiting for Apply, or nothing to say.
  ({String text, bool waiting})? _stateOf(Mod mod, SyncPlan? plan) {
    if (plan == null) return null;
    final inGame = _installed.values.any((f) => f.modId == mod.id);
    final on = mod.enabled && mod.installable;
    if (!on) return inGame ? (text: 'Switched off · still in the game until you Apply', waiting: true) : null;
    final pending = plan.copies.any((w) => w.mod.id == mod.id);
    if (mod.patcherDir != null && !inGame && !pending) return (text: 'Runs its installer on Apply', waiting: true);
    if (pending) return (text: inGame ? 'In the game · changes wait for Apply' : 'Not in the game yet · Apply to install', waiting: true);
    return inGame ? (text: 'In the game', waiting: false) : null;
  }

  Future<void> _replan() async {
    final store = _store;
    if (store == null) return;
    final installed = await store.installed(_game.id);
    final patched = await PatchRunner(store, _game.id).lastOutputs(store.mods);
    // Count the phone conversions the last Apply made, as Apply will.
    final converted = await AndroidConvert(store, _game.id).loadLast();
    for (final e in converted.files.entries) {
      patched[e.key] = [...?patched[e.key], ...e.value];
    }
    final dropped = {for (final e in converted.dropped.entries) e.key: {...e.value}};
    ObbMods.routeOverride(store, store.mods, patched, dropped, await ObbMods.savedOverrideNames(store, _game.id));
    if (!mounted) return;
    setState(() {
      _installed = installed;
      _plan = SyncPlan.build(store.mods, installed, patched: patched, dropped: dropped);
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
        await _added(store, modFromArchive(archive));
      });

  Future<void> _added(ModStore store, Mod mod, {Mod? replacing}) async {
    if (replacing != null) {
      mod.enabled = replacing.enabled && mod.installable;
      await store.replace(replacing, mod);
    } else {
      await store.add(mod);
    }
    _snack(switch (mod.layout.kind) {
      _ when replacing != null => 'Updated ${mod.name}. Tap Apply to game to install the new version.',
      ModKind.loose when mod.roots.isEmpty => '${mod.name} has options. Open it to choose.',
      ModKind.loose => 'Added ${mod.name}. Switch it on, then tap Apply to game to install it.',
      ModKind.patcher => 'Added ${mod.name}. Switch it on, then tap Apply to game to run its installer.',
      ModKind.unsupported => '${mod.name} has no files the game loads.',
    });
  }

  bool _takingIncoming = false;

  /// Handles a Nexus "Mod manager download" link, or an archive another
  /// app opened or shared with this one.
  Future<void> _takeIncoming() async {
    if (_store == null || _takingIncoming) return;
    _takingIncoming = true;
    try {
      // Wait for any running job; the link or file stays queued on the Android side.
      while (_busy) {
        await Future<void>.delayed(const Duration(milliseconds: 300));
        if (!mounted) return;
      }
      final incoming = await _bridge.takeIncoming();
      if (incoming == null || !mounted) return;
      if (incoming.uri != null) {
        await _run('Importing…', (store) async => _added(store, modFromArchive(await _bridge.importUri(incoming.uri!))));
      } else {
        await _nexusLink(incoming.url!);
      }
    } finally {
      _takingIncoming = false;
    }
  }

  Future<void> _nexusLink(String url) async {
    final link = NxmLink.parse(url);
    final nexus = _nexus;
    if (link == null) {
      _snack('That Nexus link isn\'t a mod file link.');
      return;
    }
    if (!link.isKotor1) {
      _snack('That link is for another game. This app installs KOTOR 1 mods.');
      return;
    }
    if (link.expiredAt(DateTime.now())) {
      _snack('That download link has expired. Tap Mod manager download on Nexus Mods again.');
      return;
    }
    if (nexus == null || !nexus.signedIn) {
      _snack('Sign in to Nexus Mods first, then tap Mod manager download again.');
      _openNexus();
      return;
    }
    NexusModInfo? info;
    NexusFileList? list;
    await _run('Looking up the mod on Nexus Mods…', (store) async {
      try {
        info = await nexus.client!.mod(link.modId);
        list = await nexus.client!.files(link.modId);
      } on NexusException catch (e) {
        _snack(e.message);
      }
    });
    final mod = info, files = list, store = _store;
    if (mod == null || files == null || store == null || !mounted) return;
    final file = files.byId(link.fileId) ??
        NexusFile(fileId: link.fileId, name: mod.name, version: '', fileName: '${mod.name}.zip', category: '', sizeKb: 0, uploaded: 0);
    final older = olderVersionOf(store.mods, files, link.modId, link.fileId);
    final already = store.mods.where((m) => m.nexus?.modId == link.modId && m.nexus?.fileId == link.fileId).firstOrNull;
    final size = file.sizeKb > 0 ? ' (${formatBytes(file.sizeKb * 1024)})' : '';
    final ok = await confirm(
      context,
      title: older != null ? 'Update ${older.name}?' : 'Download ${nexusModName(mod, file)}?',
      text: [
        'From Nexus Mods: ${file.name}${file.version.isEmpty ? '' : ' ${file.version}'}$size.',
        if (older != null) 'It replaces the version you have, in the same place in your load order.',
        if (already != null) 'You already have this file as ${already.name}. Downloading it again adds a second copy.',
      ].join(' '),
      action: older != null ? 'Update' : 'Download',
    );
    if (!ok) return;
    await _run('Starting the download…', (store) async {
      try {
        final added = await NexusDownloads(_bridge, store, nexus.client!).download(
          info: mod,
          file: file,
          key: link.key,
          expires: link.expires,
          replacing: older,
        );
        if (older != null) {
          _snack('Updated ${added.name}. Tap Apply to game to install the new version.');
        } else {
          _snack(added.installable
              ? 'Added ${added.name}. Tap Apply to game to install it.'
              : '${added.name} was added, but has no files the game loads.');
        }
      } on NexusException catch (e) {
        _snack(e.message);
      }
    });
  }

  void _openNexus() {
    final store = _store, nexus = _nexus;
    if (store == null || nexus == null) return;
    _openPage(NexusPage(store: store, account: nexus));
  }

  /// Makes sure the game's files can be reached: the app's own helper
  /// (turned on through Wireless debugging when it's paired), or Shizuku.
  Future<bool> _ensureShizuku() async {
    var status = await _bridge.status();
    if (!status.helperRunning && status.adbPaired && !(status.running && status.granted)) {
      if (mounted) setState(() => _progressText = 'Turning on game file access…');
      try {
        await _bridge.helperStart();
      } on PlatformException catch (e) {
        if (!status.running) {
          _snack(e.message ?? e.code);
          return false;
        }
      }
      status = await _bridge.status();
    }
    if (status.helperRunning) {
      await _bridge.bind();
      if (mounted) setState(() => _status = status);
      return true;
    }
    if (!status.running) {
      _snack('Game file access isn\'t set up yet.');
      _openPage(const AccessSetupPage());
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

  /// Applies the mods (which also refreshes the mod line on the main menu),
  /// then starts the game. The game doesn't start when something went wrong.
  Future<void> _play() async {
    await _apply();
    final result = _lastResult;
    final package = _package;
    if (!mounted || result == null || package == null) return;
    if (!result.ok) {
      _snack('Not starting ${_game.title}: the apply had problems. See Applied with problems below.');
      return;
    }
    if (!await _bridge.launchGame(package)) _snack('Couldn\'t start ${_game.title}.');
  }

  Future<void> _uninstallAll() async {
    final ok = await confirm(
      context,
      title: 'Remove all mods from the game?',
      text: 'This turns every mod off and takes their files out of the game, including music in the patch '
          'OBB. Files that were there before are put back. Your mod list stays.',
      action: 'Remove all',
      danger: true,
    );
    if (!ok) return;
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
    final ok = await confirm(
      context,
      title: 'Delete ${mod.name}?',
      text: 'This deletes the mod from the app. If it\'s installed, tap Apply afterwards to take its files '
          'out of the game.',
      action: 'Delete',
      danger: true,
    );
    if (!ok) return;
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
        final text = [
          '${r.ok} files are as the app left them.',
          if (r.missing.isNotEmpty)
            '${r.missing.length} are missing, maybe after a game update. Tap Apply to put them back: '
                '${r.missing.take(10).join(', ')}${r.missing.length > 10 ? '…' : ''}',
          if (r.changed.isNotEmpty)
            '${r.changed.length} were changed outside the app and are left alone: '
                '${r.changed.take(10).join(', ')}${r.changed.length > 10 ? '…' : ''}',
          if (r.other > 0) '${r.other} other files in override weren\'t put there by the app.',
        ].join('\n\n');
        await showDialog<void>(
          context: context,
          builder: (context) => AlertDialog(
            icon: Icon(
              r.missing.isEmpty && r.changed.isEmpty ? Icons.check_circle_outline : Icons.warning_amber_rounded,
              color: r.missing.isEmpty && r.changed.isEmpty ? AppColors.good : AppColors.warn,
            ),
            title: const Text('Installed files'),
            content: SingleChildScrollView(child: Text(text)),
            actions: [
              TextButton(onPressed: () => copyText(context, text), child: const Text('Copy')),
              FilledButton(onPressed: () => Navigator.pop(context), child: const Text('Done')),
            ],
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
    if (mounted) showSnack(context, text);
  }

  void _openFromDrawer(VoidCallback action) {
    Navigator.of(context).pop();
    action();
  }

  Widget _drawer(ModStore? store, SyncPlan? plan) {
    Widget item(IconData icon, String label, VoidCallback? onTap, {String? sub, bool danger = false}) => ListTile(
          leading: Icon(icon, color: danger ? AppColors.bad : null),
          title: Text(label, style: danger ? const TextStyle(color: AppColors.bad) : null),
          subtitle: sub == null ? null : Text(sub),
          enabled: onTap != null && !_busy,
          onTap: onTap == null ? null : () => _openFromDrawer(onTap),
        );
    final ready = store != null;
    return Drawer(
      child: SafeArea(
        child: ListView(
          padding: EdgeInsets.zero,
          children: [
            const _DrawerHeader(),
            const SectionTitle('Mods', top: 8),
            item(Icons.travel_explore, 'Get mods', ready && _nexus != null ? _openNexus : null,
                sub: 'Nexus Mods sign-in, updates, Deadly Stream'),
            item(Icons.bookmarks_outlined, 'Profiles', ready ? () => _openPage(ProfilesPage(store: store)) : null,
                sub: 'Saved mod setups'),
            if (plan != null && plan.conflicts.isNotEmpty)
              item(Icons.call_split, 'Conflicts', () => _openPage(ConflictsPage(plan: plan)),
                  sub: '${plan.conflicts.length} shared files'),
            const SectionTitle('Game'),
            item(Icons.key_outlined, 'Game file access', () => _openPage(const AccessSetupPage()),
                sub: 'Wireless debugging or Shizuku'),
            item(Icons.save_outlined, 'Save backups',
                ready ? () => _openPage(SaveBackupsPage(store: store, game: _game, tools: _tools)) : null),
            item(Icons.table_chart_outlined, 'Base game files',
                ready ? () => _openPage(BaseFilesPage(store: store, game: _game, tools: _tools)) : null,
                sub: 'Untouched tables for installer mods'),
            if (_installed.isNotEmpty) ...[
              item(Icons.fact_check_outlined, 'Check installed files', _check),
              item(Icons.delete_sweep_outlined, 'Remove all mods from the game', _uninstallAll, danger: true),
            ],
            const SectionTitle('Diagnostics'),
            item(Icons.science_outlined, 'Game folder test',
                ready ? () => _openPage(FolderTestPage(store: store, game: _game, tools: _tools)) : null,
                sub: 'OBB music test and folder report'),
            item(Icons.verified_user_outlined, 'Access test', () => _openPage(const AccessTestPage()),
                sub: 'Shizuku and game folder access'),
            const SizedBox(height: 16),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final mods = _store?.mods ?? const <Mod>[];
    final plan = _plan;
    final store = _store;
    final on = mods.where((m) => m.enabled && m.installable).length;
    return Scaffold(
      drawer: _drawer(store, plan),
      appBar: AppBar(
        title: const Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Mod Manager'),
            Text('Knights of the Old Republic',
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w500, color: AppColors.textDim, letterSpacing: 0.4)),
          ],
        ),
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _busy || store == null ? null : _import,
        icon: const Icon(Icons.add_rounded),
        label: const Text('Import mod'),
      ),
      body: CustomScrollView(
        slivers: [
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 0),
            sliver: SliverList(
              delegate: SliverChildListDelegate([
                if (_error != null) Notice(_error!, tone: Tone.bad),
                _GameCard(
                  game: _game,
                  version: _gameVersion,
                  status: _status,
                  onOpenTest: () => _openPage(const AccessSetupPage()),
                ),
                if (_busy)
                  ProgressPanel(text: _progressText, value: _progress)
                else if (plan != null)
                  _PlanCard(
                    plan: plan,
                    installedCount: _installed.length,
                    installers: _store?.mods.where((m) => m.enabled && m.patcherDir != null).length ?? 0,
                    canApply: _package != null,
                    onApply: _apply,
                    onPlay: _play,
                    onConflicts: () => _openPage(ConflictsPage(plan: plan)),
                  ),
                if (_lastResult != null && !_busy) _ResultCard(result: _lastResult!),
                if (mods.isEmpty)
                  const EmptyState(
                    icon: Icons.layers_outlined,
                    title: 'No mods yet',
                    text: 'Tap Import mod and pick a .zip, .7z or .rar you downloaded. '
                        'Both PC and Android mods work.',
                  )
                else
                  SectionTitle(
                    'Load order',
                    trailing: Text('$on of ${mods.length} on', style: Theme.of(context).textTheme.bodySmall),
                  ),
                if (mods.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(4, 0, 4, 6),
                    child: Text(
                      'Drag the handle to reorder. When two mods have the same file, the lower one wins.',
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
              proxyDecorator: (child, _, __) => Material(color: Colors.transparent, child: child),
              itemBuilder: (context, i) => _ModTile(
                key: ValueKey(mods[i].id),
                index: i,
                mod: mods[i],
                busy: _busy,
                first: i == 0,
                last: i == mods.length - 1,
                lost: plan?.lostBy(mods[i]).length ?? 0,
                state: _stateOf(mods[i], plan),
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

class _DrawerHeader extends StatelessWidget {
  const _DrawerHeader();

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(20, 24, 20, 20),
      decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: AppColors.outline))),
      child: Row(
        children: [
          Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(
              color: AppColors.background,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: AppColors.goldDim),
            ),
            child: const Icon(Icons.layers_rounded, color: AppColors.gold),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('KOTOR Mod Manager', style: Theme.of(context).textTheme.titleMedium),
                Text('Tools and settings', style: Theme.of(context).textTheme.bodySmall),
              ],
            ),
          ),
        ],
      ),
    );
  }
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
    final (String shizuku, Tone shizukuTone) = switch (s) {
      null => ('Checking access', Tone.info),
      _ when s.helperRunning => ('File access on', Tone.good),
      _ when s.running && s.granted => ('Shizuku ready', Tone.good),
      _ when s.adbPaired => ('Access turns on at Apply', Tone.info),
      _ when s.running => ('Shizuku: asks on Apply', Tone.info),
      _ => ('Access not set up', Tone.bad),
    };
    final needsSetup = s != null && !s.helperRunning && !s.adbPaired && !s.running;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  width: 48,
                  height: 48,
                  decoration: BoxDecoration(
                    color: AppColors.background,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: AppColors.outline),
                  ),
                  child: const Icon(Icons.sports_esports_outlined, color: AppColors.gold),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(game.title, style: Theme.of(context).textTheme.titleMedium),
                      Text(version == null ? 'Not installed on this phone' : 'Version $version',
                          style: Theme.of(context).textTheme.bodySmall),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                StatusPill(version == null ? 'Game missing' : 'Game found', tone: version == null ? Tone.bad : Tone.good),
                StatusPill(shizuku, tone: shizukuTone),
                if (needsSetup)
                  TextButton.icon(
                    onPressed: onOpenTest,
                    icon: const Icon(Icons.build_outlined, size: 18),
                    label: const Text('Set up'),
                  ),
              ],
            ),
          ],
        ),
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
    required this.onPlay,
    required this.onConflicts,
  });

  final SyncPlan plan;
  final int installedCount;

  /// Switched-on installer mods. They run on every apply, so Apply stays
  /// available even when no loose files have changed.
  final int installers;
  final bool canApply;
  final VoidCallback onApply;
  final VoidCallback onPlay;
  final VoidCallback onConflicts;

  @override
  Widget build(BuildContext context) {
    final upToDate = plan.isEmpty && installers == 0;
    final conflicts = plan.conflicts.length;
    Widget stat(String value, String label) => Expanded(
          child: Column(
            children: [
              Text(value, style: Theme.of(context).textTheme.titleLarge?.copyWith(color: AppColors.gold)),
              Text(label, style: Theme.of(context).textTheme.bodySmall, textAlign: TextAlign.center),
            ],
          ),
        );
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(upToDate ? Icons.check_circle_rounded : Icons.pending_actions_rounded,
                    color: upToDate ? AppColors.good : AppColors.gold, size: 20),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    upToDate
                        ? (installedCount == 0 ? 'Nothing installed yet' : 'Game is up to date')
                        : 'Changes ready to apply',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),
            Row(
              children: [
                stat('$installedCount', 'installed'),
                stat('${plan.copies.length}', 'to copy'),
                stat('${plan.deletes.length}', 'to remove'),
                if (installers > 0) stat('$installers', 'installers'),
              ],
            ),
            if (conflicts > 0) ...[
              const SizedBox(height: 10),
              OutlinedButton.icon(
                onPressed: onConflicts,
                icon: const Icon(Icons.call_split, size: 18),
                label: Text('$conflicts files are in more than one mod'),
              ),
            ],
            if (!upToDate) ...[
              const SizedBox(height: 12),
              FilledButton.icon(
                onPressed: canApply ? onApply : null,
                icon: const Icon(Icons.sync_rounded),
                label: const Text('Apply to game'),
              ),
            ],
            const SizedBox(height: 8),
            (upToDate ? FilledButton.icon : OutlinedButton.icon)(
              onPressed: canApply ? onPlay : null,
              icon: const Icon(Icons.play_arrow_rounded),
              label: Text(upToDate ? 'Play KOTOR' : 'Apply and play KOTOR'),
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
    ].join(' · ');
    final c = result.ok ? AppColors.good : AppColors.warn;
    return Card(
      child: ExpansionTile(
        leading: Icon(result.ok ? Icons.done_all_rounded : Icons.warning_amber_rounded, color: c),
        title: Text(result.ok ? 'Applied' : 'Applied with ${result.problems.length} problems'),
        subtitle: Text(summary, style: Theme.of(context).textTheme.bodySmall),
        childrenPadding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
        children: [
          if (result.problems.isNotEmpty)
            ReportPanel(title: 'Problems', text: result.problems.join('\n'), subject: 'KOTOR Mod Manager apply problems')
          else
            const Text('Every file went in as planned.'),
          if (result.conversions.isNotEmpty) ...[
            const SizedBox(height: 6),
            ReportPanel(
              title: 'Converted for the phone',
              text: [
                for (final c in result.conversions) ...['${c.mod.name}:', for (final n in c.notes) '  $n'],
              ].join('\n'),
              subject: 'KOTOR Mod Manager conversions',
            ),
          ],
          if (result.menuNote != null) ...[
            const SizedBox(height: 6),
            Text(result.menuNote!, style: Theme.of(context).textTheme.bodySmall),
          ],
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
    required this.state,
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

  /// Whether the mod is in the game, waiting for Apply, or neither.
  final ({String text, bool waiting})? state;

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

  @override
  Widget build(BuildContext context) {
    final layout = mod.layout;
    final (IconData icon, String kind) = switch (layout.kind) {
      ModKind.loose when mod.roots.isEmpty => (Icons.tune_rounded, 'Has options: tap to choose'),
      ModKind.loose => (Icons.folder_zip_outlined, '${mod.installFiles.length} files'
          '${layout.hasPatcher ? ' · plus an installer' : ''}'),
      ModKind.patcher => (Icons.auto_fix_high_outlined, 'Installer mod · runs on Apply'),
      ModKind.unsupported => (Icons.block_outlined, 'Nothing to install'),
    };
    final on = mod.enabled && mod.installable;
    return Card(
      child: InkWell(
        onTap: busy ? null : onOpen,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(4, 8, 4, 8),
          child: Row(
            children: [
              if (!busy)
                ReorderableDragStartListener(
                  index: index,
                  child: const Padding(
                    padding: EdgeInsets.symmetric(horizontal: 8, vertical: 12),
                    child: Icon(Icons.drag_indicator_rounded, color: AppColors.textDim),
                  ),
                )
              else
                const SizedBox(width: 40),
              Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                  color: on ? AppColors.primaryTint : AppColors.background,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: on ? AppColors.goldDim : AppColors.outline),
                ),
                child: Icon(icon, size: 19, color: on ? AppColors.gold : AppColors.textDim),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(mod.name,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.titleSmall?.copyWith(
                              color: on ? AppColors.text : AppColors.textDim,
                            )),
                    const SizedBox(height: 2),
                    Text(kind, style: Theme.of(context).textTheme.bodySmall),
                    if (state != null)
                      Text(state!.text,
                          style: Theme.of(context).textTheme.bodySmall?.copyWith(
                              color: state!.waiting ? AppColors.warn : AppColors.good)),
                    if (mod.enabled && lost > 0)
                      Text('$lost files replaced by mods below',
                          style: Theme.of(context).textTheme.bodySmall?.copyWith(color: AppColors.warn)),
                  ],
                ),
              ),
              Switch(
                value: on,
                onChanged: busy || !mod.installable ? null : onToggle,
              ),
              PopupMenuButton<String>(
                enabled: !busy,
                icon: const Icon(Icons.more_vert_rounded),
                onSelected: (v) => switch (v) {
                  'up' => onUp(),
                  'down' => onDown(),
                  'details' => onOpen(),
                  _ => onDelete(),
                },
                itemBuilder: (_) => [
                  if (!first) const PopupMenuItem(value: 'up', child: ListTile(leading: Icon(Icons.arrow_upward), title: Text('Move up'))),
                  if (!last) const PopupMenuItem(value: 'down', child: ListTile(leading: Icon(Icons.arrow_downward), title: Text('Move down'))),
                  const PopupMenuItem(value: 'details', child: ListTile(leading: Icon(Icons.info_outline), title: Text('Details'))),
                  const PopupMenuItem(
                      value: 'delete',
                      child: ListTile(
                          leading: Icon(Icons.delete_outline, color: AppColors.bad),
                          title: Text('Delete', style: TextStyle(color: AppColors.bad)))),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
