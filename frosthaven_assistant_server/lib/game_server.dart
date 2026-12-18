
import 'dart:convert';
import 'dart:developer';
import 'dart:io';
import 'dart:typed_data';

class StateUpdateMessage {
  String indexString = "";
  String description = "";
  String eventJson = '{"type":"none"}';
  String data = "";
  int index = 0;
  /// The host revision the client's action was made on ('b'); null from
  /// clients that don't send it.
  int? base;
  /// The client's number for this action ('q'), echoed in a Mismatch.
  int? seq;
}

abstract class GameServer {

  /// Wire-protocol version. Increment this ONLY when the message format itself
  /// changes (e.g. envelope fields added/removed). Game-data additions (new
  /// classes, campaigns) must NOT bump this number.
  static const int protocolVersion = 1;

  // Sockets rejected for version mismatch.  Checked in onDone so that
  // "Client left." does not overwrite the rejection message.
  final Set<Socket> _rejectedClients = {};

  ServerSocket? _serverSocket;
  ServerSocket? get serverSocket {
    return _serverSocket;
  }
  set serverSocket(ServerSocket? value){
    _serverSocket = value;
  }

  bool _serverEnabled = false;
  bool get serverEnabled {
    return _serverEnabled;
  }
  set serverEnabled(bool value){
    _serverEnabled = value;
  }


  void resetState();
  void undoState();
  void redoState();
  void updateStateFromMessage(StateUpdateMessage message, Socket client);

  void setNetworkMessage(String data);
  void send(String data);
  String currentStateMessage(String commandDescription);
  Future<String> getConnectToIP();

  void sendPing();
  void addClientConnection(Socket client);
  void removeClientConnection(Socket client);
  void removeAllClientConnections();
  void sendToOnly(String data, Socket client);
  void sendToOthers(String data, Socket client);
  void sendInitResponse(Socket client);


  /// Encodes a state message as a JSON envelope.
  ///
  /// [eventJson] must be a valid JSON string (e.g. `'{"type":"none"}'`).
  static String encodeStateEnvelope({
    required int index,
    required String description,
    required String eventJson,
    required String state,
  }) {
    return jsonEncode({
      'i': index,
      'd': description,
      'e': jsonDecode(eventJson),
      's': state,
    });
  }

  /// Tries to decode [content] as a JSON envelope.
  /// Returns `null` if it is not in the new format.
  static StateUpdateMessage? tryDecodeStateEnvelope(String content) {
    if (!content.startsWith('{')) return null;
    try {
      final map = jsonDecode(content) as Map<String, dynamic>;
      final result = StateUpdateMessage();
      result.index = map['i'] as int;
      result.indexString = result.index.toString();
      result.description = map['d'] as String;
      result.eventJson = jsonEncode(map['e'] as Object);
      result.data = map['s'] as String;
      final Object? base = map['b'];
      if (base is int) result.base = base;
      final Object? seq = map['q'];
      if (seq is int) result.seq = seq;
      return result;
    } catch (_) {
      return null;
    }
  }


  // Where the listener was bound, so [reopenListener] can bind it again.
  String? _listenIp;
  int? _listenPort;

  Future<void> startServerInternal(String ip, int port) async {
    try {
      serverSocket = await ServerSocket.bind(ip, port);
      serverEnabled = true;
      final ServerSocket server = serverSocket!;
      _listenIp = ip;
      _listenPort = server.port;
      String connectTo = await getConnectToIP();
      String info =
          'Server Online: IP: $connectTo, Port: ${server.port.toString()}';
      log(info);
      setNetworkMessage(info);
      resetState();
      send(currentStateMessage(""));
      var subscriptions = server.listen((Socket client) {
        handleConnection(client);
      }, onError: (e) {
        log('Server error: $e');
        setNetworkMessage('Server error: ${e.toString()}');
      });
      sendPing();
      await subscriptions.asFuture();
    } catch (error) {
      log('Server error: $error');
      setNetworkMessage('Server error: ${error.toString()}');
    }
  }

  /// Replaces the listening socket with a fresh one on the same address and
  /// port, keeping the game state, undo history and every connected client.
  ///
  /// For when the app returns from being suspended: iOS may reclaim a
  /// suspended app's listening socket, leaving a server that still looks
  /// online but accepts no one. Clients that lost their connection meanwhile
  /// reconnect on their own once the port is open again.
  Future<void> reopenListener() async {
    final String? ip = _listenIp;
    final int? port = _listenPort;
    if (!serverEnabled || serverSocket == null || ip == null || port == null) {
      return;
    }
    final ServerSocket old = serverSocket!;
    serverSocket = null;
    try {
      await old.close();
    } catch (error) {
      log('Closing old listener failed (expected if reclaimed): $error');
    }
    try {
      final ServerSocket server = await ServerSocket.bind(ip, port);
      if (!serverEnabled) {
        // Stopped while we were rebinding.
        await server.close();
        return;
      }
      serverSocket = server;
      server.listen(handleConnection, onError: (Object e) {
        log('Server error: $e');
        setNetworkMessage('Server error: ${e.toString()}');
      });
      log('Server listener reopened on port $port');
      sendPing(); // the keepalive chain ends while serverSocket is null
    } catch (error) {
      log('Server error: $error');
      setNetworkMessage('Server error: ${error.toString()}');
    }
  }

  void stopServer(String? error) {
    if (serverSocket != null) {
      log('Server Offline');
      if (error != null) {
        setNetworkMessage(error);
      } else {
        setNetworkMessage('Server Offline');
      }

      serverSocket!.close().catchError((error) {
        log(error.toString());
        return error;
      });

      removeAllClientConnections();
    }
    serverEnabled = false;
    resetState();
  }

  void logHandleConnection(Socket client){
    String info = 'Connection from ${safeGetClientAddress(client)}';
    log(info);
    setNetworkMessage(info);
  }

  void handleConnection(Socket client) {
    try {
      client.setOption(SocketOption.tcpNoDelay, true);
    } on SocketException catch (e) {
      // Client disconnected between accept() and handleConnection — socket is
      // already invalid. Destroy it and skip setup.
      log('Client disconnected before setup (errno 22): $e');
      client.destroy();
      return;
    } on OSError catch (e) {
      // Same as above but surfaced as OSError on iOS/macOS.
      log('Client disconnected before setup (OSError): $e');
      client.destroy();
      return;
    }
    client.encoding = utf8;

    logHandleConnection(client);

    addClientConnection(client);

    // Per-connection leftover buffer — avoids the shared-field bug where
    // messages from different clients could corrupt each other's partial frames.
    String leftOver = "";

    const String prefix = 'S3nD:';
    const String suffix = '[EOM]';

    // listen for events from the client
    try {
      client.listen(
        // handle data from the client
        (Uint8List data) {
          String chunk;
          try {
            chunk = utf8.decode(data);
          } on FormatException catch (e) {
            log('Invalid UTF-8 from client: $e');
            removeClientConnection(client);
            return;
          }
          leftOver += chunk;
          // Use indexOf-based framing: safe if the payload contains "S3nD:".
          while (true) {
            final int start = leftOver.indexOf(prefix);
            if (start == -1) break;
            final int contentStart = start + prefix.length;
            final int end = leftOver.indexOf(suffix, contentStart);
            if (end == -1) break;
            final String content = leftOver.substring(contentStart, end);
            leftOver = leftOver.substring(end + suffix.length);
            processMessages(content, client);
          }
        },
        // handle errors
        onError: (error) {
          // errno 103 (ECONNABORTED): the OS killed this client's socket
          // (app backgrounded, screen locked, network switch). Treat it the
          // same as a clean disconnect — remove only this client and keep the
          // server running for everyone else.
          final int? errno = error is SocketException
              ? error.osError?.errorCode
              : error is OSError
                  ? error.errorCode
                  : null;
          if (errno == 103) {
            log('Client aborted connection (errno 103): ${safeGetClientAddress(client)}');
            removeClientConnection(client);
            setNetworkMessage('Client left.');
          } else {
            log(error.toString());
            setNetworkMessage(error.toString());
          }
        },
        // handle the client closing the connection
        onDone: () {
          if (serverEnabled) {
            removeClientConnection(client);
            if (_rejectedClients.remove(client)) {
              log('Rejected old-version client disconnected');
            } else {
              log('Client left');
              setNetworkMessage('Client left.');
            }
          }
        },
      );
    } catch (error) {
      log(error.toString());
      setNetworkMessage(error.toString());
    }
  }

  /// Dispatches a single fully-decoded, unframed message content to the
  /// appropriate handler.  Framing (S3nD:/[EOM] extraction) is done by
  /// [handleConnection] before calling this method.
  void processMessages(String message, Socket client){
    if (message.startsWith("{")) {
      handleIndexMessage(message, client);
    } else if (message.startsWith("init")) {
      handleInitMessage(message, client);
    } else if (message.startsWith("undo")) {
      handleUndoMessage();
    } else if (message.startsWith("redo")) {
      handleRedoMessage();
    } else if (message.startsWith("pong")) {
      handlePongMessage(client);
    } else if (message.startsWith("ping")) {
      handlePingMessage(client);
    }
  }

  void handleIndexMessage(String message, Socket client){
    final StateUpdateMessage? parsed = tryDecodeStateEnvelope(message);
    if (parsed == null) {
      log('Received malformed state message from ${safeGetClientAddress(client)}, ignoring.');
      return;
    }
    updateStateFromMessage(parsed, client);
  }

  void handleInitMessage(String message, Socket client){
    // Old clients (≤v1.13.7) send "init version:NNNN" — give a friendly
    // rejection rather than a confusing "malformed" error, then close the socket.
    if (message.contains("version:") && !message.contains("protocolVersion:")) {
      setNetworkMessage("Old client attempted to connect. Please update the app.");
      sendToOnly("Error: Your app is outdated. Please update to connect.", client);
      _rejectedClients.add(client);
      removeClientConnection(client);
      return;
    }
    List<String> initMessageParts = message.split("protocolVersion:");
    if (initMessageParts.length < 2) {
      sendToOnly("Error: malformed init message (missing protocolVersion field).", client);
      return;
    }
    final int? version = int.tryParse(initMessageParts[1]);
    if (version == null) {
      sendToOnly("Error: malformed init message (non-integer protocolVersion).", client);
      return;
    }
    if (version != protocolVersion) {
      setNetworkMessage(
          "Protocol version mismatch. Client $version, server $protocolVersion. Please update.");
      sendToOnly(
          "Error: Protocol version mismatch. Client $version, server $protocolVersion. Please update.",
          client);
    } else {
      sendInitResponse(client);
    }
  }

  void handleUndoMessage(){
    log('Server Receive undo command');
    undoState();
  }

  void handleRedoMessage(){
    log('Server Receive redo command');
    redoState();
  }

  void handlePongMessage(Socket client){
    log('pong from ${safeGetClientAddress(client)}');
  }

  void handlePingMessage(Socket client) {
    log('ping from ${safeGetClientAddress(client)}');
    sendToOnly("pong", client);
  }

  String safeGetClientAddress(Socket client){
    try {
      return "${client.remoteAddress}:${client.remotePort}";
    } catch (exception) {
      log("Encountered error accessing client");
      log(exception.toString());
      // There might be a chance that is is for a different 
      // reason, but this is the most common reason I've 
      // seen so far
      return "Closed socket"; 
    }
  }
}
