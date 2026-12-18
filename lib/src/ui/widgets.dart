import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../shizuku_bridge.dart';
import 'theme.dart';

enum Tone { info, good, warn, bad }

Color toneColor(Tone t) => switch (t) {
      Tone.info => AppColors.blue,
      Tone.good => AppColors.good,
      Tone.warn => AppColors.warn,
      Tone.bad => AppColors.bad,
    };

IconData toneIcon(Tone t) => switch (t) {
      Tone.info => Icons.info_outline,
      Tone.good => Icons.check_circle_outline,
      Tone.warn => Icons.warning_amber_rounded,
      Tone.bad => Icons.error_outline,
    };

/// A small gold heading that starts a group on a page.
class SectionTitle extends StatelessWidget {
  const SectionTitle(this.text, {super.key, this.trailing, this.top = 20});

  final String text;
  final Widget? trailing;
  final double top;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.fromLTRB(4, top, 4, 8),
      child: Row(
        children: [
          Expanded(
            child: Text(
              text.toUpperCase(),
              style: const TextStyle(
                color: AppColors.gold,
                fontSize: 12,
                fontWeight: FontWeight.w700,
                letterSpacing: 1.4,
              ),
            ),
          ),
          if (trailing != null) trailing!,
        ],
      ),
    );
  }
}

/// A tinted box with an icon for a note, a warning or an error.
class Notice extends StatelessWidget {
  const Notice(this.text, {super.key, this.tone = Tone.info, this.title, this.action});

  final String text;
  final String? title;
  final Tone tone;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final c = toneColor(tone);
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 5),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: c.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: c.withValues(alpha: 0.35)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(toneIcon(tone), color: c, size: 20),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (title != null)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 2),
                    child: Text(title!, style: Theme.of(context).textTheme.titleSmall),
                  ),
                Text(text),
                if (action != null) Padding(padding: const EdgeInsets.only(top: 8), child: action),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// A rounded label with a colored dot, for a status.
class StatusPill extends StatelessWidget {
  const StatusPill(this.label, {super.key, this.tone = Tone.info});

  final String label;
  final Tone tone;

  @override
  Widget build(BuildContext context) {
    final c = toneColor(tone);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: c.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: c.withValues(alpha: 0.4)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(width: 7, height: 7, decoration: BoxDecoration(color: c, shape: BoxShape.circle)),
          const SizedBox(width: 6),
          Text(label, style: TextStyle(color: c, fontSize: 12, fontWeight: FontWeight.w600)),
        ],
      ),
    );
  }
}

/// A card with padding and an optional title row.
class Panel extends StatelessWidget {
  const Panel({super.key, required this.children, this.title, this.icon, this.trailing, this.padding});

  final String? title;
  final IconData? icon;
  final Widget? trailing;
  final List<Widget> children;
  final EdgeInsets? padding;

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: padding ?? const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (title != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: Row(
                  children: [
                    if (icon != null) ...[
                      Icon(icon, size: 20, color: AppColors.gold),
                      const SizedBox(width: 10),
                    ],
                    Expanded(child: Text(title!, style: Theme.of(context).textTheme.titleMedium)),
                    if (trailing != null) trailing!,
                  ],
                ),
              ),
            ...children,
          ],
        ),
      ),
    );
  }
}

/// A progress bar with the step it's on.
class ProgressPanel extends StatelessWidget {
  const ProgressPanel({super.key, this.text, this.value});

  final String? text;
  final double? value;

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
                const SizedBox(width: 12),
                Expanded(child: Text(text ?? 'Working…', style: Theme.of(context).textTheme.bodyMedium)),
                if (value != null) Text('${(value! * 100).round()}%', style: Theme.of(context).textTheme.bodySmall),
              ],
            ),
            const SizedBox(height: 12),
            ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: LinearProgressIndicator(value: value, minHeight: 6),
            ),
          ],
        ),
      ),
    );
  }
}

/// An icon, a title and a line of help for an empty list.
class EmptyState extends StatelessWidget {
  const EmptyState({super.key, required this.icon, required this.title, required this.text, this.action});

  final IconData icon;
  final String title;
  final String text;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 40),
      child: Column(
        children: [
          Container(
            width: 72,
            height: 72,
            decoration: BoxDecoration(
              color: AppColors.surfaceHigh,
              shape: BoxShape.circle,
              border: Border.all(color: AppColors.outline),
            ),
            child: Icon(icon, size: 34, color: AppColors.gold),
          ),
          const SizedBox(height: 16),
          Text(title, style: Theme.of(context).textTheme.titleMedium, textAlign: TextAlign.center),
          const SizedBox(height: 6),
          Text(text, style: Theme.of(context).textTheme.bodySmall, textAlign: TextAlign.center),
          if (action != null) Padding(padding: const EdgeInsets.only(top: 16), child: action),
        ],
      ),
    );
  }
}

/// Numbered steps, one to a line.
class StepList extends StatelessWidget {
  const StepList(this.steps, {super.key});

  final List<String> steps;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (var i = 0; i < steps.length; i++)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  width: 22,
                  height: 22,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: AppColors.primaryTint,
                    shape: BoxShape.circle,
                    border: Border.all(color: AppColors.goldDim),
                  ),
                  child: Text('${i + 1}',
                      style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: AppColors.gold)),
                ),
                const SizedBox(width: 10),
                Expanded(child: Text(steps[i])),
              ],
            ),
          ),
      ],
    );
  }
}

/// Bulleted lines.
class BulletList extends StatelessWidget {
  const BulletList(this.items, {super.key});

  final List<String> items;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final t in items)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 3),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Padding(
                  padding: EdgeInsets.only(top: 8, right: 10, left: 2),
                  child: SizedBox(
                    width: 5,
                    height: 5,
                    child: DecoratedBox(decoration: BoxDecoration(color: AppColors.gold, shape: BoxShape.circle)),
                  ),
                ),
                Expanded(child: Text(t)),
              ],
            ),
          ),
      ],
    );
  }
}

/// A block of text, such as a test result or a log, with Copy and Share
/// buttons, so it can be sent on without selecting anything.
class ReportPanel extends StatelessWidget {
  const ReportPanel({super.key, required this.title, required this.text, this.subject, this.lines, this.maxHeight = 360});

  final String title;

  /// The whole text that Copy and Share send.
  final String text;

  /// What Share uses as the subject.
  final String? subject;

  /// Colored lines to show instead of [text], if given.
  final List<Widget>? lines;
  final double maxHeight;

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 8, 4),
            child: Row(
              children: [
                const Icon(Icons.description_outlined, size: 20, color: AppColors.gold),
                const SizedBox(width: 10),
                Expanded(child: Text(title, style: Theme.of(context).textTheme.titleMedium)),
              ],
            ),
          ),
          Container(
            margin: const EdgeInsets.fromLTRB(12, 4, 12, 0),
            constraints: BoxConstraints(maxHeight: maxHeight),
            decoration: BoxDecoration(
              color: AppColors.background,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: AppColors.outline),
            ),
            child: Scrollbar(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(12),
                child: lines == null
                    ? SelectableText(text, style: monoStyle)
                    : Column(crossAxisAlignment: CrossAxisAlignment.start, children: lines!),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
            child: Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: () => copyText(context, text),
                    icon: const Icon(Icons.copy_rounded, size: 18),
                    label: const Text('Copy'),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: FilledButton.icon(
                    onPressed: () => shareText(context, text, subject ?? title),
                    icon: const Icon(Icons.share_rounded, size: 18),
                    label: const Text('Share'),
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

const monoStyle = TextStyle(fontFamily: 'monospace', fontSize: 12, height: 1.4);

Future<void> copyText(BuildContext context, String text) async {
  await Clipboard.setData(ClipboardData(text: text));
  if (context.mounted) showSnack(context, 'Copied. You can paste it anywhere now.');
}

Future<void> shareText(BuildContext context, String text, String subject) async {
  try {
    await ShizukuBridge().shareText(text, subject);
  } on PlatformException {
    if (context.mounted) await copyText(context, text);
  }
}

void showSnack(BuildContext context, String text) {
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(text)));
}

/// A yes-or-no dialog. Returns true only on the confirm button.
Future<bool> confirm(
  BuildContext context, {
  required String title,
  required String text,
  required String action,
  bool danger = false,
}) async {
  final ok = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(title),
      content: Text(text),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
        FilledButton(
          style: danger ? FilledButton.styleFrom(backgroundColor: AppColors.bad, foregroundColor: Colors.white) : null,
          onPressed: () => Navigator.pop(context, true),
          child: Text(action),
        ),
      ],
    ),
  );
  return ok == true;
}
