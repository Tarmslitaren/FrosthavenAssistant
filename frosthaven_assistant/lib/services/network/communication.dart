import 'dart:convert';
import 'dart:developer';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../service_locator.dart';
import 'connection.dart';

/// Typed envelope for state-sync messages sent between server and clients.
///
/// The inner content (between `S3nD:` and `[EOM]`) is a JSON object:
/// `{"i": index, "d": "description", "e": {event_object}, "s": "gamestate"}`
class StateEnvelope {
  // ignore: prefer-match-file-name, file contains multiple communication types
  final int index;
  final String description;

  /// The event serialised as a JSON string (e.g. `'{"type":"none"}'`).
  final String eventJson;
  final String state;

  /// The full list of action names, oldest first, when the sender includes
  /// it (on connect and on resync). Lets a client show named undo/redo and
  /// the action log. Older senders omit it and older receivers ignore it.
  final List<String>? history;

  /// Host to client: the host's revision of the game after this message. It
  /// goes up on every change (action, undo, redo), so unlike [index] it tells
  /// an undo followed by a new action apart from the state before them.
  /// Optional; older hosts don't send it.
  final int? revision;

  /// Client to host: the last [revision] this client received, i.e. the game
  /// its action was made on. Lets the host refuse an action made on a game
  /// that has since changed. Optional; older clients don't send it.
  final int? base;

  /// Client to host: a number the client gives each action it sends, going
  /// up. The host echoes it in a Mismatch, so the client can tell a resync
  /// answering an earlier action (overtaken by a later one it has sent since,
  /// which gets its own answer) from one answering its latest. Optional.
  final int? seq;

  const StateEnvelope({
    required this.index,
    required this.description,
    required this.eventJson,
    required this.state,
    this.history,
    this.revision,
    this.base,
    this.seq,
  });

  /// Encodes this envelope as a JSON string ready to be wrapped in `S3nD:/[EOM]`.
  String encode() => jsonEncode({
        'i': index,
        'd': description,
        'e': jsonDecode(eventJson),
        's': state,
        if (history != null) 'h': history,
        if (revision != null) 'v': revision,
        if (base != null) 'b': base,
        if (seq != null) 'q': seq,
      });

  /// Attempts to decode [content] as a [StateEnvelope].
  /// Returns `null` if [content] is not in the new JSON format.
  static StateEnvelope? tryDecode(String content) {
    if (!content.startsWith('{')) return null;
    try {
      final map = jsonDecode(content) as Map<String, dynamic>;
      return StateEnvelope(
        index: map['i'] as int,
        description: map['d'] as String,
        eventJson: jsonEncode(map['e'] as Object),
        state: map['s'] as String,
        history: (map['h'] as List<dynamic>?)?.cast<String>(),
        revision: map['v'] as int?,
        base: map['b'] as int?,
        seq: map['q'] as int?,
      );
    } catch (_) {
      return null;
    }
  }
}

class Communication {
  static const beginning = "S3nD:";
  static const end = "[EOM]";
  final Connection _connection;

  Communication({Connection? connection})
      : _connection = connection ?? getIt<Connection>();

  // TODO: Need to test this somehow, or refactor altogether.
  // If testing, then better to verify assigned functions are being called on specific actions, rather than verify mock socket assignments.
  void listen(
      Function(Uint8List) onData, Function? onError, Function()? onDone) {
    final sockets = _connection.getAll();
    for (final socket in sockets) {
      socket.listen(onData, onError: onError, onDone: onDone);
    }
  }

  void sendToAllExcept(Socket client, String data) {
    // Snapshot the list: _writeToSocket may remove a dead socket from
    // _connection, which would corrupt iteration over the live internal list.
    final sockets = List.of(_connection.getAll());
    for (final socket in sockets) {
      // Compare both address AND port: multiple clients from the same host
      // (e.g. all on loopback in tests, or same-device multi-window) share the
      // same remoteAddress but have distinct remotePort values.
      // Accessing remoteAddress/remotePort throws SocketException if the socket
      // was closed between the snapshot and this iteration — treat it as dead.
      bool isOther;
      try {
        isOther = socket.remoteAddress != client.remoteAddress ||
            socket.remotePort != client.remotePort;
      } on SocketException catch (e) {
        log('Removing dead socket in sendToAllExcept: $e');
        _connection.remove(socket);
        continue;
      } on OSError catch (e) {
        log('Removing dead socket in sendToAllExcept (OSError): $e');
        _connection.remove(socket);
        continue;
      }
      if (isOther) sendTo(socket, data);
    }
  }

  void sendTo(Socket? socket, String data) {
    assert(
        socket != null, 'sendTo called with a null socket — message dropped');
    if (socket == null) {
      debugPrint('Communication.sendTo: null socket, message dropped: "$data"');
      return;
    }
    _writeToSocket(socket, _composeMessageFrom(data));
  }

  void sendToAll(String data) {
    final message = _composeMessageFrom(data);
    // Snapshot: _writeToSocket may remove a dead socket from _connection mid-loop.
    final sockets = List.of(_connection.getAll());
    for (final socket in sockets) {
      _writeToSocket(socket, message);
    }
  }

  void _writeToSocket(Socket socket, String message) {
    try {
      socket.write(message);
    } on SocketException catch (e) {
      // EPIPE (errno 32) and similar write errors mean the remote end closed
      // before we noticed. Remove the dead socket so future sends skip it.
      log('Write failed, removing dead socket: $e');
      _connection.remove(socket);
    } on OSError catch (e) {
      // Same as above but surfaced as OSError on iOS/macOS.
      log('Write failed, removing dead socket (OSError): $e');
      _connection.remove(socket);
    }
  }

  String dataFrom(String message) {
    final valid = isValid(message);
    return valid
        ? message.substring(beginning.length, message.length - end.length)
        : "";
  }

  bool isValid(String message) {
    return message.startsWith(beginning) && message.endsWith(end);
  }

  String _composeMessageFrom(String data) {
    return "$beginning$data$end";
  }
}
