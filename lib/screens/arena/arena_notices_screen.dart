/// Squad notices inbox and the list of people the user has blocked.
library;

import 'package:material_ui/material_ui.dart';

import '../../services/arena_client.dart';
import '../../widgets/app_widgets.dart';
import 'arena_widgets.dart';

class ArenaNoticesScreen extends StatefulWidget {
  const ArenaNoticesScreen({super.key});

  @override
  State<ArenaNoticesScreen> createState() => _ArenaNoticesScreenState();
}

class _ArenaNoticesScreenState extends State<ArenaNoticesScreen> {
  List<dynamic> _notices = const [];
  int _unread = 0;
  bool _loading = true;
  bool _marking = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final raw = await ArenaClient.notices();
      if (!mounted) return;
      setState(() {
        _notices = raw['notices'] as List? ?? const [];
        _unread = (raw['unread'] as num? ?? 0).toInt();
        _error = null;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = arenaError(e);
        _loading = false;
      });
    }
  }

  Future<void> _markRead({String? id}) async {
    if (_marking) return;
    setState(() => _marking = true);
    try {
      final raw = await ArenaClient.readNotices(ids: id == null ? null : [id]);
      if (!mounted) return;
      setState(() {
        _unread = (raw['unread'] as num? ?? 0).toInt();
        _notices = _notices.map((n) {
          final map = Map<String, dynamic>.from(n as Map);
          if (id == null || map['id'] == id) {
            map['read_at'] ??= 'now';
            map['is_read'] = true;
          }
          return map;
        }).toList();
      });
    } catch (e) {
      if (mounted) arenaSnack(context, arenaError(e));
    } finally {
      if (mounted) setState(() => _marking = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: Text(_unread > 0 ? 'Notices ($_unread unread)' : 'Notices'),
        actions: [
          TextButton(
            onPressed: _unread == 0 || _marking ? null : () => _markRead(),
            child: const Text('Mark all read'),
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null && _notices.isEmpty
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Text(_error!, textAlign: TextAlign.center),
              ),
            )
          : RefreshIndicator(
              onRefresh: _load,
              child: _notices.isEmpty
                  ? ListView(
                      padding: const EdgeInsets.all(32),
                      children: [
                        Icon(
                          Icons.notifications_none_rounded,
                          size: 42,
                          color: theme.colorScheme.primary,
                        ),
                        const SizedBox(height: 10),
                        Text(
                          'No notices yet. When someone posts or decides a '
                          'squad challenge, it shows up here.',
                          textAlign: TextAlign.center,
                          style: theme.textTheme.bodySmall,
                        ),
                      ],
                    )
                  : ListView.builder(
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
                      itemCount: _notices.length,
                      itemBuilder: (context, i) {
                        final n = Map<String, dynamic>.from(_notices[i] as Map);
                        final read = n['is_read'] == true;
                        final rejected = n['kind'] == 'challenge_rejected';
                        final deadline = parseArenaTime(
                          n['challenge_deadline'],
                        );
                        return Card(
                          margin: const EdgeInsets.only(bottom: 8),
                          child: ListTile(
                            onTap: read || _marking
                                ? null
                                : () => _markRead(id: n['id'] as String?),
                            leading: CircleAvatar(
                              backgroundColor: read
                                  ? theme.colorScheme.surfaceContainerHigh
                                  : theme.colorScheme.primaryContainer,
                              child: Icon(
                                rejected
                                    ? Icons.close_rounded
                                    : Icons.bolt_rounded,
                              ),
                            ),
                            title: Text(
                              rejected
                                  ? 'Proposal declined'
                                  : 'New challenge in ${n['squad_name']}',
                            ),
                            subtitle: Text(
                              rejected
                                  ? '${n['squad_name']} did not approve '
                                        'your proposal.'
                                  : 'Posted in ${n['squad_name']}'
                                        '${deadline != null ? ' · closes ${arenaDate(deadline)}' : ''}',
                            ),
                            trailing: read
                                ? null
                                : Pill('New', color: theme.colorScheme.primary),
                          ),
                        );
                      },
                    ),
            ),
    );
  }
}

class ArenaBlocksScreen extends StatefulWidget {
  const ArenaBlocksScreen({super.key});

  @override
  State<ArenaBlocksScreen> createState() => _ArenaBlocksScreenState();
}

class _ArenaBlocksScreenState extends State<ArenaBlocksScreen> {
  List<dynamic> _blocks = const [];
  bool _loading = true;
  String? _error;
  final Set<String> _removing = {};

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final raw = await ArenaClient.blocks();
      if (!mounted) return;
      setState(() {
        _blocks = raw['blocks'] as List? ?? const [];
        _error = null;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = arenaError(e);
        _loading = false;
      });
    }
  }

  Future<void> _unblock(String userId) async {
    setState(() => _removing.add(userId));
    try {
      await ArenaClient.unblockUser(userId);
      if (!mounted) return;
      setState(() {
        _blocks = _blocks
            .where((b) => (b as Map)['user_id'] != userId)
            .toList();
      });
    } catch (e) {
      if (mounted) arenaSnack(context, arenaError(e));
    } finally {
      if (mounted) setState(() => _removing.remove(userId));
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('Blocked players')),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null && _blocks.isEmpty
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Text(_error!, textAlign: TextAlign.center),
              ),
            )
          : RefreshIndicator(
              onRefresh: _load,
              child: _blocks.isEmpty
                  ? ListView(
                      padding: const EdgeInsets.all(32),
                      children: [
                        Icon(
                          Icons.block_rounded,
                          size: 42,
                          color: theme.colorScheme.primary,
                        ),
                        const SizedBox(height: 10),
                        Text(
                          'You have not blocked anyone. Block someone from '
                          'a room or squad member menu.',
                          textAlign: TextAlign.center,
                          style: theme.textTheme.bodySmall,
                        ),
                      ],
                    )
                  : ListView.builder(
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
                      itemCount: _blocks.length,
                      itemBuilder: (context, i) {
                        final b = Map<String, dynamic>.from(_blocks[i] as Map);
                        final uid = b['user_id'] as String;
                        return Card(
                          margin: const EdgeInsets.only(bottom: 8),
                          child: ListTile(
                            leading: CircleAvatar(
                              child: Text(
                                '${b['display_name']}'.characters.first
                                    .toUpperCase(),
                              ),
                            ),
                            title: Text('${b['display_name']}'),
                            subtitle: Text(
                              'Blocked ${arenaDate(parseArenaTime(b['created_at']))}',
                            ),
                            trailing: OutlinedButton(
                              onPressed: _removing.contains(uid)
                                  ? null
                                  : () => _unblock(uid),
                              child: const Text('Unblock'),
                            ),
                          ),
                        );
                      },
                    ),
            ),
    );
  }
}
