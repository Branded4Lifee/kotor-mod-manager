import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'games.dart';
import 'mods/mod.dart';
import 'mods/mod_store.dart';
import 'nexus/downloads.dart';
import 'nexus/nexus.dart';
import 'shizuku_bridge.dart';
import 'ui/theme.dart';
import 'ui/widgets.dart';

/// Where to get a personal API key on Nexus Mods.
const nexusKeyPage = 'https://next.nexusmods.com/settings/api-keys';
const nexusKotorPage = 'https://www.nexusmods.com/kotor/mods/';
const deadlyStreamPage = 'https://deadlystream.com/files/';

/// Nexus Mods sign-in, Premium downloads, update checks, and links to the
/// mod sites. Nothing here talks to Nexus until a button is pressed.
class NexusPage extends StatefulWidget {
  const NexusPage({super.key, required this.store, required this.account});

  final ModStore store;
  final NexusAccount account;

  @override
  State<NexusPage> createState() => _NexusPageState();
}

class _NexusPageState extends State<NexusPage> {
  final _bridge = ShizukuBridge();
  final _keyField = TextEditingController();
  final _modField = TextEditingController();
  StreamSubscription<(int, int)>? _progressSub;

  bool _busy = false;
  String? _progressText;
  double? _progress;

  NexusModInfo? _found;
  List<NexusFile> _foundFiles = const [];
  Map<String, NexusUpdate>? _updates;

  NexusAccount get _account => widget.account;

  @override
  void initState() {
    super.initState();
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
  }

  @override
  void dispose() {
    _progressSub?.cancel();
    _keyField.dispose();
    _modField.dispose();
    super.dispose();
  }

  Future<void> _work(String label, Future<void> Function() action) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _progressText = label;
      _progress = null;
    });
    try {
      await action();
    } on NexusException catch (e) {
      _snack(e.message);
    } on PlatformException catch (e) {
      _snack(e.message ?? e.code);
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _progressText = null;
          _progress = null;
        });
      }
    }
  }

  void _snack(String text) {
    if (mounted) showSnack(context, text);
  }

  Future<void> _open(String url) async {
    if (!await _bridge.openUrl(url)) _snack('Couldn\'t open the browser.');
  }

  Future<void> _signIn() => _work('Checking your key with Nexus Mods…', () async {
        final user = await _account.signIn(_keyField.text);
        _keyField.clear();
        _snack('Signed in as ${user.name}.');
      });

  Future<void> _refresh() => _work('Checking your account…', () async {
        final user = await _account.refresh();
        _snack(user.isPremium ? 'Signed in as ${user.name}, Premium.' : 'Signed in as ${user.name}.');
      });

  Future<void> _signOut() async {
    final ok = await confirm(
      context,
      title: 'Sign out of Nexus Mods?',
      text: 'The app forgets your API key. Mods you already downloaded stay.',
      action: 'Sign out',
    );
    if (!ok) return;
    await _account.signOut();
    setState(() {
      _updates = null;
      _found = null;
      _foundFiles = const [];
    });
  }

  Future<void> _find() async {
    final modId = parseModRef(_modField.text);
    if (modId == null) {
      _snack('Paste a KOTOR mod\'s Nexus page address, or its number.');
      return;
    }
    await _work('Looking up the mod…', () async {
      final client = _account.client!;
      final info = await client.mod(modId);
      final files = await client.files(modId);
      setState(() {
        _found = info;
        _foundFiles = files.current;
      });
      if (files.current.isEmpty) _snack('${info.name} has no files to download.');
    });
  }

  Future<void> _download(NexusModInfo info, NexusFile file, {Mod? replacing}) =>
      _work('Starting the download…', () async {
        final mod = await NexusDownloads(_bridge, widget.store, _account.client!)
            .download(info: info, file: file, replacing: replacing);
        _updates?.remove(replacing?.id);
        _snack(replacing != null
            ? 'Updated ${mod.name}. Tap Apply to game to install the new version.'
            : 'Added ${mod.name}. ${mod.installable ? 'Tap Apply to game to install it.' : 'Open it to check its files.'}');
      });

  Future<void> _checkUpdates() => _work('Checking for updates…', () async {
        final client = _account.client!;
        final results = <String, NexusUpdate>{};
        for (final m in widget.store.mods.where((m) => m.nexus != null)) {
          if (mounted) setState(() => _progressText = 'Checking ${m.name}…');
          try {
            results[m.id] = await client.checkUpdate(m.nexus!.modId, m.nexus!.fileId);
          } on NexusException catch (e) {
            if (e.status == 401 || e.status == 429) rethrow;
            results[m.id] = NexusUpdate(modId: m.nexus!.modId, note: e.message);
          }
        }
        setState(() => _updates = results);
        final n = results.values.where((u) => u.newFile != null).length;
        _snack(n == 0 ? 'All your Nexus mods are up to date.' : '$n of your mods have a newer version.');
      });

  Future<void> _update(Mod mod, NexusUpdate update) async {
    final file = update.newFile!;
    if (_account.user?.isPremium != true) {
      await _open(mod.nexus!.filesUrl);
      _snack('Tap "Mod manager download" on the new file. The app swaps out the old version for you.');
      return;
    }
    final ok = await confirm(
      context,
      title: 'Update ${mod.name}?',
      text: 'Downloads ${file.name} ${file.version} (${formatBytes(file.sizeKb * 1024)}) and puts it in place of '
          'the version you have. Tap Apply to game afterwards to install it.',
      action: 'Update',
    );
    if (!ok) return;
    final info = NexusModInfo(modId: mod.nexus!.modId, name: mod.name, version: file.version, author: '');
    await _download(info, file, replacing: mod);
  }

  @override
  Widget build(BuildContext context) {
    final user = _account.signedIn ? _account.user : null;
    final fromNexus = widget.store.mods.where((m) => m.nexus != null).toList();
    return Scaffold(
      appBar: AppBar(title: const Text('Get mods')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(12, 4, 12, 32),
        children: [
          if (_busy) ProgressPanel(text: _progressText, value: _progress),
          const SectionTitle('Nexus Mods', top: 8),
          if (user == null) ..._signInPanel() else _accountPanel(user),
          if (user != null && user.isPremium) _premiumPanel(),
          if (user != null && !user.isPremium)
            const Notice(
              'With a free account, open a mod\'s Files tab on Nexus Mods and tap "Mod manager download". '
              'The link opens this app, which downloads the mod and adds it to your list.',
              title: 'Downloading with a free account',
            ),
          if (user != null) ..._updatesSection(fromNexus),
          const SectionTitle('Deadly Stream and other sites'),
          const Notice(
            'Deadly Stream has no way for apps to sign in, so download mods in your browser. Then open the file with '
            'KOTOR Mod Manager, or share it to the app, and it\'s added to your list.',
          ),
          Card(
            child: ListTile(
              leading: const Icon(Icons.public, color: AppColors.gold),
              title: const Text('Browse Deadly Stream'),
              trailing: const Icon(Icons.open_in_new),
              onTap: () => _open(deadlyStreamPage),
            ),
          ),
          Card(
            child: ListTile(
              leading: const Icon(Icons.public, color: AppColors.gold),
              title: const Text('Browse KOTOR mods on Nexus Mods'),
              trailing: const Icon(Icons.open_in_new),
              onTap: () => _open(nexusKotorPage),
            ),
          ),
        ],
      ),
    );
  }

  List<Widget> _signInPanel() => [
        const Notice(
          'Sign in with your personal API key from your Nexus Mods account. The key stays on this phone, in app '
          'storage that isn\'t copied to backups, and is only sent to Nexus Mods.',
        ),
        Panel(
          title: 'Sign in',
          icon: Icons.key_outlined,
          children: [
            const StepList([
              'Tap Get my key and sign in to Nexus Mods in your browser.',
              'Copy your Personal API Key.',
              'Paste it below and tap Sign in.',
            ]),
            const SizedBox(height: 12),
            OutlinedButton.icon(
              onPressed: () => _open(nexusKeyPage),
              icon: const Icon(Icons.open_in_new),
              label: const Text('Get my key'),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _keyField,
              obscureText: true,
              autocorrect: false,
              enableSuggestions: false,
              decoration: const InputDecoration(labelText: 'Personal API key', border: OutlineInputBorder()),
            ),
            const SizedBox(height: 12),
            FilledButton(onPressed: _busy ? null : _signIn, child: const Text('Sign in')),
          ],
        ),
      ];

  Widget _accountPanel(NexusUser user) => Card(
        child: ListTile(
          leading: const Icon(Icons.account_circle_outlined, color: AppColors.gold),
          title: Text(user.name),
          subtitle: Text(user.isPremium ? 'Premium: downloads straight from the app' : 'Free account'),
          trailing: PopupMenuButton<String>(
            onSelected: (v) => v == 'refresh' ? _refresh() : _signOut(),
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'refresh', child: Text('Check account again')),
              PopupMenuItem(value: 'out', child: Text('Sign out')),
            ],
          ),
        ),
      );

  Widget _premiumPanel() {
    final info = _found;
    return Panel(
      title: 'Download a mod',
      icon: Icons.download_outlined,
      children: [
        TextField(
          controller: _modField,
          decoration: const InputDecoration(
            labelText: 'Mod page address or number',
            hintText: 'nexusmods.com/kotor/mods/…',
            border: OutlineInputBorder(),
          ),
          onSubmitted: (_) => _find(),
        ),
        const SizedBox(height: 12),
        FilledButton(onPressed: _busy ? null : _find, child: const Text('Find files')),
        if (info != null) ...[
          const SizedBox(height: 12),
          Text('${info.name}${info.author.isEmpty ? '' : ' by ${info.author}'}',
              style: const TextStyle(fontWeight: FontWeight.w600)),
          for (final f in _foundFiles)
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(f.name),
              subtitle: Text([
                if (f.version.isNotEmpty) 'Version ${f.version}',
                _category(f.category),
                formatBytes(f.sizeKb * 1024),
              ].join(' · ')),
              trailing: IconButton(
                icon: const Icon(Icons.download),
                tooltip: 'Download',
                onPressed: _busy ? null : () => _download(info, f),
              ),
            ),
        ],
      ],
    );
  }

  List<Widget> _updatesSection(List<Mod> fromNexus) {
    final updates = _updates;
    return [
      SectionTitle(
        'Updates',
        trailing: TextButton(
          onPressed: _busy || fromNexus.isEmpty ? null : _checkUpdates,
          child: const Text('Check for updates'),
        ),
      ),
      if (fromNexus.isEmpty)
        const Notice('Mods you download from Nexus Mods through this app show here, so you can check them for updates.'),
      for (final m in fromNexus)
        Card(
          child: ListTile(
            title: Text(m.name),
            subtitle: Text(_updateText(m, updates?[m.id])),
            trailing: updates?[m.id]?.newFile != null
                ? FilledButton(onPressed: _busy ? null : () => _update(m, updates![m.id]!), child: const Text('Update'))
                : null,
          ),
        ),
    ];
  }

  String _updateText(Mod m, NexusUpdate? u) {
    final have = m.nexus!.version.isEmpty ? 'You have the file you downloaded' : 'You have ${m.nexus!.version}';
    if (u == null) return have;
    if (u.newFile != null) {
      final v = u.newFile!.version;
      return 'Newer: ${u.newFile!.name}${v.isEmpty ? '' : ' $v'}';
    }
    return u.note ?? '$have, up to date';
  }

  String _category(String c) => switch (c) {
        'MAIN' => 'Main file',
        'UPDATE' => 'Update',
        'OPTIONAL' => 'Optional',
        'MISCELLANEOUS' => 'Other',
        _ => c,
      };
}
