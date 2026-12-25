import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/models/game_library_model.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:get/get.dart';
import 'package:provider/provider.dart';

// Colours and type come from the app's theme, so both screens follow its light and dark themes.
// The accent is spent on one thing: the border of the card under the pointer or the keyboard.

/// The mode picked since the app started: true is gaming mode. Null until the person picks one.
final gameModeChoice = Rxn<bool>();

/// Null goes back to the choice.
void chooseMode(bool? gameMode) {
  gameModeChoice.value = gameMode;
  if (gameMode != null) {
    // Session windows run apart from this one, and read the choice from the local options.
    bind.mainSetLocalOption(key: kOptionGameMode, value: gameMode ? 'Y' : '');
  }
}

const _remoteIcon = Icons.desktop_windows_outlined;
const _gamingIcon = Icons.sports_esports_outlined;

// A game's card is as wide as its cover, and a cover is 2:3, the proportion of the stores' portrait artwork.
const _cardWidth = 190.0;
const _coverHeight = _cardWidth * 3 / 2;
const _nameLines = 2;
const _namePadding = 8.0;
// The theme's body text: 14 px at a line height of 1.25.
const _nameLineHeight = 14 * 1.25;
// A card's edge at rest is the text colour at this strength: 3.7:1 on the light page, 6:1 on the dark one.
const _restingEdgeOpacity = 0.55;
// How far and how fast the card under the pointer or the keyboard lifts.
const _liftScale = 1.03;
const _liftDuration = Duration(milliseconds: 120);

/// Stands in for the home page until a mode is picked. Asked on every start: one computer serves both uses.
class ModeChooser extends StatelessWidget {
  const ModeChooser({Key? key}) : super(key: key);

  @override
  Widget build(BuildContext context) {
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Semantics(
              header: true,
              child: Text(translate('Choose a mode'),
                  style: Theme.of(context).textTheme.titleLarge),
            ),
            const SizedBox(height: 24),
            // Two cards side by side, one above the other in a narrow window.
            Wrap(
              spacing: 16,
              runSpacing: 16,
              alignment: WrapAlignment.center,
              children: [
                _ModeCard(
                  icon: _remoteIcon,
                  title: 'Remote mode',
                  description:
                      'Work on another computer: its desktop, files and clipboard.',
                  autofocus: true,
                  onPressed: () => chooseMode(false),
                ),
                _ModeCard(
                  icon: _gamingIcon,
                  title: 'Gaming mode',
                  description:
                      "Pick a game from your PC's library and play it from this computer.",
                  onPressed: () => chooseMode(true),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _ModeCard extends StatelessWidget {
  final IconData icon;
  final String title;
  final String description;
  final bool autofocus;
  final VoidCallback onPressed;

  const _ModeCard({
    required this.icon,
    required this.title,
    required this.description,
    required this.onPressed,
    this.autofocus = false,
  });

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    return _PressableCard(
      autofocus: autofocus,
      onPressed: onPressed,
      // A minimum, so that both cards match and larger text can still grow one.
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 180),
        child: SizedBox(
          width: 280,
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, size: 36),
                const SizedBox(height: 16),
                Text(translate(title), style: textTheme.titleLarge),
                const SizedBox(height: 8),
                Text(translate(description), style: textTheme.bodyMedium),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Names the mode above the home page, and leads back to the choice.
class ModeBar extends StatelessWidget {
  final bool gameMode;

  const ModeBar({Key? key, required this.gameMode}) : super(key: key);

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final textStyle = theme.textTheme.bodyMedium;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: theme.dividerColor)),
      ),
      child: Row(
        children: [
          Icon(gameMode ? _gamingIcon : _remoteIcon, size: 18),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              translate(gameMode
                  ? 'Gaming mode. Connect to your gaming PC and its game library opens.'
                  : 'Remote mode'),
              style: textStyle,
            ),
          ),
          // In the text colour: the theme's accent is too faint for text this small on a white page.
          TextButton.icon(
            style: TextButton.styleFrom(foregroundColor: textStyle?.color),
            onPressed: () => chooseMode(null),
            icon: const Icon(Icons.swap_horiz, size: 18),
            label: Text(translate('Change mode')),
          ),
        ],
      ),
    );
  }
}

/// The other computer's games as a grid of covers, laid over the session it belongs to.
class GameLibrary extends StatefulWidget {
  final FFI ffi;

  const GameLibrary({Key? key, required this.ffi}) : super(key: key);

  @override
  State<GameLibrary> createState() => _GameLibraryState();
}

class _GameLibraryState extends State<GameLibrary> {
  // Takes the keyboard from the session underneath, and keeps Tab inside this screen.
  final _focusScope = FocusScopeNode(debugLabel: 'game library');

  GameLibraryModel get _model => widget.ffi.gameLibraryModel;

  @override
  void initState() {
    super.initState();
    // After this frame, not in it: once covered, the session gives up the keyboard as the
    // frame ends, and that would cancel a request made here.
    WidgetsBinding.instance
        .addPostFrameCallback((_) => Timer.run(_takeKeyboard));
  }

  void _takeKeyboard() {
    if (mounted && !_focusScope.hasFocus) _focusScope.requestFocus();
  }

  @override
  void dispose() {
    _focusScope.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    // Rebuilds when the session's permissions change, which is what the reason depends on.
    context.watch<FfiModel>();
    final unavailableReason = _model.unavailableReason;
    // The region is opaque to the pointer, so the session underneath sees the pointer leave
    // and lets go of the keyboard. A click anywhere in the library takes the keyboard back.
    return MouseRegion(
      child: Listener(
        onPointerDown: (_) => _takeKeyboard(),
        child: _screen(theme, unavailableReason),
      ),
    );
  }

  Widget _screen(ThemeData theme, String? unavailableReason) {
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.escape): _model.close,
      },
      child: FocusScope(
        node: _focusScope,
        child: Material(
          color: theme.scaffoldBackgroundColor,
          child: Column(
            children: [
              _header(theme, canRefresh: unavailableReason == null),
              Expanded(
                child: unavailableReason != null
                    ? _Notice(text: unavailableReason)
                    : Obx(_games),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _header(ThemeData theme, {required bool canRefresh}) {
    final buttonStyle = TextButton.styleFrom(
        foregroundColor: theme.textTheme.bodyMedium?.color);
    return Padding(
      padding: const EdgeInsets.fromLTRB(32, 24, 24, 8),
      child: Row(
        children: [
          Expanded(
            child: Semantics(
              header: true,
              child: Text(translate('Game library'),
                  style: theme.textTheme.titleLarge),
            ),
          ),
          if (canRefresh)
            TextButton.icon(
              style: buttonStyle,
              onPressed: _model.refresh,
              icon: const Icon(Icons.refresh, size: 18),
              label: Text(translate('Refresh')),
            ),
          const SizedBox(width: 8),
          TextButton.icon(
            style: buttonStyle,
            onPressed: _model.close,
            icon: const Icon(Icons.close, size: 18),
            label: Text(translate('Show desktop')),
          ),
        ],
      ),
    );
  }

  Widget _games() {
    final games = _model.games.value;
    if (games == null) {
      return _Notice(
        text: translate('Getting the game list from the other computer.'),
        busy: true,
      );
    }
    if (games.isEmpty) {
      return _Notice(
        text: translate(
            'No games found. Install a game in Steam on the other computer, then refresh.'),
      );
    }
    // Room for the name under each cover, at the size the person reads text at.
    final nameHeight =
        MediaQuery.textScalerOf(context).scale(_nameLineHeight) * _nameLines;
    return GridView.builder(
      padding: const EdgeInsets.fromLTRB(32, 16, 32, 32),
      gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
        maxCrossAxisExtent: _cardWidth,
        mainAxisExtent: _coverHeight + _namePadding * 2 + nameHeight,
        crossAxisSpacing: 20,
        mainAxisSpacing: 24,
      ),
      itemCount: games.length,
      itemBuilder: (context, index) => _GameCard(
        game: games[index],
        model: _model,
        autofocus: index == 0,
      ),
    );
  }
}

class _GameCard extends StatelessWidget {
  final Game game;
  final GameLibraryModel model;
  final bool autofocus;

  const _GameCard({
    required this.game,
    required this.model,
    required this.autofocus,
  });

  @override
  Widget build(BuildContext context) {
    final nameStyle = Theme.of(context)
        .textTheme
        .bodyMedium
        ?.copyWith(fontWeight: FontWeight.w600);
    return _PressableCard(
      autofocus: autofocus,
      onPressed: () => model.launch(game),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Covers arrive one by one after the list, so each card waits for its own.
          Expanded(child: Obx(() => _cover(model.covers[game.key]))),
          Padding(
            padding: const EdgeInsets.all(_namePadding),
            child: Text(game.name,
                maxLines: _nameLines,
                overflow: TextOverflow.ellipsis,
                style: nameStyle),
          ),
        ],
      ),
    );
  }

  // The name under the card is the label either way, so neither picture is read out.
  Widget _cover(Uint8List? image) {
    const noArtwork = Center(child: Icon(_gamingIcon, size: 40));
    if (image == null) return noArtwork;
    return Image.memory(
      image,
      fit: BoxFit.cover,
      // Twice the card's width: enough for a dense screen without decoding the full file.
      cacheWidth: (_cardWidth * 2).round(),
      gaplessPlayback: true,
      excludeFromSemantics: true,
      errorBuilder: (_, __, ___) => noArtwork,
    );
  }
}

/// A card that is one button. The accent border and a slight lift mark the card under the
/// pointer or the keyboard.
class _PressableCard extends StatefulWidget {
  final VoidCallback onPressed;
  final bool autofocus;
  final Widget child;

  const _PressableCard({
    required this.onPressed,
    required this.child,
    this.autofocus = false,
  });

  @override
  State<_PressableCard> createState() => _PressableCardState();
}

class _PressableCardState extends State<_PressableCard> {
  bool _hovered = false;
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isActive = _hovered || _focused;
    final restingEdge =
        theme.textTheme.bodyMedium?.color?.withOpacity(_restingEdgeOpacity) ??
            theme.dividerColor;
    final reduceMotion = MediaQuery.of(context).disableAnimations;
    return Semantics(
      container: true,
      button: true,
      child: AnimatedScale(
        scale: isActive ? _liftScale : 1,
        duration: reduceMotion ? Duration.zero : _liftDuration,
        child: Material(
          color: theme.cardColor,
          clipBehavior: Clip.antiAlias,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(8),
            side: BorderSide(
              color: isActive ? MyTheme.accent : restingEdge,
              width: isActive ? 2 : 1,
            ),
          ),
          child: InkWell(
            autofocus: widget.autofocus,
            onTap: widget.onPressed,
            onHover: (hovered) => setState(() => _hovered = hovered),
            onFocusChange: (focused) => setState(() => _focused = focused),
            child: widget.child,
          ),
        ),
      ),
    );
  }
}

/// The library's loading, empty and unavailable states: what is happening and what to do about it.
class _Notice extends StatelessWidget {
  final String text;
  final bool busy;

  const _Notice({required this.text, this.busy = false});

  @override
  Widget build(BuildContext context) {
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (busy) ...[
                const CircularProgressIndicator(),
                const SizedBox(height: 16),
              ],
              Text(text,
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.bodyMedium),
            ],
          ),
        ),
      ),
    );
  }
}
