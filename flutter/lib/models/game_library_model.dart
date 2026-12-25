import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/shared_state.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:get/get.dart';

const _gameFps = 60;
// Twice this over 100 is the bitrate ratio: 0.66, next to the "Balanced" preset's 0.67.
const _gameQualityPercent = 33;
// The session option the image quality dialog saves the frame rate under.
const _fpsOption = 'custom-fps';

/// One game installed on the other computer.
class Game {
  final String store;
  final String id;
  final String name;

  Game.fromJson(Map<String, dynamic> json)
      : store = json['store'] ?? '',
        id = json['id'] ?? '',
        name = json['name'] ?? '';

  String get key => keyOf(store, id);

  static String keyOf(String store, String id) => '$store/$id';
}

/// The other computer's games, as far as it has sent them to this session.
class GameLibraryModel {
  final WeakReference<FFI> parent;
  final visible = false.obs;

  /// Null from a request until its answer.
  final games = Rxn<List<Game>>();

  /// Cover images by [Game.key]. A game the store has no artwork for gets no entry.
  final covers = <String, Uint8List>{}.obs;
  bool _openedOnConnect = false;

  GameLibraryModel(this.parent);

  /// Why this session has no library to show, as a sentence for the person, or null when it has one.
  String? get unavailableReason {
    final ffiModel = parent.target?.ffiModel;
    if (ffiModel == null) return null;
    if (!ffiModel.pi.features.gameLibrary) {
      return translate(
          'The other computer has no game library to share. It needs Steam and this app, on Windows or Linux.');
    }
    // The other side starts a game only for a session that may type.
    if (!ffiModel.keyboard || ffiModel.viewOnly) {
      return translate(
          "The game library needs permission to control the other computer's keyboard and mouse.");
    }
    return null;
  }

  void open() {
    visible.value = true;
    refresh();
  }

  void close() => visible.value = false;

  void refresh() {
    final ffi = parent.target;
    if (ffi == null || unavailableReason != null) return;
    games.value = null;
    bind.sessionRequestGameList(sessionId: ffi.sessionId);
  }

  /// Starts the game on the other computer and shows its screen.
  void launch(Game game) {
    final ffi = parent.target;
    if (ffi == null) return;
    bind.sessionLaunchGame(
        sessionId: ffi.sessionId, store: game.store, id: game.id);
    close();
  }

  /// In gaming mode a session starts on the library, with this computer's controllers forwarded
  /// and, the first time, the picture fitted to the window at 60 frames a second.
  void openOnConnect() {
    final ffi = parent.target;
    final isGameMode = bind.mainGetLocalOption(key: kOptionGameMode) == 'Y';
    if (ffi == null || _openedOnConnect || !isGameMode) return;
    _openedOnConnect = true;
    _forwardGamepads(ffi);
    _applyDefaultsOnce(ffi);
    open();
  }

  // Once per computer, so what is picked in the toolbar afterwards is kept.
  Future<void> _applyDefaultsOnce(FFI ffi) async {
    final sessionId = ffi.sessionId;
    final isApplied = (await bind.sessionGetPeerOption(
            sessionId: sessionId, name: kOptionGameModeDefaultsApplied))
        .isNotEmpty;
    if (isApplied) return;
    await bind.sessionSetViewStyle(
        sessionId: sessionId, value: kRemoteViewStyleAdaptive);
    await ffi.canvasModel.updateViewStyle();
    // Custom, because any image quality preset puts the frame rate back to 30.
    await bind.sessionSetCustomImageQuality(
        sessionId: sessionId, value: _gameQualityPercent);
    await _askForGameFps(ffi);
    await bind.sessionPeerOption(
        sessionId: sessionId,
        name: kOptionGameModeDefaultsApplied,
        value: 'Y');
  }

  Future<void> _askForGameFps(FFI ffi) async {
    if (await _isOnPublicRelay(ffi)) {
      // Saved only: sign-in sends it once a session to this computer is direct.
      await bind.sessionPeerOption(
          sessionId: ffi.sessionId, name: _fpsOption, value: '$_gameFps');
      return;
    }
    await bind.sessionSetCustomFps(sessionId: ffi.sessionId, fps: _gameFps);
  }

  // RustDesk's public relay stays at 30 fps, the rule its image quality dialog follows.
  Future<bool> _isOnPublicRelay(FFI ffi) async {
    var isDirect = false;
    try {
      isDirect = ConnectionTypeState.find(ffi.id).direct.value ==
          ConnectionType.strDirect;
    } catch (_) {
      // No connection type yet counts as relayed.
    }
    return !isDirect && await bind.mainIsUsingPublicServer();
  }

  // The same conditions as the toolbar's "Forward gamepads" toggle, which stays the way to turn it off.
  void _forwardGamepads(FFI ffi) {
    final canForward = (isWindows || isMacOS) &&
        ffi.ffiModel.pi.features.gamepad &&
        ffi.ffiModel.keyboard &&
        !ffi.ffiModel.viewOnly;
    final isOn = bind.sessionGetToggleOptionSync(
        sessionId: ffi.sessionId, arg: kOptionToggleGamepad);
    if (canForward && !isOn) {
      bind.sessionToggleOption(
          sessionId: ffi.sessionId, value: kOptionToggleGamepad);
    }
  }

  void onList(Map<String, dynamic> evt) {
    final list = evt['games'] as List<dynamic>? ?? [];
    games.value = list
        .map((game) => Game.fromJson(game as Map<String, dynamic>))
        .toList();
  }

  void onCover(Map<String, dynamic> evt) {
    try {
      // Not Game.fromJson: an event's own `name` field is the event's name.
      final key = Game.keyOf(evt['store'] ?? '', evt['id'] ?? '');
      covers[key] = base64Decode(evt['image'] ?? '');
    } on FormatException catch (e) {
      // The card then shows the game's name without artwork.
      debugPrint('Failed to decode a game cover: $e');
    }
  }
}
