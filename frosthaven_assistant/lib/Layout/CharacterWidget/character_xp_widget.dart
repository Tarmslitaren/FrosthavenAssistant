import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:frosthaven_assistant/Resource/app_constants.dart';
import 'package:frosthaven_assistant/Resource/commands/change_stat_commands/change_xp_command.dart';

import '../../Resource/game_methods.dart';
import '../../Resource/state/game_state.dart';
import '../../Resource/ui_utils.dart';
import '../../services/service_locator.dart';

/// The XP counter: tap to add one, double tap to remove one.
class CharacterXPWidget extends StatefulWidget {
  static const double _kImageHeight = 16.0;

  const CharacterXPWidget(
      {super.key,
      required this.character,
      required this.scale,
      required this.shadow,
      this.gameState});
  final Character character;
  final double scale;
  final Shadow shadow;
  final GameState? gameState;

  @override
  State<CharacterXPWidget> createState() => _CharacterXPWidgetState();
}

// Double taps are timed here rather than with onDoubleTap. Inside the row's
// InkWell, Flutter's double tap recognizer made the row's tap fire on a disposed
// widget if the row was removed while it waited for a second tap.
class _CharacterXPWidgetState extends State<CharacterXPWidget> {
  // Running while a first tap waits to see if a second one follows.
  Timer? _singleTap;

  @override
  void dispose() {
    _singleTap?.cancel();
    super.dispose();
  }

  void _onTap() {
    final pending = _singleTap;
    if (pending != null && pending.isActive) {
      pending.cancel();
      if (widget.character.characterState.xp.value > 0) _changeXP(-1);
      return;
    }
    _singleTap = Timer(kDoubleTapTimeout, () => _changeXP(1));
  }

  void _changeXP(int change) {
    final gameState = widget.gameState ?? getIt<GameState>();
    final id = widget.character.id;
    gameState.action(ChangeXPCommand(change, id, id, gameState: gameState));
  }

  @override
  Widget build(BuildContext context) {
    final character = widget.character;
    final scale = widget.scale;
    return GestureDetector(
        onTap: _onTap,
        child: Row(
          children: [
            Image(
              height: CharacterXPWidget._kImageHeight * scale,
              color: Colors.blue,
              colorBlendMode: BlendMode.modulate,
              image: const AssetImage("assets/images/psd/xp.png"),
            ),
            ValueListenableBuilder<int>(
                valueListenable: character.characterState.xp,
                builder: (context, value, child) {
                  return Text(
                    character.characterState.xp.value.toString(),
                    style: getCardTitleStyle(kFontSizeSmall * scale, widget.shadow, GameMethods.isFrosthavenStyle(null), color: Colors.blue),
                  );
                }),
          ],
        ));
  }
}
