import 'dart:async';

import 'package:flutter/material.dart';

/// Shared animated-instruction + flow-progress primitives, used by both
/// user-facing flows that walk a person through physical steps:
///
///   * the Share-APK screen (`lib/share_handler.dart`) — sender waits, friend
///     opens the address, APK is prepared, download is permitted;
///   * the TV connect sheet (removed; its flow now runs on the hero card) — Scan, Pair,
///     Connect, Stream.
///
/// Both used to be *static*: a frozen paragraph of instructions and (on the
/// share screen) a fixed white panel whose contents never changed as the flow
/// advanced. The point of these widgets is that progress is visible — the stage
/// you are on is the stage that is open, lit and explained.
///
/// Deliberately no extra dependency (`animated_text_kit` et al): the two
/// effects needed here — a sentence that cross-fades on a timer and a step card
/// that expands as the flow reaches it — are a handful of built-in animation
/// widgets, and adding a package for them would be the only reason this file
/// has a non-Flutter import.

/// Accent shared with the rest of the app's flow surfaces (`#EC5D10`).
const Color kFlowAccent = Color(0xFFEC5D10);

/// Status of a single stage in a flow.
///
/// The colour ladder is the one agreed for the TV flow: grey (not reached) →
/// yellow (being worked on now) → green (done) → accent red (failed).
enum FlowStepStatus { pending, active, done, failed }

/// Colour for [status] on a dark surface (the TV sheet is dark).
Color flowStatusColour(FlowStepStatus status, {bool dark = true}) {
  switch (status) {
    case FlowStepStatus.pending:
      return dark ? Colors.white24 : Colors.black26;
    case FlowStepStatus.active:
      return const Color(0xFFFBBF24);
    case FlowStepStatus.done:
      return const Color(0xFF4ADE80);
    case FlowStepStatus.failed:
      return kFlowAccent;
  }
}

/// One stage of a flow: what it is called, what the human has to do, the
/// evidence lines behind it (the CLI menu's `STEP_HELP` wording, where one
/// exists) and any live payload for the stage.
class FlowStep {
  final String title;

  /// One-sentence instruction, shown when the stage is open.
  final String body;

  /// Optional `STEP_HELP`-style evidence lines, shown as a monospace list.
  final List<String> details;

  final FlowStepStatus status;

  /// Live, stage-specific content (the TV pairing-code entry, the APK transfer
  /// bar, …). Only built when the stage is open.
  final Widget? child;

  const FlowStep({
    required this.title,
    required this.body,
    this.details = const <String>[],
    this.status = FlowStepStatus.pending,
    this.child,
  });
}

/// An instruction sentence that fades/slides to the next one on a timer.
///
/// Behaviour:
///   * auto-advances every [interval] while [play] is true;
///   * a tap advances immediately (and restarts the timer), so a reader who is
///     ready does not have to wait for every sentence;
///   * under reduced motion (`MediaQuery.disableAnimations`, i.e. the OS
///     "remove animations" setting) it stops being a carousel altogether and
///     prints every sentence at once as a static list — motion-sensitive users
///     still get the complete instructions, they just do not get them one at a
///     time. That is why [sentences] must read sensibly as a list and not as a
///     single wrapping paragraph.
class AnimatedSentence extends StatefulWidget {
  const AnimatedSentence({
    super.key,
    required this.sentences,
    this.interval = const Duration(seconds: 4),
    this.textAlign = TextAlign.center,
    this.style,
    this.dark = true,
    this.play = true,
    this.showDots = true,
    this.showIcon = true,
  });

  final List<String> sentences;
  final Duration interval;
  final TextAlign textAlign;
  final TextStyle? style;

  /// Dark surface (TV sheet) vs light surface (share screen).
  final bool dark;

  /// When false the carousel stops advancing but still shows a sentence.
  final bool play;

  final bool showDots;
  final bool showIcon;

  @override
  State<AnimatedSentence> createState() => _AnimatedSentenceState();
}

class _AnimatedSentenceState extends State<AnimatedSentence> {
  int _index = 0;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _restartTimer();
  }

  @override
  void didUpdateWidget(covariant AnimatedSentence old) {
    super.didUpdateWidget(old);
    // Length changes (a stage opening adds a sentence) must not leave the index
    // pointing past the end.
    if (widget.sentences.length != old.sentences.length) {
      _index = widget.sentences.isEmpty
          ? 0
          : _index.clamp(0, widget.sentences.length - 1);
    }
    if (widget.play != old.play ||
        widget.interval != old.interval ||
        widget.sentences.length != old.sentences.length) {
      _restartTimer();
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  /// No timer while stopped: a sentence nobody is waiting on must not keep
  /// waking the isolate to rebuild something already on screen.
  void _restartTimer() {
    _timer?.cancel();
    if (!widget.play || widget.sentences.length < 2) return;
    _timer = Timer.periodic(widget.interval, (_) => _advance());
  }

  void _advance() {
    if (!mounted) return;
    setState(() => _index = (_index + 1) % widget.sentences.length);
  }

  void _tapAdvance() {
    if (widget.sentences.length < 2) return;
    setState(() => _index = (_index + 1) % widget.sentences.length);
    _restartTimer();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.sentences.isEmpty) return const SizedBox.shrink();

    final bodyStyle =
        (widget.style ?? Theme.of(context).textTheme.bodyMedium ?? const TextStyle())
            .copyWith(
      color: widget.dark ? Colors.white70 : Colors.black54,
      height: 1.4,
    );

    // Read the flag on every build (cheap) rather than listening for it: the
    // setting can be toggled while the app is open, and the next frame should
    // already honour it.
    if (MediaQuery.of(context).disableAnimations) return _buildStatic(bodyStyle);

    final sentence = widget.sentences[_index.clamp(0, widget.sentences.length - 1)];

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: _tapAdvance,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              if (widget.showIcon) ...[
                Icon(
                  Icons.tips_and_updates_outlined,
                  size: 15,
                  color: kFlowAccent.withOpacity(0.9),
                ),
                const SizedBox(width: 8),
              ],
              Flexible(
                child: AnimatedSwitcher(
                  duration: const Duration(milliseconds: 320),
                  switchInCurve: Curves.easeOut,
                  switchOutCurve: Curves.easeIn,
                  transitionBuilder: (child, animation) => FadeTransition(
                    opacity: animation,
                    child: SlideTransition(
                      position: Tween<Offset>(
                        begin: const Offset(0, 0.25),
                        end: Offset.zero,
                      ).animate(animation),
                      child: child,
                    ),
                  ),
                  // The index is the key: without it the switcher treats every
                  // sentence as "the same child" and swaps the text in place
                  // with no transition at all.
                  child: Text(
                    sentence,
                    key: ValueKey<int>(_index),
                    textAlign: widget.textAlign,
                    style: bodyStyle,
                  ),
                ),
              ),
            ],
          ),
          if (widget.showDots && widget.sentences.length > 1) ...[
            const SizedBox(height: 8),
            _buildDots(),
          ],
        ],
      ),
    );
  }

  /// Reduced-motion rendering: every sentence, no motion, still complete.
  Widget _buildStatic(TextStyle bodyStyle) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final s in widget.sentences)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Container(
                    width: 5,
                    height: 5,
                    decoration: const BoxDecoration(
                      shape: BoxShape.circle,
                      color: kFlowAccent,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(s, textAlign: widget.textAlign, style: bodyStyle),
                ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _buildDots() {
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        for (var i = 0; i < widget.sentences.length; i++)
          AnimatedContainer(
            duration: const Duration(milliseconds: 250),
            margin: const EdgeInsets.symmetric(horizontal: 3),
            width: i == _index ? 14 : 5,
            height: 5,
            decoration: BoxDecoration(
              color: i == _index
                  ? kFlowAccent
                  : (widget.dark ? Colors.white24 : Colors.black26),
              borderRadius: BorderRadius.circular(3),
            ),
          ),
      ],
    );
  }
}

/// A numbered, CLI-menu-style list of flow stages where **the stage the flow is
/// currently on is the stage that is open**, and the ones behind it are ticked
/// off. This is the on-screen equivalent of the terminal menu in
/// `android_tv_cli/phone_cli_menu.py` — `[1] Scan`, `[2] Pair`, … — with the
/// `STEP_HELP` text under each stage instead of next to it.
///
/// Expansion is driven two ways, and the difference matters:
///   * [autoExpandIndex] is *progression*: the caller recomputes it from real
///     state (a device found, a PIN delivered, a session open) and the matching
///     stage opens by itself;
///   * tapping a header is *peeking*: it opens any stage so the human can read
///     it, and the peek is dropped the moment progression moves the flow on —
///     so a tap can never leave the list pointing at a stage the app is not
///     actually on.
///
/// Tapping never *runs* a stage. Actions stay on the real buttons, because a
/// step header that silently fires a network/pairing call is the kind of thing
/// that turns a mis-tap into a half-finished pairing. If that is ever wanted it
/// belongs in [onStepTap] — the hook is here and is deliberately unused by
/// default.
class FlowStepList extends StatefulWidget {
  const FlowStepList({
    super.key,
    required this.steps,
    this.autoExpandIndex,
    this.dark = true,
    this.onStepTap,
  });

  final List<FlowStep> steps;

  /// Stage the flow is on right now; opens automatically. `null` = nothing open.
  final int? autoExpandIndex;

  /// Dark surface (TV sheet) vs light surface (share screen).
  final bool dark;

  /// Optional action when a header is tapped, in addition to the peek.
  final void Function(int index)? onStepTap;

  @override
  State<FlowStepList> createState() => _FlowStepListState();
}

class _FlowStepListState extends State<FlowStepList> {
  int? _peekIndex;
  int? _lastAutoIndex;

  @override
  void initState() {
    super.initState();
    _lastAutoIndex = widget.autoExpandIndex;
  }

  @override
  void didUpdateWidget(covariant FlowStepList old) {
    super.didUpdateWidget(old);
    // Progression wins over a peek: when the flow moves, drop the peek so the
    // list opens on the stage that is genuinely active.
    if (widget.autoExpandIndex != _lastAutoIndex) {
      _lastAutoIndex = widget.autoExpandIndex;
      _peekIndex = null;
    }
  }

  int? get _openIndex => _peekIndex ?? widget.autoExpandIndex;

  void _toggle(int index) {
    setState(() {
      _peekIndex = _peekIndex == index ? null : index;
    });
    widget.onStepTap?.call(index);
  }

  Color get _primaryText => widget.dark ? Colors.white : Colors.black87;
  Color get _secondaryText =>
      widget.dark ? Colors.white.withOpacity(0.6) : Colors.black54;
  Color get _faintText =>
      widget.dark ? Colors.white.withOpacity(0.28) : Colors.black38;

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var i = 0; i < widget.steps.length; i++) ...[
          if (i > 0) const SizedBox(height: 6),
          _buildStep(i),
        ],
      ],
    );
  }

  Widget _buildStep(int index) {
    final step = widget.steps[index];
    final open = _openIndex == index;
    final colour = flowStatusColour(step.status, dark: widget.dark);

    return AnimatedContainer(
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOut,
      decoration: BoxDecoration(
        color: open ? colour.withOpacity(widget.dark ? 0.10 : 0.08) : null,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: colour.withOpacity(open ? 0.55 : 0.22),
          width: open ? 1.4 : 1.0,
        ),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          InkWell(
            onTap: () => _toggle(index),
            borderRadius: BorderRadius.circular(12),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
              child: Row(
                children: [
                  _buildIndexBadge(index, colour, open),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      step.title,
                      style: TextStyle(
                        color: open ? _primaryText : _secondaryText,
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                        fontFamily: 'monospace',
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  _buildStatusDot(colour, open, step.status),
                  const SizedBox(width: 6),
                  // '▾'/'▸' rather than a chevron icon: this is a terminal-style
                  // list and it should read as one at a glance.
                  Text(
                    open ? '▾' : '▸',
                    style: TextStyle(color: _faintText, fontSize: 12),
                  ),
                ],
              ),
            ),
          ),
          AnimatedSize(
            duration: const Duration(milliseconds: 260),
            curve: Curves.easeOut,
            alignment: Alignment.topLeft,
            child: open
                ? _buildBody(step)
                : const SizedBox(width: double.infinity, height: 0),
          ),
        ],
      ),
    );
  }

  /// The `[1]` badge the terminal menu uses, so the list is scannable and the
  /// numbering is stable between the phone and the CLI.
  Widget _buildIndexBadge(int index, Color colour, bool open) {
    return Container(
      width: 20,
      height: 20,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: colour.withOpacity(open ? 0.22 : 0.10),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        '${index + 1}',
        style: TextStyle(
          color: open ? colour : _secondaryText,
          fontSize: 11,
          fontWeight: FontWeight.w700,
          fontFamily: 'monospace',
        ),
      ),
    );
  }

  Widget _buildStatusDot(Color colour, bool open, FlowStepStatus status) {
    return AnimatedContainer(
      duration: const Duration(milliseconds: 250),
      width: 9,
      height: 9,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: colour,
        // Only the *working* stage glows: a pulsing halo on a done or pending
        // stage would claim activity that is not happening.
        boxShadow: open && status == FlowStepStatus.active
            ? [BoxShadow(color: colour.withOpacity(0.55), blurRadius: 7)]
            : null,
      ),
    );
  }

  Widget _buildBody(FlowStep step) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 0, 10, 10),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            step.body,
            style: TextStyle(color: _secondaryText, fontSize: 12, height: 1.45),
          ),
          if (step.details.isNotEmpty) ...[
            const SizedBox(height: 8),
            for (final d in step.details)
              Padding(
                padding: const EdgeInsets.only(bottom: 3),
                child: Text(
                  '· $d',
                  style: TextStyle(
                    color: _faintText,
                    fontSize: 10.5,
                    height: 1.4,
                    fontFamily: 'monospace',
                  ),
                ),
              ),
          ],
          if (step.child != null) ...[
            const SizedBox(height: 10),
            step.child!,
          ],
        ],
      ),
    );
  }
}
