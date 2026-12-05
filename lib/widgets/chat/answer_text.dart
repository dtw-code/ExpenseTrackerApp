/// Renders an answer the way the model wrote it.
///
/// Models write markdown whether or not anyone asked them to: `**Rs 1,615**`
/// for the figure that matters, a dash list for three options. Shown as
/// plain text the asterisks are noise, and the one number the answer is
/// about stops standing out — which is the part of the formatting that was
/// actually doing work.
///
/// This is a deliberately small subset: bold, italic, inline code, bullet
/// and numbered lines, and blank-line paragraphs. No links, no tables, no
/// images, no HTML. A model answering a question about money has no use for
/// them, and every construct supported is one more thing to get wrong while
/// a half-finished sentence is streaming in.
///
/// Streaming is why the parser is forgiving: text arrives a few characters
/// at a time, so `**Rs 1,6` is a normal intermediate state. An unclosed
/// marker styles the rest of the text rather than printing the asterisks,
/// which keeps the line from flickering as the closing pair arrives.
library;

import 'package:flutter/material.dart';

/// A run of text and how it should look.
class AnswerSpan {
  const AnswerSpan(
    this.text, {
    this.bold = false,
    this.italic = false,
    this.code = false,
  });

  final String text;
  final bool bold;
  final bool italic;
  final bool code;

  @override
  String toString() =>
      'AnswerSpan("$text"${bold ? ' bold' : ''}${italic ? ' italic' : ''}'
      '${code ? ' code' : ''})';

  @override
  bool operator ==(Object other) =>
      other is AnswerSpan &&
      other.text == text &&
      other.bold == bold &&
      other.italic == italic &&
      other.code == code;

  @override
  int get hashCode => Object.hash(text, bold, italic, code);
}

/// What kind of line this is.
enum AnswerLineKind { paragraph, bullet, numbered }

class AnswerLine {
  const AnswerLine(
    this.spans, {
    this.kind = AnswerLineKind.paragraph,
    this.marker,
  });

  final List<AnswerSpan> spans;
  final AnswerLineKind kind;

  /// For a numbered line, the number the model used — kept rather than
  /// recounted, because a model that writes 1, 2, 2 meant something.
  final String? marker;

  bool get isBlank =>
      kind == AnswerLineKind.paragraph &&
      spans.every((span) => span.text.trim().isEmpty);
}

/// Splits one line into styled runs.
///
/// Rules, in the order they are tried at each character: a backtick opens
/// code and runs to the next backtick, inside which nothing else is
/// markup; `**` toggles bold; a single `*` or `_` toggles italic, but only
/// where it is doing a marker's job — `_` inside a word is a name, and a
/// `*` with a space after it is a bullet somebody failed to put on its own
/// line.
List<AnswerSpan> answerSpans(String line) {
  final spans = <AnswerSpan>[];
  final buffer = StringBuffer();
  var bold = false;
  var italic = false;

  void flush({bool asCode = false}) {
    if (buffer.isEmpty) return;
    spans.add(
      AnswerSpan(
        buffer.toString(),
        bold: !asCode && bold,
        italic: !asCode && italic,
        code: asCode,
      ),
    );
    buffer.clear();
  }

  var i = 0;
  while (i < line.length) {
    final char = line[i];
    final next = i + 1 < line.length ? line[i + 1] : '';

    if (char == '`') {
      flush();
      final close = line.indexOf('`', i + 1);
      // An unclosed backtick while streaming: the rest is code so far.
      final end = close == -1 ? line.length : close;
      buffer.write(line.substring(i + 1, end));
      flush(asCode: true);
      i = close == -1 ? line.length : close + 1;
      continue;
    }

    if (char == '*' && next == '*') {
      flush();
      bold = !bold;
      i += 2;
      continue;
    }

    if ((char == '*' || char == '_') && _isMarker(line, i)) {
      flush();
      italic = !italic;
      i += 1;
      continue;
    }

    buffer.write(char);
    i += 1;
  }

  flush();
  return spans;
}

/// Whether a lone `*` or `_` at [index] is markup rather than a character
/// the sentence needed.
bool _isMarker(String line, int index) {
  final before = index == 0 ? '' : line[index - 1];
  final after = index + 1 < line.length ? line[index + 1] : '';

  // snake_case, file_names, tag_food: underscores between word characters
  // are part of the word.
  if (line[index] == '_') {
    final wordBefore = RegExp(r'\w').hasMatch(before);
    final wordAfter = RegExp(r'\w').hasMatch(after);
    if (wordBefore && wordAfter) return false;
  }

  // "* " at the start of a line is a bullet, not an italic.
  if (index == 0 && after == ' ') return false;

  // A marker opening a run is followed by something; one closing a run
  // follows something.
  return after != ' ' || before.isNotEmpty && before != ' ';
}

/// Splits an answer into lines, each knowing whether it is a list item.
List<AnswerLine> answerLines(String text) {
  final lines = <AnswerLine>[];

  for (final raw in text.split('\n')) {
    final line = raw.trimRight();
    final trimmed = line.trimLeft();

    final bullet = RegExp(r'^[-*•]\s+').firstMatch(trimmed);
    if (bullet != null) {
      lines.add(
        AnswerLine(
          answerSpans(trimmed.substring(bullet.end)),
          kind: AnswerLineKind.bullet,
        ),
      );
      continue;
    }

    final numbered = RegExp(r'^(\d{1,2})[.)]\s+').firstMatch(trimmed);
    if (numbered != null) {
      lines.add(
        AnswerLine(
          answerSpans(trimmed.substring(numbered.end)),
          kind: AnswerLineKind.numbered,
          marker: numbered.group(1),
        ),
      );
      continue;
    }

    // A heading is read as a bold line: the subset has no heading sizes,
    // and an answer in a chat bubble does not want them.
    final heading = RegExp(r'^#{1,6}\s+').firstMatch(trimmed);
    if (heading != null) {
      lines.add(
        AnswerLine([
          for (final span in answerSpans(trimmed.substring(heading.end)))
            AnswerSpan(
              span.text,
              bold: true,
              italic: span.italic,
              code: span.code,
            ),
        ]),
      );
      continue;
    }

    lines.add(AnswerLine(answerSpans(line)));
  }

  return lines;
}

/// An answer, formatted.
class AnswerText extends StatelessWidget {
  const AnswerText(this.text, {super.key, this.style});

  final String text;
  final TextStyle? style;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final base = style ?? theme.textTheme.bodyMedium ?? const TextStyle();
    final lines = answerLines(text);

    TextSpan spanFor(AnswerSpan span) => TextSpan(
      text: span.text,
      style: span.code
          ? base.copyWith(
              fontFamily: 'monospace',
              backgroundColor: theme.colorScheme.surfaceContainerHighest,
            )
          : base.copyWith(
              fontWeight: span.bold ? FontWeight.w700 : base.fontWeight,
              fontStyle: span.italic ? FontStyle.italic : base.fontStyle,
            ),
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final line in lines)
          if (line.isBlank)
            const SizedBox(height: 8)
          else if (line.kind == AnswerLineKind.paragraph)
            Text.rich(
              TextSpan(children: [for (final s in line.spans) spanFor(s)]),
            )
          else
            Padding(
              padding: const EdgeInsets.only(bottom: 2),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    width: 22,
                    child: Text(
                      line.kind == AnswerLineKind.bullet
                          ? '•'
                          : '${line.marker}.',
                      style: base,
                    ),
                  ),
                  Expanded(
                    child: Text.rich(
                      TextSpan(
                        children: [for (final s in line.spans) spanFor(s)],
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
