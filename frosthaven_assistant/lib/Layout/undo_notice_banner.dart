import 'dart:async';

import 'package:flutter/material.dart';
import 'package:frosthaven_assistant/l10n/app_localizations.dart';

import '../Resource/action_handler.dart';
import '../Resource/state/game_state.dart';
import '../services/service_locator.dart';

/// A short banner at the top of the screen whenever something is undone or
/// redone — on the device that did it and, in a networked game, on every
/// other device — so the whole table can follow along.
///
/// Several undos (or redos) in quick succession, like rolling back from the
/// action log, merge into one "Undid 3 actions" instead of a stream of
/// banners. It sits above the bottom-edge toasts and never blocks taps.
class UndoNoticeBanner extends StatefulWidget {
  /// How long the banner stays up after the last undo or redo.
  static const Duration visibleFor = Duration(milliseconds: 2500);

  /// Undos or redos closer together than this merge into one banner.
  static const Duration mergeWindow = Duration(milliseconds: 1500);

  const UndoNoticeBanner({super.key, this.gameState});

  // injected for testing
  final GameState? gameState;

  @override
  State<UndoNoticeBanner> createState() => _UndoNoticeBannerState();
}

class _UndoNoticeBannerState extends State<UndoNoticeBanner> {
  static const double _kTop = 8.0;
  static const double _kFontSize = 22.0;
  static const double _kIconSize = 22.0;

  late final GameState _gameState = widget.gameState ?? getIt<GameState>();
  Timer? _hideTimer;
  Timer? _mergeTimer; // running while a follow-up would merge
  bool _visible = false;
  UndoNoticeKind _kind = UndoNoticeKind.undo;
  String _description = '';
  int _count = 0;

  @override
  void initState() {
    super.initState();
    _gameState.undoNotice.addListener(_onNotice);
  }

  @override
  void dispose() {
    _gameState.undoNotice.removeListener(_onNotice);
    _hideTimer?.cancel();
    _mergeTimer?.cancel();
    super.dispose();
  }

  void _onNotice() {
    final UndoNotice? notice = _gameState.undoNotice.value;
    if (notice == null || !mounted) return;
    final bool merges =
        _visible && notice.kind == _kind && (_mergeTimer?.isActive ?? false);
    setState(() {
      _kind = notice.kind;
      _description = notice.description;
      _count = merges ? _count + 1 : 1;
      _visible = true;
    });
    _mergeTimer?.cancel();
    _mergeTimer = Timer(UndoNoticeBanner.mergeWindow, () {});
    _hideTimer?.cancel();
    _hideTimer = Timer(UndoNoticeBanner.visibleFor, () {
      if (mounted) setState(() => _visible = false);
    });
  }

  String _text(AppLocalizations l10n) {
    final bool undo = _kind == UndoNoticeKind.undo;
    if (_count > 1) {
      return undo
          ? l10n.undoNoticeUndoneMany(_count)
          : l10n.undoNoticeRedoneMany(_count);
    }
    return undo
        ? l10n.undoNoticeUndone(_description)
        : l10n.undoNoticeRedone(_description);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return Positioned(
      top: MediaQuery.of(context).padding.top + _kTop,
      left: 0,
      right: 0,
      child: IgnorePointer(
        child: Center(
          child: AnimatedOpacity(
            opacity: _visible ? 1 : 0,
            duration: const Duration(milliseconds: 200),
            child: _count == 0
                ? const SizedBox.shrink()
                : Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.8),
                      borderRadius: BorderRadius.circular(18),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          _kind == UndoNoticeKind.undo
                              ? Icons.undo
                              : Icons.redo,
                          color: Colors.white,
                          size: _kIconSize,
                        ),
                        const SizedBox(width: 8),
                        Flexible(
                          child: Text(
                            _text(l10n),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontFamily: "markazi",
                              fontSize: _kFontSize,
                              color: Colors.white,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
          ),
        ),
      ),
    );
  }
}
