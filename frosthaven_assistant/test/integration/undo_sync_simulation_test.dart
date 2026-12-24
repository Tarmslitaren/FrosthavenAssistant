// ignore_for_file: no-magic-number, avoid-late-keyword, avoid-top-level-members-in-tests, prefer-match-file-name, avoid-non-null-assertion

// Simulates a table: one host and several players' devices, all running the
// real app classes (Server, Client, GameState, ActionHandler) over real TCP
// sockets on loopback. Checks that everyone stays in step through actions,
// undos, redos, roll-backs and late joins — same position, same named
// history, same undo/redo labels — and that every device is told by name
// what was undone or redone, for the banner.

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frosthaven_assistant/Layout/view_models/main_menu_view_model.dart';
import 'package:frosthaven_assistant/Resource/action_handler.dart';
import 'package:frosthaven_assistant/Resource/commands/imbue_element_command.dart';
import 'package:frosthaven_assistant/Resource/commands/use_element_command.dart';
import 'package:frosthaven_assistant/Resource/enums.dart';
import 'package:frosthaven_assistant/Resource/game_data.dart';
import 'package:frosthaven_assistant/Resource/settings.dart';
import 'package:frosthaven_assistant/Resource/state/game_state.dart';
import 'package:frosthaven_assistant/services/network/client.dart';
import 'package:frosthaven_assistant/services/network/communication.dart';
import 'package:frosthaven_assistant/services/network/connection.dart';
import 'package:frosthaven_assistant/services/network/network.dart';
import 'package:frosthaven_assistant/services/network/server.dart';
import 'package:frosthaven_assistant/services/service_locator.dart';
import 'package:mockito/mockito.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../services/client_test.mocks.dart';

// ─── The table ────────────────────────────────────────────────────────────────

/// One device at the table: host or player.
class Device {
  Device(this.name, this.gameState, this.settings, {this.client});

  final String name;
  final GameState gameState;
  final Settings settings;
  final Client? client;
  final notices = <UndoNotice>[];
  final messages = <String>[]; // network messages shown on this device
  ValueNotifier<String>? _message;

  /// Sends a raw message to the host, e.g. as an older app would.
  void Function(String)? send;

  void clearMessages() {
    messages.clear();
    _message?.value = ''; // so the same message shown again is noticed
    messages.clear();
  }

  int get position => gameState.commandIndex.value;
  List<String> get history => gameState.commandDescriptions;

  MainMenuViewModel get menu =>
      MainMenuViewModel(gameState: gameState, settings: settings,
          client: client ?? getIt<Client>());

  void act(Elements element) =>
      gameState.action(ImbueElementCommand(element, false, gameState: gameState));
  void use(Elements element) =>
      gameState.action(UseElementCommand(element, gameState: gameState));
  void undo() => gameState.undo();
  void redo() => gameState.redo();

  /// The elements currently in play.
  Set<Elements> get board => {
        for (final e in gameState.elementState.entries)
          if (e.value != ElementState.inert) e.key
      };

  @override
  String toString() => '$name@$position $history '
      '${gameState.elementState.entries.where((e) => e.value.name != 'inert').map((e) => '${e.key.name}:${e.value.name}').toList()}';
}

late Device host;
late Server server;
late int port;
final players = <Device>[];

Future<void> _startHost() async {
  TestWidgetsFlutterBinding.ensureInitialized();
  SharedPreferences.setMockInitialValues({});

  final settings = Settings();
  settings.server.value = true;
  final connection = Connection();
  final communication = Communication(connection: connection);
  final gameState =
      GameState(communication: communication, settings: settings);
  server = Server(
    gameState: gameState,
    communication: communication,
    connection: connection,
    settings: settings,
  );
  getIt.registerSingleton<Settings>(settings);
  getIt.registerSingleton<GameState>(gameState);
  getIt.registerSingleton<Communication>(communication);
  getIt.registerSingleton<Connection>(connection);
  getIt.registerSingleton<Network>(Network(server: server));
  getIt.registerLazySingleton<GameData>(() => GameData());
  getIt.registerLazySingleton<Client>(() => Client());

  gameState.init();
  await getIt<GameData>().loadData('assets/testData/');
  gameState.load();

  // ignore: discarded_futures
  server.startServerInternal('127.0.0.1', 0);
  await until(() => server.serverSocket != null, 'host to start');
  port = server.serverSocket!.port;
  host = Device('host', gameState, settings);
  gameState.undoNotice.addListener(
      () => host.notices.add(gameState.undoNotice.value!));
}

/// A player's device joins the host's game, as the app does. [onConnected]
/// runs once it is connected but before the host's game has reached it.
Future<Device> join(String name, {void Function(Device)? onConnected}) async {
  final settings = Settings();
  settings.lastKnownPort = '$port';
  settings.lastKnownConnection = '127.0.0.1';
  final network = MockNetwork();
  final message = ValueNotifier<String>('');
  when(network.networkMessage).thenReturn(message);
  when(network.networkMessageIsError).thenReturn(ValueNotifier<bool>(false));
  when(network.appInBackground).thenReturn(false);
  final connection = Connection();
  final communication = Communication(connection: connection);
  final gameState = GameState(
      communication: communication, settings: settings, network: network);
  gameState.init();
  final client = Client(
    gameState: gameState,
    communication: communication,
    connection: connection,
    network: network,
    settings: settings,
  );
  final device = Device(name, gameState, settings, client: client);
  device._message = message;
  device.send = communication.sendToAll;
  message.addListener(() => device.messages.add(message.value));
  gameState.undoNotice.addListener(
      () => device.notices.add(gameState.undoNotice.value!));

  await client.connect('127.0.0.1');
  onConnected?.call(device);
  await until(() => gameState.historySynced, '$name to receive the history');
  players.add(device);
  return device;
}

Future<void> until(bool Function() condition, String what) async {
  for (var i = 0; i < 300; i++) {
    if (condition()) return;
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  fail('Timed out waiting for $what. Host: $host. Players: $players');
}

/// Everyone leaves and the host starts hosting afresh, keeping its board.
Future<void> restartHosting() async {
  for (final p in players) {
    p.client!.disconnect(null);
  }
  players.clear();
  server.stopServer(null);
  // ignore: discarded_futures
  server.startServerInternal('127.0.0.1', 0);
  await until(() => server.serverSocket!.port != port, 'host to restart');
  port = server.serverSocket!.port;
}

/// Waits until [device] is told that something it did was refused.
Future<void> toldRefused(Device device) => until(
    () => device.messages.contains('Your state was not up to date, try again.'),
    '${device.name} to be told of a refusal');

/// Waits until every player matches the host, then checks it fully.
Future<void> everyoneInStep() async {
  await until(
      () => players.every((p) =>
          p.position == host.position &&
          listEquals(p.history, host.history) &&
          p.gameState.elementState == host.gameState.elementState),
      'everyone to be in step');
  for (final p in players) {
    expect(p.position, host.position, reason: '${p.name} position');
    expect(p.gameState.elementState, host.gameState.elementState,
        reason: '${p.name} board (elements)');
    expect(p.history, host.history, reason: '${p.name} history');
    expect(p.menu.undoDescription, host.menu.undoDescription,
        reason: '${p.name} undo label');
    expect(p.menu.redoDescription, host.menu.redoDescription,
        reason: '${p.name} redo label');
    expect(p.menu.undoEnabled, host.menu.undoEnabled,
        reason: '${p.name} undo enabled');
    expect(p.menu.redoEnabled, host.menu.redoEnabled,
        reason: '${p.name} redo enabled');
  }
}

List<Device> get everyone => [host, ...players];

Future<void> everyoneTold(UndoNoticeKind kind, List<String> names) async {
  await until(() => everyone.every((d) => d.notices.length >= names.length),
      'everyone to be told about the ${kind.name}');
  for (final d in everyone) {
    expect(d.notices.map((n) => n.kind), everyElement(kind),
        reason: '${d.name} notice kind');
    expect(d.notices.map((n) => n.description), names,
        reason: '${d.name} told what was ${kind.name}ne');
  }
}

void clearNotices() {
  for (final d in everyone) {
    d.notices.clear();
  }
}

// ─── The game ─────────────────────────────────────────────────────────────────

void main() {
  setUpAll(_startHost);
  tearDownAll(() {
    for (final p in players) {
      p.client!.disconnect(null);
    }
    server.stopServer(null);
  });

  // One continuous evening at the table; each step builds on the last.

  late Device anna;
  late Device ben;

  test('two players join and see the same, named history', () async {
    host.act(Elements.fire);
    anna = await join('Anna');
    ben = await join('Ben');
    await everyoneInStep();
    expect(anna.menu.undoDescription, isNotNull,
        reason: 'clients now get named undo');
  });

  test('actions from host and players reach everyone in order', () async {
    host.act(Elements.ice);
    await everyoneInStep();
    anna.act(Elements.air);
    await everyoneInStep();
    ben.act(Elements.earth);
    await everyoneInStep();
    expect(host.history, hasLength(4));
  });

  test('host undo: everyone moves back and is told what', () async {
    clearNotices();
    final undone = host.history[host.position];
    host.undo();
    await everyoneInStep();
    await everyoneTold(UndoNoticeKind.undo, [undone]);
    expect(anna.menu.redoDescription, undone);
  });

  test('player undo: done by the host, everyone is told', () async {
    clearNotices();
    final undone = host.history[host.position];
    anna.undo();
    await everyoneTold(UndoNoticeKind.undo, [undone]);
    await everyoneInStep();
  });

  test('player redo: everyone moves forward and is told', () async {
    clearNotices();
    final redone = host.history[host.position + 1];
    ben.redo();
    await everyoneTold(UndoNoticeKind.redo, [redone]);
    await everyoneInStep();
  });

  test('a new action after an undo replaces the undone ones everywhere',
      () async {
    final before = host.position;
    expect(host.menu.redoEnabled, isTrue, reason: 'something to replace');
    ben.act(Elements.light);
    await everyoneInStep();
    expect(host.position, before + 1);
    expect(host.history, hasLength(before + 2),
        reason: 'the redo list is gone');
    expect(host.menu.redoEnabled, isFalse);
  });

  test('a late joiner gets the whole history, redoable part included',
      () async {
    host.undo();
    await everyoneInStep();
    final carl = await join('Carl');
    await everyoneInStep();
    expect(carl.menu.redoDescription, isNotNull);
    host.redo();
    await everyoneInStep();
  });

  test('roll back three actions: everyone is told each, in order', () async {
    clearNotices();
    final names = [
      for (var i = host.position; i > host.position - 3; i--) host.history[i]
    ];
    for (var k = 0; k < 3; k++) {
      anna.undo(); // as the action log's roll-back does
    }
    await everyoneTold(UndoNoticeKind.undo, names);
    await everyoneInStep();
  });

  test('host acts after undoing players\' actions: names stay in order',
      () async {
    // Players make most of the moves, so the host's own command list is
    // much shorter than the shared history.
    anna.act(Elements.air);
    await everyoneInStep();
    ben.act(Elements.earth);
    await everyoneInStep();
    anna.act(Elements.light);
    await everyoneInStep();
    host.undo();
    await everyoneInStep();
    host.undo();
    await everyoneInStep();

    host.act(Elements.ice);
    await everyoneInStep();
    expect(host.history, hasLength(host.position + 1),
        reason: 'the undone actions must be gone from the host too');
    expect(host.menu.redoEnabled, isFalse);

    clearNotices();
    final last = host.history[host.position];
    host.undo();
    await everyoneTold(UndoNoticeKind.undo, [last]);
    await everyoneInStep();
  });

  test('redo with nothing left to redo shows no banner anywhere', () async {
    host.redo(); // back to the end of the history
    await everyoneInStep();
    clearNotices();
    expect(host.menu.redoEnabled, isFalse);

    // Two players press redo at once, or an older client (always-enabled
    // redo) presses it at the end of the history.
    anna.redo();
    ben.redo();
    await Future<void>.delayed(const Duration(milliseconds: 500));

    for (final d in everyone) {
      expect(d.notices, isEmpty, reason: '${d.name} saw a false banner');
    }
    await everyoneInStep();
  });

  test('an undo racing another player\'s action: everyone ends in step',
      () async {
    for (var round = 0; round < 5; round++) {
      anna.act(Elements.values[round % Elements.values.length]);
      await everyoneInStep();
      // Sent at the same moment; either may reach the host first.
      anna.undo();
      ben.act(Elements.values[(round + 3) % Elements.values.length]);
      await everyoneInStep();
    }
  });

  // The checks above compare every player with the host. These also check
  // the host's board against what it should be, so a wrong snapshot that
  // everyone agrees on doesn't pass.

  /// Clears the board (as host actions) and returns the history position
  /// from which every action is an imbue on that clear board.
  Future<int> clearBoard() async {
    for (final e in host.board) {
      host.use(e);
      await everyoneInStep();
    }
    return host.position;
  }

  void expectBoard(Set<Elements> expected) {
    for (final d in everyone) {
      expect(d.board, expected, reason: '${d.name} board');
    }
  }

  /// Every imbue in the history since [from] must be on the board and
  /// nothing else: no action lost, none applied that the history lacks.
  void expectBoardMatchesHistory(int from) {
    final named = {
      for (final e in Elements.values)
        if (host.history
            .sublist(from + 1, host.position + 1)
            .any((d) => d.endsWith(' ${e.name}')))
          e
    };
    expectBoard(named);
  }

  test('undo, redo and a player\'s replacing action restore the right board',
      () async {
    await clearBoard();
    host.act(Elements.fire);
    await everyoneInStep();
    anna.act(Elements.ice);
    await everyoneInStep();
    host.undo();
    await everyoneInStep();
    expectBoard({Elements.fire});
    ben.act(Elements.earth); // replaces the undone ice
    await everyoneInStep();
    expectBoard({Elements.fire, Elements.earth});
    host.undo();
    await everyoneInStep();
    expectBoard({Elements.fire});
    host.undo();
    await everyoneInStep();
    expectBoard({});
    host.redo();
    await everyoneInStep();
    expectBoard({Elements.fire});
    host.redo();
    await everyoneInStep();
    expectBoard({Elements.fire, Elements.earth});
  });

  test('a player tapping quickly on their own: every tap is accepted',
      () async {
    final from = await clearBoard();
    anna.act(Elements.air);
    anna.act(Elements.light);
    anna.act(Elements.dark);
    await everyoneInStep();
    expect(host.position, from + 3);
    expectBoard({Elements.air, Elements.light, Elements.dark});

    // ...and undoing her own last tap straight away is accepted too.
    clearNotices();
    anna.act(Elements.fire);
    anna.undo();
    await everyoneTold(UndoNoticeKind.undo, ['Imbue element fire']);
    await everyoneInStep();
    expectBoard({Elements.air, Elements.light, Elements.dark});
  });

  test('a player tapping quickly while another acts: no action is lost',
      () async {
    for (var round = 0; round < 4; round++) {
      final from = await clearBoard();
      // Ben taps once while Anna taps three times; any order may result.
      anna.clearMessages();
      ben.act(Elements.earth);
      anna.act(Elements.air);
      anna.act(Elements.light);
      anna.act(Elements.dark);
      await everyoneInStep();
      expectBoardMatchesHistory(from);
      final kept = host.history.sublist(from + 1, host.position + 1);
      if (!kept.contains('Imbue element dark')) {
        expect(anna.messages, contains('Your state was not up to date, try again.'),
            reason: 'refused taps must not vanish silently');
      }
    }
  });

  test('a player\'s action made before the host undid and acted is refused',
      () async {
    for (var round = 0; round < 4; round++) {
      final from = await clearBoard();
      anna.act(Elements.fire);
      await everyoneInStep();
      // All at once: Anna's action is made on the game before both.
      host.undo();
      host.act(Elements.dark);
      anna.act(Elements.light);
      await everyoneInStep();
      expectBoardMatchesHistory(from);
    }
  });

  test('a late resync does not wipe the player\'s newer action', () async {
    for (var round = 0; round < 4; round++) {
      final from = await clearBoard();
      // Anna taps at the same moment as the host, so hers is refused; she
      // taps again as soon as she sees the host's move, before the resync
      // for her refused tap arrives. That second tap is fine and accepted.
      var tappedAgain = false;
      void onChange() {
        if (!tappedAgain && anna.board.contains(Elements.light)) {
          tappedAgain = true;
          Timer.run(() => anna.act(Elements.air)); // as a tap would arrive
        }
      }

      final light = anna.gameState.elementStateFor(Elements.light);
      light.addListener(onChange);
      host.act(Elements.light);
      anna.act(Elements.fire);
      await everyoneInStep();
      light.removeListener(onChange);
      expectBoardMatchesHistory(from);
    }
  });

  test('a redo with nothing to redo doesn\'t interrupt another player\'s taps',
      () async {
    for (final olderApp in [false, true]) {
      await clearBoard();
      anna.clearMessages();
      anna.act(Elements.air); // her own taps aren't echoed back to her
      await everyoneInStep();
      // Nothing to redo. An older app (v1.14) sends no revision with it.
      olderApp ? ben.send!('redo') : ben.redo();
      await Future<void>.delayed(const Duration(milliseconds: 200));
      anna.act(Elements.light);
      await everyoneInStep();
      expectBoard({Elements.air, Elements.light});
      expect(anna.messages,
          isNot(contains('Your state was not up to date, try again.')),
          reason: olderApp ? 'older app\'s redo' : 'newer app\'s redo');
    }
  });

  test('a refused undo\'s resync doesn\'t wipe the player\'s next tap',
      () async {
    final from = await clearBoard();
    host.act(Elements.fire);
    await everyoneInStep();
    // Anna asks for an undo on the game before the host's move (as if she
    // pressed it just as the move arrived), then taps on the current game
    // before the refusal reaches her.
    final int current = anna.gameState.hostRevision!;
    anna.gameState.hostRevision = current - 1;
    anna.undo();
    anna.gameState.hostRevision = current;
    anna.act(Elements.air);
    await everyoneInStep();
    expectBoardMatchesHistory(from);
    expectBoard({Elements.fire, Elements.air});
  });

  // A player's own actions show on their screen at once, but an undo or redo
  // only once the host has done it. An action sent in between was made on a
  // board without it.

  test('a tap right after undo and redo is refused, not lost silently',
      () async {
    await clearBoard();
    host.act(Elements.fire);
    await everyoneInStep();
    anna.clearMessages();
    anna.undo();
    anna.redo();
    anna.act(Elements.ice);
    await toldRefused(anna);
    await everyoneInStep();
    expectBoard({Elements.fire});
  });

  test('taps right after a redo do not wipe the redone action', () async {
    await clearBoard();
    host.act(Elements.fire);
    host.undo();
    await everyoneInStep();
    anna.clearMessages();
    anna.redo();
    anna.act(Elements.air);
    anna.act(Elements.earth);
    await toldRefused(anna);
    // Let the second tap's answer arrive too.
    await Future<void>.delayed(const Duration(milliseconds: 200));
    await everyoneInStep();
    expectBoard({Elements.fire});
  });

  test('the game carries on normally afterwards', () async {
    host.act(Elements.dark);
    await everyoneInStep();
    anna.act(Elements.fire);
    await everyoneInStep();
    clearNotices();
    host.undo();
    await everyoneTold(UndoNoticeKind.undo, [anna.history.last]);
    await everyoneInStep();
  });

  // Before the host's game arrives, a player can't know what they are changing.

  test('a tap before the host\'s game arrives does not replace it', () async {
    await clearBoard();
    host.act(Elements.fire);
    await everyoneInStep();
    // A fresh history on both sides, so the tap has the index the host expects.
    await restartHosting();
    expect(host.position, -1);
    final dana =
        await join('Dana', onConnected: (d) => d.act(Elements.ice));
    await toldRefused(dana);
    await everyoneInStep();
    expectBoard({Elements.fire});
  });

  test('an undo before the host\'s game arrives undoes nothing', () async {
    host.act(Elements.earth);
    await everyoneInStep();
    final position = host.position;
    final eli = await join('Eli', onConnected: (d) => d.undo());
    await toldRefused(eli);
    await everyoneInStep();
    expect(host.position, position);
    expectBoard({Elements.fire, Elements.earth});
  });
}
