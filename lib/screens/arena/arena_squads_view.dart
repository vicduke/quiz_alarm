/// Squads: persistent groups with invite codes, ranked boards, member
/// proposals the owner approves, and async challenges.
library;

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../services/account.dart';
import '../../services/arena_client.dart';
import '../../services/arena_realtime.dart';
import '../../widgets/app_widgets.dart';
import 'arena_challenge_play_screen.dart';
import 'arena_notices_screen.dart';
import 'arena_widgets.dart';

const Map<String, String> arenaStatLabels = {
  'correct_answers': 'Correct answers',
  'questions_answered': 'Questions answered',
  'accuracy': 'Accuracy',
  'practice_time_ms': 'Practice time',
  'average_answer_ms': 'Average answer time',
  'alarms_dismissed': 'Alarms dismissed',
  'active_days': 'Active days',
};

String arenaStatValue(String key, dynamic value) {
  if (value == null) return '—';
  if (key == 'accuracy') return '$value%';
  if (key == 'practice_time_ms') return arenaTime((value as num).toInt());
  if (key == 'average_answer_ms') return '$value ms';
  return '$value';
}

List<String> _stringList(dynamic raw) =>
    raw is List ? raw.whereType<String>().toList() : const [];

String _topicNames(dynamic raw) {
  if (raw is! List) return '';
  return raw
      .whereType<Map>()
      .map((t) => t['name'] as String? ?? '')
      .where((s) => s.isNotEmpty)
      .join(', ');
}

class ArenaSquadsView extends StatefulWidget {
  const ArenaSquadsView({super.key});

  @override
  State<ArenaSquadsView> createState() => _ArenaSquadsViewState();
}

class _ArenaSquadsViewState extends State<ArenaSquadsView> {
  List<dynamic> _squads = const [];
  int _unread = 0;
  bool _loading = false;
  bool _joining = false;
  String? _error;
  Timer? _timer;
  ArenaRealtime? _rt;
  Account? _account;

  @override
  void initState() {
    super.initState();
    _account = Account.instance..addListener(_onAccount);
    _load();
    _timer = Timer.periodic(
      const Duration(seconds: 15),
      (_) => _load(quiet: true),
    );
    final uid = Account.instance.userId;
    if (uid != null) {
      final rt = ArenaRealtime([ArenaRealtime.userChannel(uid)]);
      rt.onHint = (_, _) => _load(quiet: true);
      _rt = rt;
      rt.connect();
    }
  }

  @override
  void dispose() {
    _account?.removeListener(_onAccount);
    _timer?.cancel();
    _rt?.dispose();
    super.dispose();
  }

  void _onAccount() {
    if (Account.instance.isSignedIn) {
      _load();
    } else if (mounted) {
      setState(() {
        _squads = const [];
        _unread = 0;
        _error = null;
      });
    }
  }

  Future<void> _load({bool quiet = false}) async {
    if (!Account.instance.isSignedIn || _loading) return;
    _loading = true;
    try {
      final results = await Future.wait([
        ArenaClient.squads(),
        ArenaClient.notices(),
      ]);
      if (!mounted) return;
      setState(() {
        _squads = results[0]['squads'] as List? ?? const [];
        _unread = (results[1]['unread'] as num? ?? 0).toInt();
        _error = null;
      });
    } catch (e) {
      if (mounted && (!quiet || _error == null)) {
        setState(() => _error = arenaError(e));
      }
    } finally {
      _loading = false;
    }
  }

  Future<void> _openSquad(String id, [Map<String, dynamic>? initial]) async {
    await Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (_) => ArenaSquadDetailScreen(squadId: id, initial: initial),
      ),
    );
    _load();
  }

  Future<void> _create() async {
    final detail = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (_) => const _SquadFormDialog(),
    );
    if (detail == null || !mounted) return;
    final squad = detail['squad'];
    if (squad is Map && squad['id'] is String) {
      await _openSquad(
        squad['id'] as String,
        Map<String, dynamic>.from(detail),
      );
    }
  }

  Future<void> _join() async {
    final ctrl = TextEditingController();
    final code = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Join a squad'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          textCapitalization: TextCapitalization.characters,
          maxLength: 12,
          decoration: const InputDecoration(
            labelText: 'Invite code',
            hintText: 'Paste the squad code',
          ),
          onSubmitted: (v) => Navigator.pop(ctx, v.trim()),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, ctrl.text.trim()),
            child: const Text('Join'),
          ),
        ],
      ),
    );
    ctrl.dispose();
    if (code == null || code.isEmpty || !mounted) return;
    setState(() => _joining = true);
    try {
      final detail = await ArenaClient.joinSquad(code);
      if (!mounted) return;
      final squad = detail['squad'];
      if (squad is Map && squad['id'] is String) {
        await _openSquad(
          squad['id'] as String,
          Map<String, dynamic>.from(detail),
        );
      }
    } catch (e) {
      if (mounted) arenaSnack(context, arenaError(e));
    } finally {
      if (mounted) setState(() => _joining = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!Account.instance.isSignedIn) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(ArenaClient.signInHint, textAlign: TextAlign.center),
        ),
      );
    }
    final theme = Theme.of(context);
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        padding: EdgeInsets.fromLTRB(
          16,
          8,
          16,
          24 + MediaQuery.paddingOf(context).bottom,
        ),
        children: [
          if (_error != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Text(
                _error!,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.error,
                ),
              ),
            ),
          Row(
            children: [
              Expanded(
                child: FilledButton.icon(
                  onPressed: _create,
                  icon: const Icon(Icons.group_add_rounded),
                  label: const Text('Create squad'),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: _joining ? null : _join,
                  icon: const Icon(Icons.login_rounded),
                  label: const Text('Join by code'),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: TextButton.icon(
                  onPressed: () async {
                    await Navigator.push(
                      context,
                      MaterialPageRoute<void>(
                        builder: (_) => const ArenaNoticesScreen(),
                      ),
                    );
                    _load();
                  },
                  icon: Badge(
                    isLabelVisible: _unread > 0,
                    label: Text('$_unread'),
                    child: const Icon(Icons.notifications_rounded),
                  ),
                  label: Text(_unread > 0 ? 'Notices ($_unread)' : 'Notices'),
                ),
              ),
              Expanded(
                child: TextButton.icon(
                  onPressed: () => Navigator.push(
                    context,
                    MaterialPageRoute<void>(
                      builder: (_) => const ArenaBlocksScreen(),
                    ),
                  ),
                  icon: const Icon(Icons.block_rounded),
                  label: const Text('Blocked'),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          if (_squads.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 32),
              child: Column(
                children: [
                  Icon(
                    Icons.groups_rounded,
                    size: 42,
                    color: theme.colorScheme.primary,
                  ),
                  const SizedBox(height: 10),
                  Text('No squads yet', style: theme.textTheme.titleMedium),
                  const SizedBox(height: 4),
                  Text(
                    'Create a squad or join one with an invite code. Squad '
                    'members can propose challenges and compare rankings.',
                    textAlign: TextAlign.center,
                    style: theme.textTheme.bodySmall,
                  ),
                ],
              ),
            )
          else
            for (final row in _squads.whereType<Map>())
              _SquadCard(
                squad: Map<String, dynamic>.from(row),
                onTap: () => _openSquad(row['id'] as String),
              ),
        ],
      ),
    );
  }
}

class _SquadCard extends StatelessWidget {
  final Map<String, dynamic> squad;
  final VoidCallback onTap;
  const _SquadCard({required this.squad, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final pending = (squad['pending_count'] as num? ?? 0).toInt();
    final open = (squad['open_challenges'] as num? ?? 0).toInt();
    final unread = (squad['unread_notices'] as num? ?? 0).toInt();
    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      clipBehavior: Clip.antiAlias,
      child: ListTile(
        onTap: onTap,
        leading: CircleAvatar(
          child: Text('${squad['name']}'.characters.first.toUpperCase()),
        ),
        title: Text(squad['name'] as String? ?? ''),
        subtitle: Text(
          'Owner ${squad['owner_name']} · '
          '${squad['member_count']} member'
          '${squad['member_count'] == 1 ? '' : 's'}'
          '${squad['is_owner'] == true ? ' · you own it' : ''}',
        ),
        trailing: Wrap(
          spacing: 4,
          children: [
            if (pending > 0) Pill('$pending to approve'),
            if (open > 0) Pill('$open open'),
            if (unread > 0) Pill('$unread new'),
            const Icon(Icons.chevron_right_rounded),
          ],
        ),
      ),
    );
  }
}

class _SquadFormDialog extends StatefulWidget {
  final Map<String, dynamic>? existing;
  const _SquadFormDialog({this.existing});

  @override
  State<_SquadFormDialog> createState() => _SquadFormDialogState();
}

class _SquadFormDialogState extends State<_SquadFormDialog> {
  late final TextEditingController _nameCtrl;
  late final Set<String> _stats;
  bool _sending = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    final squad = widget.existing?['squad'] as Map?;
    _nameCtrl = TextEditingController(text: squad?['name'] as String? ?? '');
    final existing = _stringList(squad?['ranking_stats']);
    _stats = existing.isNotEmpty ? existing.toSet() : {'correct_answers'};
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final name = _nameCtrl.text.trim();
    if (name.isEmpty) {
      setState(() => _error = 'Enter a name for the squad.');
      return;
    }
    if (_stats.isEmpty) {
      setState(() => _error = 'Pick at least one ranking stat.');
      return;
    }
    final stats = _stats.toList();
    setState(() {
      _sending = true;
      _error = null;
    });
    try {
      final existing = widget.existing;
      final dynamic detail;
      if (existing == null) {
        detail = await ArenaClient.createSquad(name: name, rankingStats: stats);
      } else {
        final squad = existing['squad'] as Map;
        detail = await ArenaClient.updateSquad(
          squad['id'] as String,
          name: name,
          rankingStats: stats,
        );
      }
      if (mounted && detail is Map) {
        Navigator.pop(context, Map<String, dynamic>.from(detail));
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _sending = false;
          _error = arenaError(e);
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final editing = widget.existing != null;
    return AlertDialog(
      title: Text(editing ? 'Edit squad' : 'Create a squad'),
      content: SizedBox(
        width: 400,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TextField(
                controller: _nameCtrl,
                autofocus: true,
                maxLength: 60,
                decoration: const InputDecoration(labelText: 'Squad name'),
              ),
              const SizedBox(height: 6),
              Text(
                'Ranking stats (the owner picks what the board sorts by)',
                style: theme.textTheme.labelMedium,
              ),
              for (final entry in arenaStatLabels.entries)
                CheckboxListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: Text(entry.value),
                  value: _stats.contains(entry.key),
                  onChanged: _sending
                      ? null
                      : (on) => setState(() {
                          if (on == true) {
                            _stats.add(entry.key);
                          } else {
                            _stats.remove(entry.key);
                          }
                        }),
                ),
              if (!editing)
                Text(
                  'Up to 4 stats. Members can be added later with the '
                  'invite code.',
                  style: theme.textTheme.bodySmall,
                ),
              if (_error != null) ...[
                const SizedBox(height: 8),
                Text(
                  _error!,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.error,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _sending ? null : () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: _sending ? null : _save,
          child: Text(
            _sending
                ? 'Saving...'
                : editing
                ? 'Save changes'
                : 'Create',
          ),
        ),
      ],
    );
  }
}

class ArenaSquadDetailScreen extends StatefulWidget {
  final String squadId;
  final Map<String, dynamic>? initial;
  const ArenaSquadDetailScreen({
    super.key,
    required this.squadId,
    this.initial,
  });

  @override
  State<ArenaSquadDetailScreen> createState() => _ArenaSquadDetailScreenState();
}

class _ArenaSquadDetailScreenState extends State<ArenaSquadDetailScreen> {
  Map<String, dynamic>? _detail;
  Map<String, dynamic>? _challenges;
  Map<String, dynamic>? _board;
  Map<String, dynamic>? _status;
  String _period = 'week';
  String? _error;
  String? _actionError;
  bool _loading = false;
  bool _busy = false;
  Timer? _timer;
  ArenaRealtime? _rt;

  @override
  void initState() {
    super.initState();
    if (widget.initial != null) _detail = widget.initial;
    _load();
    _timer = Timer.periodic(
      const Duration(seconds: 10),
      (_) => _load(quiet: true),
    );
    final rt = ArenaRealtime([ArenaRealtime.squadChannel(widget.squadId)]);
    rt.onHint = (_, _) => _load(quiet: true);
    _rt = rt;
    rt.connect();
  }

  @override
  void dispose() {
    _timer?.cancel();
    _rt?.dispose();
    super.dispose();
  }

  Future<void> _load({bool quiet = false}) async {
    if (_loading) return;
    _loading = true;
    try {
      final results = await Future.wait([
        ArenaClient.squad(widget.squadId),
        ArenaClient.squadChallenges(widget.squadId),
        ArenaClient.squadBoard(widget.squadId, period: _period),
        ArenaClient.status(),
      ]);
      if (!mounted) return;
      setState(() {
        _detail = results[0];
        _challenges = results[1];
        _board = results[2];
        _status = results[3];
        _error = null;
      });
    } catch (e) {
      if (mounted && (!quiet || _detail == null)) {
        setState(() => _error = arenaError(e));
      }
    } finally {
      _loading = false;
    }
  }

  Future<void> _decide(String challengeId, bool approve) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _actionError = null;
    });
    try {
      await ArenaClient.decideChallenge(challengeId, approve: approve);
      if (!mounted) return;
      arenaSnack(
        context,
        approve ? 'Challenge approved and posted.' : 'Proposal declined.',
      );
      await _load();
    } catch (e) {
      if (mounted) setState(() => _actionError = arenaError(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _leave() async {
    final squad = _detail?['squad'] as Map?;
    final owner = squad?['is_owner'] == true;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Leave squad?'),
        content: Text(
          owner
              ? 'You own this squad. Ownership passes to the earliest '
                    'remaining member, or the squad is deleted if you were '
                    'the last one. Your squad challenge results are removed.'
              : 'Your squad challenge results and notices are removed when '
                    'you leave.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Stay'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Leave'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    try {
      await ArenaClient.leaveSquad(widget.squadId);
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) setState(() => _actionError = arenaError(e));
    }
  }

  Future<void> _edit() async {
    final detail = _detail;
    if (detail == null) return;
    final updated = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (_) => _SquadFormDialog(existing: detail),
    );
    if (updated != null) _load();
  }

  Future<void> _propose() async {
    final status = _status;
    final maxQ = (status?['max_questions'] as num? ?? 20).toInt();
    final result = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (_) => _ProposeDialog(
        maxQuestions: maxQ,
        isOwner: (_detail?['squad'] as Map?)?['is_owner'] == true,
      ),
    );
    if (result == null || !mounted) return;
    try {
      final posted = await ArenaClient.proposeChallenge(
        widget.squadId,
        topics: _stringList(result['topics']),
        questionCount: (result['question_count'] as num).toInt(),
        deadline: result['deadline'] as DateTime,
      );
      if (!mounted) return;
      arenaSnack(
        context,
        posted['status'] == 'open'
            ? 'Challenge posted to the squad.'
            : 'Proposal sent to the squad owner.',
      );
      _load();
    } catch (e) {
      if (mounted) arenaSnack(context, arenaError(e));
    }
  }

  Future<void> _setPeriod(String period) async {
    setState(() => _period = period);
    try {
      final board = await ArenaClient.squadBoard(
        widget.squadId,
        period: period,
      );
      if (mounted) setState(() => _board = board);
    } catch (e) {
      if (mounted) arenaSnack(context, arenaError(e));
    }
  }

  Future<void> _memberAction(Map member, String action) async {
    final uid = member['user_id'] as String? ?? '';
    final name = member['display_name'] as String? ?? 'Learner';
    if (action == 'block') {
      try {
        await ArenaClient.blockUser(uid);
        if (mounted) arenaSnack(context, 'Blocked $name.');
      } catch (e) {
        if (mounted) arenaSnack(context, arenaError(e));
      }
      return;
    }
    if (!mounted) return;
    await showArenaReportDialog(
      context,
      source: 'squad',
      sourceId: widget.squadId,
      userId: uid,
      displayName: name,
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final detail = _detail;
    final squad = detail?['squad'] as Map<String, dynamic>?;
    return Scaffold(
      appBar: AppBar(
        title: Text(squad == null ? 'Squad' : '${squad['name']}'),
        actions: [
          if (squad?['is_owner'] == true)
            IconButton(
              tooltip: 'Edit squad',
              onPressed: _edit,
              icon: const Icon(Icons.edit_rounded),
            ),
        ],
      ),
      body: detail == null
          ? Center(
              child: _error == null
                  ? const CircularProgressIndicator()
                  : Padding(
                      padding: const EdgeInsets.all(24),
                      child: Text(_error!, textAlign: TextAlign.center),
                    ),
            )
          : RefreshIndicator(
              onRefresh: _load,
              child: ListView(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
                children: [
                  if (_actionError != null)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Text(
                        _actionError!,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.error,
                        ),
                      ),
                    ),
                  _header(squad!),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: FilledButton.icon(
                          onPressed: _propose,
                          icon: Icon(
                            squad['is_owner'] == true
                                ? Icons.add_task_rounded
                                : Icons.lightbulb_outline_rounded,
                          ),
                          label: Text(
                            squad['is_owner'] == true
                                ? 'Post a challenge'
                                : 'Propose a challenge',
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      OutlinedButton(
                        onPressed: _leave,
                        child: const Text('Leave'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  _membersSection(detail),
                  ..._proposalSections(detail),
                  const SizedBox(height: 16),
                  _openChallenges(),
                  const SizedBox(height: 16),
                  _boardSection(),
                ],
              ),
            ),
    );
  }

  Widget _header(Map<String, dynamic> squad) {
    final theme = Theme.of(context);
    final stats = _stringList(squad['ranking_stats']);
    return GlossCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  '${squad['name']}',
                  style: theme.textTheme.headlineSmall,
                ),
              ),
              Pill(squad['is_owner'] == true ? 'You own it' : 'Member'),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            'Owner ${squad['owner_name']} · ${squad['member_count']} '
            'member${squad['member_count'] == 1 ? '' : 's'}',
            style: theme.textTheme.bodySmall,
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Text('Invite code: ', style: theme.textTheme.bodySmall),
              SelectableText(
                '${squad['invite_code']}',
                style: theme.textTheme.titleMedium?.copyWith(
                  letterSpacing: 2,
                  fontFamily: 'monospace',
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            'Ranked by: ${stats.map((s) => arenaStatLabels[s] ?? s).join(', ')}',
            style: theme.textTheme.bodySmall,
          ),
          const SizedBox(height: 2),
          Text(
            'Free accounts can join by code; challenges with premium '
            'questions need a paid owner.',
            style: theme.textTheme.bodySmall,
          ),
        ],
      ),
    );
  }

  Widget _membersSection(Map<String, dynamic> detail) {
    final theme = Theme.of(context);
    final members = (detail['members'] as List? ?? const []);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Members (${members.length})', style: theme.textTheme.titleMedium),
        const SizedBox(height: 6),
        Card(
          child: Column(
            children: [
              for (final m in members.whereType<Map>())
                ListTile(
                  leading: CircleAvatar(
                    child: Text(
                      '${m['display_name']}'.characters.first.toUpperCase(),
                    ),
                  ),
                  title: Text(
                    '${m['display_name']}'
                    '${m['is_you'] == true ? ' (you)' : ''}',
                  ),
                  subtitle: Text(m['role'] == 'owner' ? 'Owner' : 'Member'),
                  trailing: m['is_you'] == true
                      ? null
                      : PopupMenuButton<String>(
                          onSelected: (a) => _memberAction(m, a),
                          itemBuilder: (_) => const [
                            PopupMenuItem(value: 'block', child: Text('Block')),
                            PopupMenuItem(
                              value: 'report',
                              child: Text('Report'),
                            ),
                          ],
                        ),
                ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _proposalCard(Map<String, dynamic> c, {required bool ownerView}) {
    final theme = Theme.of(context);
    final deadline = parseArenaTime(c['deadline']);
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(_topicNames(c['topics']), style: theme.textTheme.titleSmall),
            const SizedBox(height: 4),
            Text(
              '${c['question_count']} questions · deadline ${arenaDate(deadline)}'
              '${c['proposed_by_name'] != null && '${c['proposed_by_name']}'.isNotEmpty ? ' · by ${c['proposed_by_name']}' : ''}',
              style: theme.textTheme.bodySmall,
            ),
            if (ownerView) ...[
              const SizedBox(height: 8),
              Row(
                children: [
                  FilledButton.tonal(
                    onPressed: _busy
                        ? null
                        : () => _decide(c['id'] as String, true),
                    child: const Text('Approve'),
                  ),
                  const SizedBox(width: 8),
                  OutlinedButton(
                    onPressed: _busy
                        ? null
                        : () => _decide(c['id'] as String, false),
                    child: const Text('Decline'),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  List<Widget> _proposalSections(Map<String, dynamic> detail) {
    final theme = Theme.of(context);
    final pending = (detail['pending_proposals'] as List? ?? const [])
        .whereType<Map>()
        .toList();
    final mine = (detail['my_pending'] as List? ?? const [])
        .whereType<Map>()
        .toList();
    final squad = detail['squad'] as Map<String, dynamic>;
    final owner = squad['is_owner'] == true;
    final children = <Widget>[];
    if (owner && pending.isNotEmpty) {
      children.addAll([
        const SizedBox(height: 16),
        Text(
          'Proposals to approve (${pending.length})',
          style: theme.textTheme.titleMedium,
        ),
        const SizedBox(height: 6),
        for (final c in pending)
          _proposalCard(Map<String, dynamic>.from(c), ownerView: true),
      ]);
    }
    if (!owner && mine.isNotEmpty) {
      children.addAll([
        const SizedBox(height: 16),
        Text(
          'Your pending proposals (${mine.length})',
          style: theme.textTheme.titleMedium,
        ),
        const SizedBox(height: 6),
        for (final c in mine)
          _proposalCard(Map<String, dynamic>.from(c), ownerView: false),
      ]);
    }
    return children;
  }

  Widget _openChallenges() {
    final theme = Theme.of(context);
    final open = ((_challenges?['open'] as List?) ?? const [])
        .whereType<Map>()
        .toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Open challenges (${open.length})',
          style: theme.textTheme.titleMedium,
        ),
        const SizedBox(height: 6),
        if (open.isEmpty)
          Text(
            'No open challenges right now.',
            style: theme.textTheme.bodySmall,
          )
        else
          for (final raw in open)
            Builder(
              builder: (context) {
                final c = Map<String, dynamic>.from(raw);
                final play = c['play'];
                final deadline = parseArenaTime(c['deadline']);
                final playStatus = play is Map ? play['status'] : null;
                return Card(
                  margin: const EdgeInsets.only(bottom: 8),
                  clipBehavior: Clip.antiAlias,
                  child: ListTile(
                    onTap: () async {
                      await Navigator.push(
                        context,
                        MaterialPageRoute<void>(
                          builder: (_) => ArenaChallengePlayScreen(
                            challengeId: c['id'] as String,
                            initialChallenge: c,
                          ),
                        ),
                      );
                      _load();
                    },
                    leading: Icon(
                      playStatus == 'finished'
                          ? Icons.emoji_events_rounded
                          : Icons.bolt_rounded,
                    ),
                    title: Text(_topicNames(c['topics'])),
                    subtitle: Text(
                      '${c['question_count']} questions · closes '
                      '${arenaDate(deadline)}'
                      '${c['uses_premium'] == true ? ' · premium questions' : ''}'
                      '${playStatus == 'finished'
                          ? ' · you scored ${play['score']}'
                          : playStatus == 'playing'
                          ? ' · in progress'
                          : ''}',
                    ),
                    trailing: Text(
                      playStatus == 'finished' ? 'Board' : 'Play',
                      style: theme.textTheme.labelLarge?.copyWith(
                        color: theme.colorScheme.primary,
                      ),
                    ),
                  ),
                );
              },
            ),
      ],
    );
  }

  Widget _boardSection() {
    final theme = Theme.of(context);
    final board = _board;
    final rows = ((board?['rows'] as List?) ?? const [])
        .whereType<Map>()
        .toList();
    final stats = _stringList(board?['ranking_stats']);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text('Leaderboard', style: theme.textTheme.titleMedium),
            ),
            SegmentedButton<String>(
              style: const ButtonStyle(visualDensity: VisualDensity.compact),
              segments: const [
                ButtonSegment(value: 'week', label: Text('Week')),
                ButtonSegment(value: 'month', label: Text('Month')),
                ButtonSegment(value: 'all', label: Text('All')),
              ],
              selected: {_period},
              onSelectionChanged: (v) => _setPeriod(v.first),
            ),
          ],
        ),
        const SizedBox(height: 4),
        Text(
          'Needs at least ${board?['min_answers'] ?? 10} answered questions '
          'for accuracy and average time. Times use '
          '${board?['timezone'] ?? 'Africa/Nairobi'}.',
          style: theme.textTheme.bodySmall,
        ),
        const SizedBox(height: 6),
        if (board == null)
          const Padding(
            padding: EdgeInsets.all(16),
            child: Center(child: CircularProgressIndicator()),
          )
        else if (rows.isEmpty)
          Text('No members to rank yet.', style: theme.textTheme.bodySmall)
        else
          Card(
            child: Column(
              children: [
                for (final row in rows)
                  Container(
                    color: row['is_you'] == true
                        ? theme.colorScheme.primary.withValues(alpha: 0.10)
                        : null,
                    child: ListTile(
                      leading: CircleAvatar(child: Text('${row['rank']}')),
                      title: Text(
                        '${row['display_name']}'
                        '${row['is_you'] == true ? ' (you)' : ''}',
                      ),
                      subtitle: Text(
                        stats
                            .map(
                              (s) =>
                                  '${arenaStatLabels[s] ?? s}: '
                                  '${arenaStatValue(s, row[s])}',
                            )
                            .join(' · '),
                      ),
                    ),
                  ),
              ],
            ),
          ),
      ],
    );
  }
}

class _ProposeDialog extends StatefulWidget {
  final int maxQuestions;
  final bool isOwner;
  const _ProposeDialog({required this.maxQuestions, required this.isOwner});

  @override
  State<_ProposeDialog> createState() => _ProposeDialogState();
}

class _ProposeDialogState extends State<_ProposeDialog> {
  ArenaTopicChoice? _choice;
  late int _count;
  int _days = 3;
  String? _error;

  @override
  void initState() {
    super.initState();
    _count = widget.maxQuestions >= 5 ? 5 : widget.maxQuestions;
  }

  Future<void> _pick() async {
    final picked = await showArenaTopicPicker(
      context,
      title: 'Challenge topics',
      allowUnits: false,
    );
    if (picked != null && mounted) setState(() => _choice = picked);
  }

  void _submit() {
    final choice = _choice;
    if (choice == null || choice.topics.isEmpty) {
      setState(() => _error = 'Choose at least one topic.');
      return;
    }
    final deadline = DateTime.now().toUtc().add(Duration(days: _days));
    Navigator.pop(context, {
      'topics': choice.topics,
      'question_count': _count,
      'deadline': deadline,
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final maxQ = widget.maxQuestions;
    return AlertDialog(
      title: const Text('New squad challenge'),
      content: SizedBox(
        width: 400,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              OutlinedButton.icon(
                onPressed: _pick,
                icon: const Icon(Icons.topic_outlined),
                label: Text(
                  _choice == null
                      ? 'Choose topics'
                      : '${_choice!.topics.length} topic'
                            '${_choice!.topics.length == 1 ? '' : 's'} selected',
                ),
              ),
              const SizedBox(height: 12),
              Text(
                'Questions: $_count (max $maxQ)',
                style: theme.textTheme.labelLarge,
              ),
              Slider(
                value: _count.clamp(1, maxQ).toDouble(),
                min: 1,
                max: maxQ.toDouble(),
                divisions: maxQ > 1 ? maxQ - 1 : null,
                label: '$_count',
                onChanged: (v) => setState(() => _count = v.round()),
              ),
              Text('Deadline', style: theme.textTheme.labelLarge),
              const SizedBox(height: 6),
              SegmentedButton<int>(
                segments: const [
                  ButtonSegment(value: 1, label: Text('1 day')),
                  ButtonSegment(value: 3, label: Text('3 days')),
                  ButtonSegment(value: 7, label: Text('7 days')),
                ],
                selected: {_days},
                onSelectionChanged: (v) => setState(() => _days = v.first),
              ),
              const SizedBox(height: 8),
              Text(
                'Closes ${arenaDate(DateTime.now().add(Duration(days: _days)))}. '
                'Members play at their own pace before the deadline. '
                '${widget.isOwner ? 'It is posted straight away.' : 'The owner must approve it before it opens.'}',
                style: theme.textTheme.bodySmall,
              ),
              if (_error != null) ...[
                const SizedBox(height: 8),
                Text(
                  _error!,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.error,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(onPressed: _submit, child: const Text('Submit')),
      ],
    );
  }
}
