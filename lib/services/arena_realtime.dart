/// Supabase Realtime private Broadcast subscriptions for Arena.
///
/// The API's refresh hints are broadcast on `arena:room:<uuid>`,
/// `arena:squad:<uuid>` and `arena:user:<uuid>`. Payloads never carry
/// questions, answer keys or scores: a hint only tells a screen to fetch
/// fresh state through [ArenaClient]. Screens also poll, so play keeps
/// working when the socket drops or Realtime is not reachable.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import 'account.dart';
import 'server_config.dart';

class ArenaRealtime {
  /// Tests turn this off so no real socket is opened.
  @visibleForTesting
  static bool enabled = true;

  static String roomChannel(String roomId) => 'arena:room:$roomId';
  static String squadChannel(String squadId) => 'arena:squad:$squadId';
  static String userChannel(String userId) => 'arena:user:$userId';

  final List<String> channels;
  void Function(String channel, Map<String, dynamic> payload)? onHint;
  void Function(bool connected)? onConnection;

  WebSocketChannel? _channel;
  StreamSubscription<dynamic>? _sub;
  Timer? _heartbeat;
  Timer? _reconnect;
  bool _disposed = false;
  bool _connected = false;
  int _ref = 0;

  ArenaRealtime(this.channels);

  Future<void> connect() async {
    if (!enabled || _disposed || channels.isEmpty) return;
    final token = await Account.instance.accessToken();
    if (token == null || _disposed) return;
    try {
      final base = ServerConfig.supabaseUrl
          .replaceFirst('https://', 'wss://')
          .replaceFirst('http://', 'ws://');
      final uri = Uri.parse(
        '$base/realtime/v1/websocket'
        '?apikey=${Uri.encodeQueryComponent(ServerConfig.supabaseKey)}'
        '&vsn=1.0.0',
      );
      final socket = WebSocketChannel.connect(uri);
      await socket.ready.timeout(const Duration(seconds: 10));
      if (_disposed) {
        await socket.sink.close();
        return;
      }
      _channel = socket;
      _sub = socket.stream.listen(
        (raw) => _onMessage(raw, token),
        onDone: _dropped,
        onError: (_) => _dropped(),
        cancelOnError: false,
      );
      _heartbeat?.cancel();
      _heartbeat = Timer.periodic(const Duration(seconds: 25), (_) {
        _send({
          'topic': 'phoenix',
          'event': 'heartbeat',
          'payload': {},
          'ref': _refString(),
        });
      });
      _joinAll(token);
    } catch (_) {
      _dropped();
    }
  }

  String _refString() => (_ref++).toString();

  void _send(Map<String, dynamic> message) {
    try {
      _channel?.sink.add(jsonEncode(message));
    } catch (_) {}
  }

  void _onMessage(dynamic raw, String token) {
    Map<String, dynamic> msg;
    try {
      final decoded = jsonDecode(
        raw is String ? raw : utf8.decode(raw as List<int>),
      );
      if (decoded is! Map) return;
      msg = Map<String, dynamic>.from(decoded);
    } catch (_) {
      return;
    }
    final event = msg['event'];
    final topic = msg['topic'];
    if (event == 'phx_reply' && topic is String) {
      if (topic.startsWith('realtime:')) {
        final payload = msg['payload'];
        if (payload is Map && payload['status'] == 'ok' && !_connected) {
          _connected = true;
          onConnection?.call(true);
        }
      }
      return;
    }
    if (event == 'broadcast' && topic is String) {
      final channel = topic.startsWith('realtime:')
          ? topic.substring('realtime:'.length)
          : topic;
      final payload = msg['payload'];
      final data = payload is Map && payload['payload'] is Map
          ? Map<String, dynamic>.from(payload['payload'] as Map)
          : <String, dynamic>{};
      onHint?.call(channel, data);
    }
  }

  void _joinAll(String token) {
    for (final channel in channels) {
      _send({
        'topic': 'realtime:$channel',
        'event': 'phx_join',
        'payload': {
          'config': {
            'broadcast': {'ack': false, 'self': false},
            'presence': {'enabled': false},
            'postgres_changes': <dynamic>[],
            'private': true,
          },
          'access_token': token,
        },
        'ref': _refString(),
      });
    }
  }

  void _dropped() {
    final wasConnected = _connected;
    _connected = false;
    if (wasConnected) onConnection?.call(false);
    _heartbeat?.cancel();
    _sub?.cancel();
    _sub = null;
    _channel = null;
    if (_disposed) return;
    _reconnect?.cancel();
    _reconnect = Timer(const Duration(seconds: 3), () {
      if (_disposed) return;
      connect();
    });
  }

  Future<void> dispose() async {
    _disposed = true;
    _heartbeat?.cancel();
    _reconnect?.cancel();
    await _sub?.cancel();
    try {
      await _channel?.sink.close();
    } catch (_) {}
    _channel = null;
  }

  /// Call after [connect] resolves to join every channel.
  Future<void> join() async {
    final token = await Account.instance.accessToken();
    if (token != null && !_disposed) _joinAll(token);
  }
}
