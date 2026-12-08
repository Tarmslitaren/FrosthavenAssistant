import 'package:built_collection/built_collection.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:frosthaven_assistant/Model/campaign.dart';
import 'package:frosthaven_assistant/Resource/commands/reorder_list_command.dart';
import 'package:frosthaven_assistant/Resource/game_data.dart';
import 'package:frosthaven_assistant/Resource/scaling.dart';
import 'package:frosthaven_assistant/Resource/settings.dart';
import 'package:frosthaven_assistant/Resource/state/game_state.dart';
import 'package:frosthaven_assistant/services/service_locator.dart';

import '../MonsterBox/monster_box.dart';

class MainListViewModel {
  static const double _kCharacterHeight = 60.0;
  static const double _kMonsterHeaderHeight = 96.0;
  static const double _kRowHeight = 32.0;
  static const double _kNoteRowHeight = 40.0;
  MainListViewModel(
      {GameState? gameState, GameData? gameData, Settings? settings})
      : _gameState = gameState ?? getIt<GameState>(),
        _gameData = gameData ?? getIt<GameData>(),
        _settings = settings ?? getIt<Settings>();

  final GameState _gameState;
  final GameData _gameData;
  final Settings _settings;

  // Notifiers the widget subscribes to
  ValueListenable<bool> get darkMode => _settings.darkMode;
  ValueListenable<Map<String, CampaignModel>> get modelData =>
      _gameData.modelData;
  ValueListenable<double> get userScalingMainList =>
      _settings.userScalingMainList;
  Listenable get updateList => _gameState.updateList;
  ValueListenable<BuiltList<ListItemData>> get currentListNotifier =>
      _gameState.currentListNotifier;

  // Derived state
  int get currentListLength => _gameState.currentList.length;
  ListItemData itemAt(int index) => _gameState.currentList[index];
  String itemIdAt(int index) => _gameState.currentList[index].id;

  double get userScalingBars => _settings.userScalingBars.value;

  List<double> getItemHeights(BuildContext context) {
    double listHeight = 0;
    double scale = getScaleByReference(context);
    double mainListWidth = getMainListWidth(context);

    List<double> widgetPositions = [];
    for (int i = 0; i < _gameState.currentList.length; i++) {
      final item = _gameState.currentList[i];
      if (item is Character) {
        listHeight += _kCharacterHeight;
        final summonList = item.characterState.summonList;
        if (summonList.isNotEmpty) {
          double listWidth = 0;
          for (final monsterInstance in summonList) {
            listWidth += MonsterBox.getWidth(scale, monsterInstance);
          }
          listHeight += _kRowHeight * _rowCount(listWidth, mainListWidth);
        }
      }
      if (item is Monster) {
        listHeight += _kMonsterHeaderHeight;
        if (item.monsterInstances.isNotEmpty) {
          double listWidth = 0;
          for (final monsterInstance in item.monsterInstances) {
            listWidth += MonsterBox.getWidth(scale, monsterInstance);
          }
          listHeight += _kRowHeight * _rowCount(listWidth, mainListWidth);
        }
      }
      if (item is NoteRow) {
        listHeight += _kNoteRowHeight;
      }
      widgetPositions.add(listHeight * scale);
    }
    return widgetPositions;
  }

  // The screen can report zero width, e.g. during startup.
  int _rowCount(double contentWidth, double listWidth) =>
      listWidth > 0 ? (contentWidth / listWidth).ceil() : 0;

  /// Moves the row at [oldIndex] to [newIndex]. If [itemId] is given, that item
  /// is moved from wherever it is now. Returns false if there is nothing to move.
  bool reorderItem(int oldIndex, int newIndex, {String? itemId}) {
    final list = _gameState.currentList;
    final from = itemId == null
        ? oldIndex
        : list.indexWhere((item) => item.id == itemId);
    if (from < 0 || from >= list.length) return false;
    final to = newIndex.clamp(0, list.length - 1);
    if (from == to) return false;
    _gameState.action(ReorderListCommand(to, from, gameState: _gameState));
    return true;
  }
}
