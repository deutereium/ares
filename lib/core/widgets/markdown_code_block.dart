import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:highlight/highlight.dart' as syntax;

import '../theme/hermes_theme.dart' show contrastRatio, foregroundFor;
import '../../nextgen/theme/nextgen_theme.dart';

import 'package:hermes_android/core/l10n/l10n.dart';

/// Splits raw markdown into text segments and fenced code blocks.
///
/// Returns a list of [String] (regular markdown, rendered by MarkdownBody)
/// and [MarkdownCodeBlock] (rendered with copy/wrap controls). The fenced
/// blocks are removed from the surrounding markdown so they render once,
/// with full fidelity, instead of relying on flutter_markdown's `pre`
/// builder (which leaves its internal inline state unbalanced).
List<Object> splitMarkdownCodeBlocks(String content, {bool selectable = true}) {
  final result = <Object>[];
  final regex = RegExp(
    r'```([\w+-]*)[ \t]*\r?\n([\s\S]*?)```',
    multiLine: true,
  );
  var cursor = 0;

  for (final match in regex.allMatches(content)) {
    if (match.start > cursor) {
      result.add(content.substring(cursor, match.start));
    }
    result.add(
      MarkdownCodeBlock(
        code: match.group(2)!,
        language: match.group(1)?.isEmpty ?? true ? null : match.group(1),
        selectable: selectable,
      ),
    );
    cursor = match.end;
  }

  if (cursor < content.length) {
    result.add(content.substring(cursor));
  }
  return result;
}

/// True for the fences that read like a shell transcript. They get a prompt
/// gutter and a terminal glyph instead of a generic code glyph.
bool _isShellLanguage(String? language) => switch (language?.toLowerCase()) {
  'bash' ||
  'sh' ||
  'shell' ||
  'zsh' ||
  'console' ||
  'terminal' ||
  'powershell' => true,
  _ => false,
};

/// Renders a fenced code block as a NextGen terminal card: a quiet language
/// header, Geist Mono body, and a prompt/line-number gutter. Everything is
/// drawn from [NgColors], so a palette or brightness change recolours it
/// without rebuilding the highlighted span tree.
///
/// [selectable] defaults to true so the block owns its selection in a message
/// bubble. Set it to false inside a [SelectionArea] (the select-text dialog):
/// the code then renders as plain [Text.rich] and joins the surrounding prose
/// in one continuous selection, so a drag can span the whole message.
///
/// [showCopyLabel] renders the copy control as a labelled button instead of
/// a bare icon: NextGen uses it so copying one block is an obvious single tap
/// on a phone (#288).
class MarkdownCodeBlock extends StatefulWidget {
  final String code;
  final String? language;
  final bool selectable;
  final bool showCopyLabel;

  const MarkdownCodeBlock({
    super.key,
    required this.code,
    this.language,
    this.selectable = true,
    this.showCopyLabel = false,
  });

  @override
  State<MarkdownCodeBlock> createState() => _MarkdownCodeBlockState();
}

class _MarkdownCodeBlockState extends State<MarkdownCodeBlock> {
  bool _wrap = false;

  // Cache the parser tree, never its TextStyles: a live palette change must
  // recolour an already-mounted block without reparsing its source.
  late List<syntax.Node>? _nodes = _parseCode();

  List<syntax.Node>? _parseCode() {
    final language = widget.language;
    if (language == null || widget.code.length > 60000) return null;
    try {
      return syntax.highlight.parse(widget.code, language: language).nodes;
    } catch (_) {
      // Unknown fence languages and malformed snippets remain selectable.
      return null;
    }
  }

  @override
  void didUpdateWidget(covariant MarkdownCodeBlock oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.code != widget.code ||
        oldWidget.language != widget.language) {
      _nodes = _parseCode();
    }
  }

  Color _readable(Color candidate, Color background) {
    if (contrastRatio(candidate, background) >= 4.5) return candidate;
    final foreground = foregroundFor(background);
    for (var step = 1; step <= 20; step++) {
      final adjusted = Color.lerp(candidate, foreground, step / 20)!;
      if (contrastRatio(adjusted, background) >= 4.5) return adjusted;
    }
    return foreground;
  }

  TextSpan _span(syntax.Node node, NgColors c) {
    final color = switch (node.className) {
      'comment' || 'quote' => c.textMuted,
      'keyword' || 'selector-tag' || 'built_in' => c.accentText,
      'string' || 'regexp' => c.success,
      'number' || 'literal' || 'symbol' || 'bullet' => c.warning,
      'title' || 'section' || 'name' || 'attribute' || 'attr' => c.accent,
      'addition' => c.success,
      'deletion' => c.danger,
      _ => null,
    };
    return TextSpan(
      text: node.value,
      style: color == null ? null : TextStyle(color: _readable(color, c.well)),
      children: node.children?.map((child) => _span(child, c)).toList(),
    );
  }

  TextSpan _highlighted(NgColors c) => TextSpan(
    text: _nodes == null ? widget.code : null,
    children: _nodes?.map((node) => _span(node, c)).toList(),
  );

  /// A `$` before each command and blank space for its output, or plain line
  /// numbers for non-shell fences. Hidden while wrapping (the gutter could no
  /// longer line up with folded lines).
  List<String> _gutter() {
    final lines = widget.code.split('\n');
    if (!_isShellLanguage(widget.language)) {
      return [for (var i = 1; i <= lines.length; i++) '$i'];
    }
    var continuation = false;
    final labels = <String>[];
    for (final line in lines) {
      if (continuation) {
        labels.add(' ');
      } else {
        final trimmed = line.trimLeft();
        final isCommand =
            trimmed.isNotEmpty &&
            !trimmed.startsWith('#') &&
            !trimmed.startsWith(r'$');
        labels.add(isCommand ? r'$' : ' ');
      }
      continuation = line.trimRight().endsWith('\\');
    }
    return labels;
  }

  Widget _body(BuildContext context, NgColors c) {
    final style = NgType.code.copyWith(color: _readable(c.text, c.well));
    final code = widget.selectable
        ? SelectableText.rich(_highlighted(c), style: style)
        : Text.rich(_highlighted(c), style: style);
    final scrollable = _wrap
        ? code
        : SingleChildScrollView(scrollDirection: Axis.horizontal, child: code);
    if (_wrap) return scrollable;
    final labels = _gutter();
    if (labels.length < 2) return scrollable;
    // Match NgType.code's 12.5px / 19.5px leading, including the user's text
    // scale, so the gutter stays aligned with the code at large text sizes.
    final lineHeight =
        MediaQuery.textScalerOf(context).scale(NgType.code.fontSize!) *
        (NgType.code.height ?? 1);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 20,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              for (final label in labels)
                SizedBox(
                  height: lineHeight,
                  child: Text(
                    label,
                    style: NgType.code.copyWith(
                      color: c.textMuted,
                      fontSize: 11,
                    ),
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(width: 10),
        Expanded(child: scrollable),
      ],
    );
  }

  Future<void> _copy() async {
    await Clipboard.setData(ClipboardData(text: widget.code));
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(context.l10n.code_copied),
          duration: const Duration(seconds: 2),
        ),
      );
  }

  @override
  Widget build(BuildContext context) {
    final c = NgColors.of(context);
    final shell = _isShellLanguage(widget.language);
    return Container(
      key: const Key('markdown-code-block'),
      margin: const EdgeInsets.symmetric(vertical: 6),
      decoration: BoxDecoration(
        color: c.well,
        borderRadius: BorderRadius.circular(NgRadii.md),
        border: Border.all(color: c.stroke),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            padding: const EdgeInsets.fromLTRB(12, 7, 8, 7),
            decoration: BoxDecoration(
              color: c.surface2,
              border: Border(bottom: BorderSide(color: c.stroke)),
            ),
            child: Row(
              children: [
                Container(
                  width: 26,
                  height: 26,
                  decoration: BoxDecoration(
                    color: c.accentSoft,
                    borderRadius: BorderRadius.circular(NgRadii.sm),
                  ),
                  child: Icon(
                    shell ? Icons.terminal : Icons.code,
                    size: 14,
                    color: c.accentText,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    (widget.language ?? 'code').toUpperCase(),
                    style: NgType.eyebrow.copyWith(color: c.text3),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                if (_wrap)
                  Tooltip(
                    message: context.l10n.scroll_horizontally,
                    child: IconButton(
                      icon: const Icon(Icons.swap_horiz, size: 18),
                      color: c.text3,
                      onPressed: () => setState(() => _wrap = false),
                      constraints: const BoxConstraints.tightFor(
                        width: 36,
                        height: 36,
                      ),
                    ),
                  ),
                Tooltip(
                  message: context.l10n.wrap_lines,
                  child: IconButton(
                    icon: const Icon(Icons.wrap_text, size: 18),
                    color: c.text3,
                    onPressed: () => setState(() => _wrap = true),
                    constraints: const BoxConstraints.tightFor(
                      width: 36,
                      height: 36,
                    ),
                  ),
                ),
                if (widget.showCopyLabel)
                  Flexible(
                    fit: FlexFit.loose,
                    child: Tooltip(
                      message: context.l10n.copy_code,
                      child: TextButton.icon(
                        key: const Key('markdown-code-block-copy'),
                        onPressed: _copy,
                        icon: const Icon(Icons.copy_outlined, size: 16),
                        label: Text(
                          context.l10n.copy_code,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        style: TextButton.styleFrom(
                          foregroundColor: c.accentText,
                          minimumSize: const Size(64, 36),
                          padding: const EdgeInsets.symmetric(horizontal: 10),
                          visualDensity: VisualDensity.compact,
                        ),
                      ),
                    ),
                  )
                else
                  Tooltip(
                    message: context.l10n.copy_code,
                    child: IconButton(
                      icon: const Icon(Icons.copy_outlined, size: 18),
                      color: c.text3,
                      onPressed: _copy,
                      constraints: const BoxConstraints.tightFor(
                        width: 36,
                        height: 36,
                      ),
                    ),
                  ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 10, 12),
            child: _body(context, c),
          ),
        ],
      ),
    );
  }
}
