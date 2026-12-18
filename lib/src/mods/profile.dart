import 'mod.dart';

/// A saved mod setup: which mods are on, their order and their chosen
/// option folders.
class Profile {
  const Profile({required this.name, required this.order, required this.enabled, required this.roots, this.options = const {}});

  /// Captures the current setup of [mods].
  factory Profile.capture(String name, List<Mod> mods) => Profile(
        name: name,
        order: [for (final m in mods) m.id],
        enabled: {for (final m in mods) if (m.enabled) m.id},
        roots: {for (final m in mods) m.id: List.of(m.roots)},
        options: {for (final m in mods) if (m.patchOption case final o?) m.id: o},
      );

  factory Profile.fromJson(Map<String, dynamic> json) => Profile(
        name: json['name'] as String,
        order: (json['order'] as List).cast<String>(),
        enabled: (json['enabled'] as List).cast<String>().toSet(),
        roots: (json['roots'] as Map<String, dynamic>).map((k, v) => MapEntry(k, (v as List).cast<String>())),
        options: (json['options'] as Map<String, dynamic>? ?? const {}).cast<String, String>(),
      );

  final String name;
  final List<String> order;
  final Set<String> enabled;
  final Map<String, List<String>> roots;

  /// Chosen installer options, by mod id.
  final Map<String, String> options;

  int get enabledCount => enabled.length;

  /// Reorders and switches [mods] to match. Mods added since the profile
  /// was saved go to the end, turned off. Mods deleted since are skipped.
  void applyTo(List<Mod> mods) {
    final rank = {for (var i = 0; i < order.length; i++) order[i]: i};
    final sorted = List.of(mods)
      ..sort((a, b) => (rank[a.id] ?? order.length + mods.indexOf(a))
          .compareTo(rank[b.id] ?? order.length + mods.indexOf(b)));
    mods
      ..clear()
      ..addAll(sorted);
    for (final m in mods) {
      final saved = roots[m.id];
      if (saved != null) m.roots = [for (final r in m.layout.roots) if (saved.contains(r)) r];
      m.patchOption = options[m.id];
      m.enabled = enabled.contains(m.id) && m.installable;
    }
  }

  Map<String, dynamic> toJson() => {
        'name': name,
        'order': order,
        'enabled': enabled.toList(),
        'roots': roots,
        'options': options,
      };
}
