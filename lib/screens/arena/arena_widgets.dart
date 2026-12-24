/// Small shared pieces of the Arena screens: formatting, picking topics
/// from the bank's outline (metadata only - never Arena questions), and
/// the report dialog.
library;

import 'package:material_ui/material_ui.dart';

import '../../data/question_repository.dart';
import '../../services/arena_client.dart';

String arenaTime(int ms) {
  if (ms <= 0) return '0s';
  if (ms < 60000) return '${(ms / 1000).toStringAsFixed(1)}s';
  final m = ms ~/ 60000;
  final s = (ms % 60000) ~/ 1000;
  return '${m}m ${s}s';
}

String arenaDate(DateTime? when) {
  if (when == null) return '';
  final local = when.toLocal();
  final now = DateTime.now();
  final sameDay =
      local.year == now.year &&
      local.month == now.month &&
      local.day == now.day;
  final hh = local.hour.toString().padLeft(2, '0');
  final mm = local.minute.toString().padLeft(2, '0');
  if (sameDay) return '$hh:$mm';
  return '${local.day}/${local.month} $hh:$mm';
}

DateTime? parseArenaTime(dynamic value) {
  if (value is! String || value.isEmpty) return null;
  return DateTime.tryParse(value);
}

String arenaError(Object e) =>
    e is ArenaException ? e.message : 'Something went wrong. Try again.';

void arenaSnack(BuildContext context, String message) {
  if (!context.mounted) return;
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(message)));
}

class ArenaTopicChoice {
  final List<String> topics;
  final List<String> units;
  const ArenaTopicChoice(this.topics, this.units);
}

/// Picks topics and/or whole units from the bank's outline. Returns null
/// when cancelled. Only ids and names are read from the local bank.
Future<ArenaTopicChoice?> showArenaTopicPicker(
  BuildContext context, {
  String title = 'Choose topics',
  bool allowUnits = true,
}) async {
  final topics = await QuestionRepository.getTopics();
  final units = await QuestionRepository.getUnits();
  if (!context.mounted) return null;
  final unitName = {for (final u in units) u.id: u.name};
  final selectedTopics = <String>{};
  final selectedUnits = <String>{};
  return showDialog<ArenaTopicChoice>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setDialogState) {
        final activeUnits = unitName.keys
            .where((id) => topics.any((t) => t.unitId == id))
            .toList();
        return AlertDialog(
          title: Text(title),
          content: SizedBox(
            width: 420,
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (allowUnits && activeUnits.isNotEmpty) ...[
                    Text(
                      'Whole units',
                      style: Theme.of(ctx).textTheme.labelLarge,
                    ),
                    const SizedBox(height: 4),
                    Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      children: [
                        for (final u in activeUnits)
                          FilterChip(
                            label: Text(unitName[u] ?? u),
                            selected: selectedUnits.contains(u),
                            onSelected: (on) => setDialogState(() {
                              if (on) {
                                selectedUnits.add(u);
                              } else {
                                selectedUnits.remove(u);
                              }
                            }),
                          ),
                      ],
                    ),
                    const SizedBox(height: 12),
                  ],
                  Text('Topics', style: Theme.of(ctx).textTheme.labelLarge),
                  const SizedBox(height: 4),
                  Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    children: [
                      for (final t in topics)
                        FilterChip(
                          label: Text(t.name),
                          selected:
                              selectedTopics.contains(t.id) ||
                              selectedUnits.contains(t.unitId),
                          onSelected: selectedUnits.contains(t.unitId)
                              ? null
                              : (on) => setDialogState(() {
                                  if (on) {
                                    selectedTopics.add(t.id);
                                  } else {
                                    selectedTopics.remove(t.id);
                                  }
                                }),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: selectedTopics.isEmpty && selectedUnits.isEmpty
                  ? null
                  : () => Navigator.pop(
                      ctx,
                      ArenaTopicChoice(
                        selectedTopics.toList(),
                        selectedUnits.toList(),
                      ),
                    ),
              child: const Text('Use selection'),
            ),
          ],
        );
      },
    ),
  );
}

/// Reports a player/member. [source] is room, squad or challenge.
Future<void> showArenaReportDialog(
  BuildContext context, {
  required String source,
  required String sourceId,
  required String userId,
  required String displayName,
}) async {
  String reason = 'cheating';
  final noteCtrl = TextEditingController();
  var sending = false;
  await showDialog<void>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setDialogState) => AlertDialog(
        title: Text('Report $displayName'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              DropdownButtonFormField<String>(
                initialValue: reason,
                decoration: const InputDecoration(labelText: 'Reason'),
                items: const [
                  DropdownMenuItem(value: 'cheating', child: Text('Cheating')),
                  DropdownMenuItem(value: 'abuse', child: Text('Abuse')),
                  DropdownMenuItem(value: 'spam', child: Text('Spam')),
                  DropdownMenuItem(
                    value: 'impersonation',
                    child: Text('Impersonation'),
                  ),
                  DropdownMenuItem(value: 'other', child: Text('Other')),
                ],
                onChanged: (v) =>
                    setDialogState(() => reason = v ?? 'cheating'),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: noteCtrl,
                maxLength: 500,
                maxLines: 3,
                decoration: const InputDecoration(
                  labelText: 'Note (optional)',
                  alignLabelWithHint: true,
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: sending ? null : () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: sending
                ? null
                : () async {
                    setDialogState(() => sending = true);
                    try {
                      await ArenaClient.reportUser(
                        source: source,
                        sourceId: sourceId,
                        userId: userId,
                        reason: reason,
                        note: noteCtrl.text.trim(),
                      );
                      if (ctx.mounted) Navigator.pop(ctx);
                      if (context.mounted) {
                        arenaSnack(
                          context,
                          'Report sent. Thanks for flagging it.',
                        );
                      }
                    } catch (e) {
                      if (!context.mounted) return;
                      if (ctx.mounted) {
                        setDialogState(() => sending = false);
                      }
                      arenaSnack(context, arenaError(e));
                    }
                  },
            child: const Text('Send report'),
          ),
        ],
      ),
    ),
  );
  noteCtrl.dispose();
}
