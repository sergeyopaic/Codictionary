import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../theme/app_tokens.dart';
import '../../widgets/failure_text.dart';
import '../dictionary_view_model.dart';
import '../../l10n/app_strings.dart';

/// Opens the word details (AI explanation) as a dialog on wide screens and as
/// a bottom sheet on narrow ones.
Future<void> showWordDetails(
  BuildContext context, {
  required DictionaryViewModel vm,
  required String wordId,
  required VoidCallback onEdit,
  required VoidCallback onDelete,
}) {
  final size = MediaQuery.sizeOf(context);
  final details = WordDetails(
    vm: vm,
    wordId: wordId,
    onEdit: onEdit,
    onDelete: onDelete,
  );
  if (AppBreakpoints.isWide(context)) {
    return showDialog<void>(
      context: context,
      builder: (_) => _DetailsDialog(
        vm: vm,
        wordId: wordId,
        onEdit: onEdit,
        onDelete: onDelete,
      ),
    );
  }
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (_) => SizedBox(
      height: size.height * 0.82,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(
          AppSpacing.xl,
          0,
          AppSpacing.xl,
          AppSpacing.xl,
        ),
        child: details,
      ),
    ),
  );
}

/// The details dialog on wide screens. Explanations are long reads, so it
/// uses most of the window, and grows further for the in-depth one.
class _DetailsDialog extends StatefulWidget {
  const _DetailsDialog({
    required this.vm,
    required this.wordId,
    required this.onEdit,
    required this.onDelete,
  });

  final DictionaryViewModel vm;
  final String wordId;
  final VoidCallback onEdit;
  final VoidCallback onDelete;

  @override
  State<_DetailsDialog> createState() => _DetailsDialogState();
}

class _DetailsDialogState extends State<_DetailsDialog> {
  static const _margin = 48.0;
  bool _inDepth = false;

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final room = Size(
      math.max(0, size.width - 2 * _margin),
      math.max(0, size.height - 2 * _margin),
    );
    final target = _inDepth
        ? Size(math.min(1000, room.width), math.min(1000, room.height))
        : Size(math.min(820, room.width), math.min(760, room.height));
    return Dialog(
      insetPadding: const EdgeInsets.all(_margin),
      child: AnimatedContainer(
        duration: MediaQuery.disableAnimationsOf(context)
            ? Duration.zero
            : AppMotion.medium,
        curve: AppMotion.emphasized,
        width: target.width,
        height: target.height,
        padding: const EdgeInsets.all(AppSpacing.xl),
        child: WordDetails(
          vm: widget.vm,
          wordId: widget.wordId,
          onEdit: widget.onEdit,
          onDelete: widget.onDelete,
          onInDepthChanged: (v) => setState(() => _inDepth = v),
        ),
      ),
    );
  }
}

class WordDetails extends StatefulWidget {
  const WordDetails({
    super.key,
    required this.vm,
    required this.wordId,
    required this.onEdit,
    required this.onDelete,
    this.onInDepthChanged,
  });

  final DictionaryViewModel vm;
  final String wordId;
  final VoidCallback onEdit;
  final VoidCallback onDelete;

  /// Called when the user switches between the quick and in-depth tabs.
  final ValueChanged<bool>? onInDepthChanged;

  @override
  State<WordDetails> createState() => _WordDetailsState();
}

class _WordDetailsState extends State<WordDetails> {
  int _tab = 0;
  // Generation state lives in the view model, so a generation started
  // elsewhere (e.g. right after adding the word) shows here too.
  void _regenerateShort() =>
      widget.vm.regenerateShortExplanation(widget.wordId);

  void _generateLong() => widget.vm.generateLongExplanation(widget.wordId);

  bool _canRetry(ExplanationKind kind) {
    final e = widget.vm.generationError(widget.wordId, kind);
    return e == null || failureRetryHelps(e);
  }

  String? _errorText(ExplanationKind kind) {
    final e = widget.vm.generationError(widget.wordId, kind);
    return e == null ? null : _describe(e);
  }

  /// User-facing text for a failed generation. Never shows raw provider
  /// responses or exception dumps.
  String _describe(Object e) => context.s.failureMessage(e);

  void _close(VoidCallback then) {
    Navigator.of(context).pop();
    then();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.vm,
      builder: (context, _) {
        final word = widget.vm.wordById(widget.wordId);
        if (word == null) return const SizedBox.shrink();
        final theme = Theme.of(context);
        final scheme = theme.colorScheme;
        final isShort = _tab == 0;
        final kind = isShort ? ExplanationKind.short : ExplanationKind.long;
        final text = isShort ? word.shortExplanation : word.longExplanation;

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SelectableText(
                        word.source,
                        style: theme.textTheme.headlineMedium,
                      ),
                      const SizedBox(height: AppSpacing.xs),
                      SelectableText(
                        word.target.isEmpty ? '—' : word.target,
                        style: theme.textTheme.titleLarge?.copyWith(
                          color: scheme.secondary,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: context.s.editWord,
                  onPressed: () => _close(widget.onEdit),
                  icon: const Icon(Icons.edit_outlined),
                ),
                IconButton(
                  tooltip: context.s.delete,
                  onPressed: () => _close(widget.onDelete),
                  icon: Icon(Icons.delete_outline_rounded, color: scheme.error),
                ),
                if (AppBreakpoints.isWide(context))
                  IconButton(
                    tooltip: context.s.close,
                    onPressed: () => Navigator.of(context).pop(),
                    icon: const Icon(Icons.close_rounded),
                  ),
              ],
            ),
            const SizedBox(height: AppSpacing.xl),
            Align(
              alignment: Alignment.centerLeft,
              child: SegmentedButton<int>(
                showSelectedIcon: false,
                segments: [
                  ButtonSegment(
                    value: 0,
                    icon: Icon(Icons.bolt_rounded),
                    label: Text(context.s.quick),
                  ),
                  ButtonSegment(
                    value: 1,
                    icon: Icon(Icons.article_outlined),
                    label: Text(context.s.inDepth),
                  ),
                ],
                selected: {_tab},
                onSelectionChanged: (s) {
                  setState(() => _tab = s.first);
                  widget.onInDepthChanged?.call(_tab == 1);
                },
              ),
            ),
            const SizedBox(height: AppSpacing.lg),
            Expanded(
              child: AnimatedSwitcher(
                duration: AppMotion.medium,
                child: _ExplanationPanel(
                  key: ValueKey(_tab),
                  title: isShort
                      ? context.s.quickExplanation
                      : context.s.inDepthExplanation,
                  color: isShort
                      ? scheme.secondaryContainer
                      : scheme.tertiaryContainer,
                  text: text,
                  loading: widget.vm.isGenerating(widget.wordId, kind),
                  error: _errorText(kind),
                  canRetry: _canRetry(kind),
                  emptyLabel: isShort
                      ? context.s.generateExplanation
                      : context.s.generateInDepth,
                  onGenerate: isShort ? _regenerateShort : _generateLong,
                  aiAvailable: widget.vm.aiAvailable,
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

class _ExplanationPanel extends StatefulWidget {
  const _ExplanationPanel({
    super.key,
    required this.title,
    required this.color,
    required this.text,
    required this.loading,
    required this.error,
    required this.emptyLabel,
    required this.onGenerate,
    required this.aiAvailable,
    this.canRetry = true,
  });

  final String title;
  final Color color;
  final String? text;
  final bool loading;
  final String? error;
  final String emptyLabel;
  final VoidCallback onGenerate;

  /// False in local mode: nothing can be generated, so nothing is offered.
  final bool aiAvailable;

  /// False when repeating cannot help (missing or rejected key): no
  /// "Try again" button then, only the advice.
  final bool canRetry;

  @override
  State<_ExplanationPanel> createState() => _ExplanationPanelState();
}

class _ExplanationPanelState extends State<_ExplanationPanel> {
  bool _copied = false;
  Timer? _copiedTimer;

  @override
  void dispose() {
    _copiedTimer?.cancel();
    super.dispose();
  }

  Future<void> _copy(String text) async {
    await Clipboard.setData(ClipboardData(text: text));
    if (!mounted) return;
    setState(() => _copied = true);
    _copiedTimer?.cancel();
    _copiedTimer = Timer(const Duration(milliseconds: 1500), () {
      if (mounted) setState(() => _copied = false);
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final text = widget.text?.trim();
    final hasText = text != null && text.isNotEmpty;

    Widget body;
    if (widget.loading) {
      body = const _ThinkingPlaceholder();
    } else if (widget.error != null) {
      body = _Message(
        icon: Icons.cloud_off_rounded,
        text: widget.error!,
        action: widget.canRetry
            ? FilledButton.tonalIcon(
                onPressed: widget.onGenerate,
                icon: const Icon(Icons.refresh_rounded),
                label: Text(context.s.tryAgain),
              )
            : null,
      );
    } else if (!hasText && !widget.aiAvailable) {
      body = _Message(
        icon: Icons.cloud_off_rounded,
        text: context.s.aiOffInSheet,
      );
    } else if (!hasText) {
      body = _Message(
        icon: Icons.auto_awesome_rounded,
        text: context.s.noExplanationYet,
        action: FilledButton.tonalIcon(
          onPressed: widget.onGenerate,
          icon: const Icon(Icons.auto_awesome_rounded),
          label: Text(widget.emptyLabel),
        ),
      );
    } else {
      body = SingleChildScrollView(
        child: SelectableText(
          text,
          style: theme.textTheme.bodyLarge?.copyWith(height: 1.6),
        ),
      );
    }

    return Container(
      decoration: BoxDecoration(
        color: widget.color.withValues(alpha: 0.4),
        borderRadius: BorderRadius.circular(AppRadius.lg),
        border: Border.all(color: widget.color),
      ),
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.lg,
        AppSpacing.md,
        AppSpacing.sm,
        AppSpacing.lg,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: scheme.surfaceContainerLowest,
                ),
                padding: const EdgeInsets.all(3),
                child: Image.asset(
                  // Decorative: a text next to it says the same.
                  excludeFromSemantics: true,

                  CodyArt.reading,
                  filterQuality: FilterQuality.high,
                ),
              ),
              const SizedBox(width: AppSpacing.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      context.s.codyExplains,
                      style: theme.textTheme.titleSmall,
                    ),
                    Text(
                      widget.title,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              if (hasText && !widget.loading)
                IconButton(
                  tooltip: _copied ? context.s.copied : context.s.copy,
                  onPressed: () => _copy(text),
                  icon: Icon(
                    _copied ? Icons.check_rounded : Icons.copy_rounded,
                    size: 20,
                  ),
                ),
              if (hasText && !widget.loading && widget.aiAvailable) ...[
                IconButton(
                  tooltip: context.s.regenerate,
                  onPressed: widget.onGenerate,
                  icon: const Icon(Icons.refresh_rounded, size: 20),
                ),
              ],
            ],
          ),
          const SizedBox(height: AppSpacing.md),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.only(right: AppSpacing.sm),
              child: body,
            ),
          ),
        ],
      ),
    );
  }
}

class _Message extends StatelessWidget {
  const _Message({required this.icon, required this.text, this.action});

  final IconData icon;
  final String text;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 32, color: theme.colorScheme.tertiary),
            const SizedBox(height: AppSpacing.md),
            Text(
              text,
              textAlign: TextAlign.center,
              maxLines: 4,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            if (action != null) ...[
              const SizedBox(height: AppSpacing.lg),
              action!,
            ],
          ],
        ),
      ),
    );
  }
}

/// Pulsing skeleton lines shown while the AI is generating text.
class _ThinkingPlaceholder extends StatefulWidget {
  const _ThinkingPlaceholder();

  @override
  State<_ThinkingPlaceholder> createState() => _ThinkingPlaceholderState();
}

class _ThinkingPlaceholderState extends State<_ThinkingPlaceholder>
    with SingleTickerProviderStateMixin {
  late final AnimationController _pulse = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 900),
  )..repeat(reverse: true);

  @override
  void dispose() {
    _pulse.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    const widths = [1.0, 0.92, 0.97, 0.6];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          context.s.codyThinking,
          style: theme.textTheme.bodyMedium?.copyWith(
            color: scheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: AppSpacing.md),
        FadeTransition(
          opacity: Tween(begin: 0.35, end: 0.9).animate(_pulse),
          child: Column(
            children: [
              for (final w in widths)
                Padding(
                  padding: const EdgeInsets.only(bottom: AppSpacing.sm),
                  child: FractionallySizedBox(
                    alignment: Alignment.centerLeft,
                    widthFactor: w,
                    child: Container(
                      height: 14,
                      decoration: BoxDecoration(
                        color: scheme.surfaceContainerLowest,
                        borderRadius: BorderRadius.circular(7),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}
