/// A live Challenge room: lobby with its 6-character code, then the
/// shared live question with a server-timed countdown, then the ranked
/// leaderboard. State is fetched from the API and refreshed by Realtime
/// hints plus a light poll, so a dropped connection recovers on its own.
library;

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../services/arena_client.dart';
import '../../services/arena_realtime.dart';
import '../../theme/app_theme.dart';
import '../../widgets/app_widgets.dart';
import '../../widgets/question_image.dart';
import 'arena_widgets.dart';

class ArenaRoomScreen extends StatefulWidget {
  final String roomId;
  final Map<String, dynamic>? initial;
  const ArenaRoomScreen({super.key, required this.roomId, this.initial});

  @override
  State<ArenaRoomScreen> createState() => _ArenaRoomScreenState();
}

class _ArenaRoomScreenState extends State<ArenaRoomScreen> {
  Map<String, dynamic>? _state;
  String? _error;
  String? _actionError;
  bool _loading = false;
  bool _busy = false;
  bool _dead = false;
  int _ticks = 0;
  Timer? _timer;
  ArenaRealtime? _realtime;
  Duration _clockOffset = Duration.zero;
  int? _shownPosition;
  String? _shownQuestionId;

  // Answer form for the live question.
  String? _selectedOption;
  final TextEditingController _answerCtrl = TextEditingController();
  final Map<String, String> _clientIds = {};
  Map<String, dynamic>? _lastResult;

  @override
  void initState() {
    super.initState();
    final initial = widget.initial;
    if (initial != null) _adopt(initial);
    _load();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      _ticks++;
      setState(() {});
      if (_ticks % 2 == 0 && !_dead) _load();
    });
    _startRealtime();
  }

  Future<void> _startRealtime() async {
    final rt = ArenaRealtime([ArenaRealtime.roomChannel(widget.roomId)]);
    rt.onHint = (_, _) => _load();
    _realtime = rt;
    await rt.connect();
  }

  @override
  void dispose() {
    _timer?.cancel();
    _realtime?.dispose();
    _answerCtrl.dispose();
    super.dispose();
  }

  void _adopt(Map<String, dynamic> raw) {
    final state = Map<String, dynamic>.from(raw);
    final serverTime = parseArenaTime(state['room']?['server_time']);
    if (serverTime != null) {
      _clockOffset = serverTime.difference(DateTime.now().toUtc());
    }
    _state = state;
    final room = state['room'] as Map?;
    final pos = room?['current_index'];
    final question = state['question'] as Map?;
    final qid = question?['id'] as String?;
    if (pos != _shownPosition || qid != _shownQuestionId) {
      _shownPosition = pos is int ? pos : null;
      _shownQuestionId = qid;
      _selectedOption = null;
      _answerCtrl.clear();
      _lastResult = null;
    }
    if (state['your_answer'] is Map && pos is int) {
      _lastResult = Map<String, dynamic>.from(state['your_answer'] as Map);
    }
  }

  Future<void> _load() async {
    if (_loading || _dead) return;
    _loading = true;
    try {
      final raw = await ArenaClient.room(widget.roomId);
      if (!mounted) return;
      setState(() {
        _error = null;
        _adopt(raw);
      });
    } catch (e) {
      if (!mounted) return;
      final msg = arenaError(e);
      setState(() => _error = msg);
      // Not a member any more (or room vanished): stop polling.
      if (msg.toLowerCase().contains('not in this room') ||
          msg.toLowerCase().contains('no such room')) {
        _dead = true;
      }
    } finally {
      _loading = false;
    }
  }

  DateTime _serverNow() => DateTime.now().toUtc().add(_clockOffset);

  int _remainingMs(Map<String, dynamic> room) {
    final deadline = parseArenaTime(room['question_deadline']);
    if (deadline == null) return 0;
    return deadline.difference(_serverNow()).inMilliseconds;
  }

  Future<void> _start() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _actionError = null;
    });
    try {
      final raw = await ArenaClient.startRoom(widget.roomId);
      if (!mounted) return;
      setState(() => _adopt(raw));
    } catch (e) {
      if (mounted) setState(() => _actionError = arenaError(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _playerAction(Map p, String action) async {
    final uid = p['user_id'] as String? ?? '';
    final name = p['display_name'] as String? ?? 'Learner';
    if (action == 'block') {
      try {
        await ArenaClient.blockUser(uid);
        if (mounted) arenaSnack(context, 'Blocked $name.');
      } catch (e) {
        if (mounted) arenaSnack(context, arenaError(e));
      }
      return;
    }
    await showArenaReportDialog(
      context,
      source: 'room',
      sourceId: widget.roomId,
      userId: uid,
      displayName: name,
    );
  }

  Future<void> _leave() async {
    final room = _state?['room'] as Map?;
    final host = room?['is_host'] == true;
    final status = room?['status'];
    if (host && (status == 'lobby' || status == 'playing')) {
      final go = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('End the room?'),
          content: const Text(
            'If you leave as the host, everyone in the room is sent back. '
            'This cannot be undone.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Stay'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('End & leave'),
            ),
          ],
        ),
      );
      if (go != true) return;
    }
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await ArenaClient.leaveRoom(widget.roomId);
      if (mounted) Navigator.pop(context);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _actionError = arenaError(e);
      });
    }
  }

  Future<void> _submitAnswer(Map<String, dynamic> question) async {
    if (_busy) return;
    final qid = question['id'] as String;
    final type = question['type'] as String? ?? 'saq';
    final answer = type == 'mcq'
        ? (_selectedOption ?? '')
        : _answerCtrl.text.trim();
    if (answer.isEmpty) {
      arenaSnack(context, 'Choose or type an answer first.');
      return;
    }
    final clientId = _clientIds.putIfAbsent(qid, newArenaId);
    setState(() {
      _busy = true;
      _actionError = null;
    });
    try {
      final raw = await ArenaClient.answerRoom(
        widget.roomId,
        questionId: qid,
        answer: answer,
        clientAnswerId: clientId,
      );
      if (!mounted) return;
      final answerResult = raw['answer'];
      setState(() {
        if (answerResult is Map) {
          _lastResult = Map<String, dynamic>.from(answerResult);
        }
      });
      await _load();
      // A question ended (deadline passed): refresh straight away.
      if (_lastResult == null) _load();
    } catch (e) {
      if (!mounted) return;
      final msg = arenaError(e);
      setState(() => _actionError = msg);
      arenaSnack(context, msg);
      // The next question may already be live.
      _load();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final room = _state?['room'] as Map<String, dynamic>?;
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: Text(room == null ? 'Live room' : 'Room ${room['code']}'),
        actions: [
          if (room != null)
            TextButton(
              onPressed: _busy ? null : _leave,
              child: Text(
                room['status'] == 'lobby' || room['status'] == 'playing'
                    ? 'Leave'
                    : 'Close',
              ),
            ),
        ],
      ),
      body: _state == null
          ? Center(
              child: _error == null
                  ? const CircularProgressIndicator()
                  : _ErrorCard(message: _error!, onRetry: _dead ? null : _load),
            )
          : RefreshIndicator(
              onRefresh: _load,
              child: ListView(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
                children: [
                  if (_error != null && !_dead)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: Text(
                        'Connection hiccup: $_error',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.error,
                        ),
                      ),
                    ),
                  if (_actionError != null)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: Text(
                        _actionError!,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.error,
                        ),
                      ),
                    ),
                  ..._buildRoom(room!),
                ],
              ),
            ),
    );
  }

  List<Widget> _buildRoom(Map<String, dynamic> room) {
    final status = room['status'] as String? ?? 'lobby';
    if (status == 'lobby') return _lobby(room);
    if (status == 'playing') return _playing(room);
    return _ended(room);
  }

  List<Widget> _lobby(Map<String, dynamic> room) {
    final theme = Theme.of(context);
    final players = (_state!['players'] as List? ?? const []);
    final isHost = room['is_host'] == true;
    final code = room['code'] as String? ?? '';
    return [
      GlossCard(
        child: Column(
          children: [
            Text('Room code', style: theme.textTheme.labelLarge),
            const SizedBox(height: 8),
            SelectableText(
              code,
              style: theme.textTheme.displayMedium?.copyWith(
                letterSpacing: 8,
                fontWeight: FontWeight.w700,
                fontFamily: 'monospace',
              ),
            ),
            const SizedBox(height: 8),
            Text(
              'Share this code. Friends join from Arena > Challenge.',
              textAlign: TextAlign.center,
              style: theme.textTheme.bodySmall,
            ),
            const SizedBox(height: 14),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              alignment: WrapAlignment.center,
              children: [
                Pill('${room['question_count']} questions'),
                Pill('${room['seconds_per_question']}s each'),
                Pill(
                  room['reveal_mode'] == 'end'
                      ? 'Reveal at end'
                      : 'Reveal each',
                ),
                if (room['uses_premium'] == true)
                  const Pill('Premium questions'),
              ],
            ),
          ],
        ),
      ),
      const SizedBox(height: 14),
      Text('Players (${players.length})', style: theme.textTheme.titleMedium),
      const SizedBox(height: 6),
      Card(
        child: Column(
          children: [
            for (final p in players)
              ListTile(
                leading: CircleAvatar(
                  child: Text(
                    ((p['display_name'] as String?) ?? 'L').characters.first
                        .toUpperCase(),
                  ),
                ),
                title: Text(
                  '${p['display_name']}'
                  '${p['is_you'] == true ? ' (you)' : ''}',
                ),
                subtitle: p['left'] == true ? const Text('Left') : null,
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (p['is_host'] == true) const Pill('Host'),
                    if (p['is_you'] != true)
                      PopupMenuButton<String>(
                        onSelected: (action) => _playerAction(p, action),
                        itemBuilder: (_) => const [
                          PopupMenuItem(value: 'block', child: Text('Block')),
                          PopupMenuItem(value: 'report', child: Text('Report')),
                        ],
                      ),
                  ],
                ),
              ),
          ],
        ),
      ),
      const SizedBox(height: 16),
      if (isHost)
        PrimaryButton(
          label: _busy ? 'Starting...' : 'Start room',
          icon: Icons.play_arrow_rounded,
          onPressed: _busy ? null : _start,
        )
      else
        Center(
          child: Text(
            'Waiting for the host to start...',
            style: theme.textTheme.bodyMedium,
          ),
        ),
      const SizedBox(height: 8),
      Center(
        child: Text(
          'The room closes if everyone leaves it waiting.',
          style: theme.textTheme.bodySmall,
        ),
      ),
    ];
  }

  List<Widget> _playing(Map<String, dynamic> room) {
    final theme = Theme.of(context);
    final players = (_state!['players'] as List? ?? const []);
    final answered = players.where((p) => p['answered_current'] == true).length;
    final activePlayers = players.where((p) => p['left'] != true).length;
    final position = room['current_index'] as int? ?? 1;
    final count = room['question_count'] as int? ?? 1;
    final remaining = _remainingMs(room);
    final secondsLeft = (remaining / 1000).ceil().clamp(0, 999);
    final question = _state!['question'];
    final result = _state!['your_answer'] ?? _lastResult;

    final children = <Widget>[
      Row(
        children: [
          Expanded(
            child: Text(
              'Question $position of $count',
              style: theme.textTheme.titleMedium,
            ),
          ),
          Pill(
            '$secondsLeft s',
            color: secondsLeft <= 5
                ? theme.colorScheme.error
                : theme.colorScheme.primary,
          ),
        ],
      ),
      const SizedBox(height: 6),
      LinearProgressIndicator(
        value: count == 0 ? 0 : position / count,
        borderRadius: BorderRadius.circular(8),
      ),
      const SizedBox(height: 4),
      Text(
        '$answered of $activePlayers players answered',
        style: theme.textTheme.bodySmall,
      ),
      const SizedBox(height: 12),
    ];

    if (result is Map) {
      final hasVerdict = result['correct'] != null;
      final correct = result['correct'] == true;
      children.add(
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (!hasVerdict) ...[
                  Row(
                    children: [
                      Icon(
                        Icons.check_circle_outline_rounded,
                        color: theme.colorScheme.primary,
                      ),
                      const SizedBox(width: 8),
                      const Expanded(child: Text('Answer submitted')),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'Answers and scores reveal when the room ends. '
                    'Keep an eye on the clock for the next question.',
                    style: theme.textTheme.bodySmall,
                  ),
                ] else ...[
                  Wrap(
                    spacing: 10,
                    runSpacing: 6,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    alignment: WrapAlignment.spaceBetween,
                    children: [
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            correct
                                ? Icons.check_circle_rounded
                                : Icons.cancel_rounded,
                            color: correct
                                ? AppColors.success
                                : theme.colorScheme.error,
                          ),
                          const SizedBox(width: 8),
                          Text(
                            correct ? 'Correct!' : 'Not quite',
                            style: theme.textTheme.titleMedium,
                          ),
                        ],
                      ),
                      if (result['points'] != null)
                        Pill(
                          '+${result['points']} pts'
                          '${result['elapsed_ms'] != null ? ' · ${arenaTime((result['elapsed_ms'] as num).toInt())}' : ''}',
                        ),
                    ],
                  ),
                  if (!correct &&
                      result['correct_answer'] != null &&
                      (result['correct_answer'] as String).isNotEmpty) ...[
                    const SizedBox(height: 10),
                    Text(
                      'Answer: ${result['correct_answer']}',
                      style: theme.textTheme.bodyMedium,
                    ),
                  ],
                  if (result['explanation'] != null &&
                      (result['explanation'] as String).isNotEmpty) ...[
                    const SizedBox(height: 6),
                    Text(
                      result['explanation'] as String,
                      style: theme.textTheme.bodySmall,
                    ),
                  ],
                ],
                const SizedBox(height: 10),
                Text(
                  'The next question appears automatically when the timer '
                  'runs out.',
                  style: theme.textTheme.bodySmall,
                ),
              ],
            ),
          ),
        ),
      );
    } else if (question is Map) {
      final qmap = Map<String, dynamic>.from(question);
      final type = qmap['type'] as String? ?? 'saq';
      final options = (qmap['options'] as List? ?? const [])
          .whereType<String>()
          .toList();
      final imagePath = qmap['image_path'] as String? ?? '';
      children.addAll([
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  qmap['text'] as String? ?? '',
                  style: theme.textTheme.titleLarge,
                ),
                if (imagePath.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  QuestionImage(imagePath, maxHeight: 200),
                ],
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),
        if (type == 'mcq')
          Card(
            child: Column(
              children: [
                for (final option in options)
                  ListTile(
                    selected: _selectedOption == option,
                    leading: Icon(
                      _selectedOption == option
                          ? Icons.radio_button_checked_rounded
                          : Icons.radio_button_off_rounded,
                    ),
                    title: Text(option),
                    onTap: _busy
                        ? null
                        : () => setState(() => _selectedOption = option),
                  ),
              ],
            ),
          )
        else
          TextField(
            controller: _answerCtrl,
            enabled: !_busy,
            minLines: 1,
            maxLines: 3,
            maxLength: 1000,
            textCapitalization: TextCapitalization.sentences,
            decoration: const InputDecoration(
              labelText: 'Your answer',
              hintText: 'Type your answer',
            ),
            onSubmitted: (_) => _submitAnswer(qmap),
          ),
        const SizedBox(height: 12),
        PrimaryButton(
          label: _busy ? 'Sending...' : 'Submit answer',
          icon: Icons.send_rounded,
          onPressed: _busy ? null : () => _submitAnswer(qmap),
        ),
        const SizedBox(height: 8),
        Text(
          'Answers are timed by the server. ${room['seconds_per_question']}s '
          'per question.',
          textAlign: TextAlign.center,
          style: theme.textTheme.bodySmall,
        ),
      ]);
    } else {
      children.add(
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 32),
          child: Center(
            child: Column(
              children: [
                const CircularProgressIndicator(),
                const SizedBox(height: 12),
                Text(
                  'Getting the question ready...',
                  style: theme.textTheme.bodyMedium,
                ),
              ],
            ),
          ),
        ),
      );
    }
    return children;
  }

  List<Widget> _ended(Map<String, dynamic> room) {
    final theme = Theme.of(context);
    final status = room['status'] as String?;
    final results = (_state!['results'] as List? ?? const []);
    final message = switch (status) {
      'cancelled' => 'The host left, so this room was cancelled.',
      'expired' => 'This room expired before it started.',
      _ => 'Room finished',
    };
    return [
      GlossCard(
        child: Column(
          children: [
            Icon(
              status == 'finished'
                  ? Icons.emoji_events_rounded
                  : Icons.event_busy_rounded,
              size: 42,
              color: theme.colorScheme.primary,
            ),
            const SizedBox(height: 8),
            Text(
              status == 'finished' ? 'Final leaderboard' : message,
              style: theme.textTheme.titleLarge,
              textAlign: TextAlign.center,
            ),
            if (status == 'finished') ...[
              const SizedBox(height: 4),
              Text(
                '${room['question_count']} questions · '
                '${room['seconds_per_question']}s each',
                style: theme.textTheme.bodySmall,
              ),
            ],
          ],
        ),
      ),
      const SizedBox(height: 12),
      if (results.isNotEmpty)
        Card(
          child: Column(
            children: [
              for (final r in results)
                ListTile(
                  leading: CircleAvatar(child: Text('${r['rank']}')),
                  title: Text(
                    '${r['display_name']}'
                    '${r['is_you'] == true ? ' (you)' : ''}',
                  ),
                  subtitle: Text(
                    '${r['correct_count']} correct of '
                    '${r['answered_count']} answered'
                    '${(r['total_time_ms'] as num? ?? 0) > 0 ? ' · ${arenaTime((r['total_time_ms'] as num).toInt())}' : ''}',
                  ),
                  trailing: Text(
                    '${r['score']}',
                    style: theme.textTheme.titleLarge,
                  ),
                ),
            ],
          ),
        ),
      if (results.isEmpty)
        Padding(
          padding: const EdgeInsets.all(16),
          child: Text(
            'No scores were recorded for this room.',
            textAlign: TextAlign.center,
            style: theme.textTheme.bodySmall,
          ),
        ),
      const SizedBox(height: 16),
      Row(
        children: [
          Expanded(
            child: OutlinedButton(
              onPressed: _busy ? null : _leave,
              child: const Text('Leave room'),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: FilledButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Back to Arena'),
            ),
          ),
        ],
      ),
    ];
  }
}

class _ErrorCard extends StatelessWidget {
  final String message;
  final VoidCallback? onRetry;
  const _ErrorCard({required this.message, this.onRetry});

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.all(24),
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        const Icon(Icons.wifi_off_rounded, size: 36),
        const SizedBox(height: 10),
        Text(message, textAlign: TextAlign.center),
        if (onRetry != null) ...[
          const SizedBox(height: 12),
          FilledButton(onPressed: onRetry, child: const Text('Try again')),
        ],
      ],
    ),
  );
}
