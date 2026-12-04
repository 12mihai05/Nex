import 'package:flutter/material.dart';

/// A small, selectable subset of chat formatting, including during streaming.
class AssistantProse extends StatelessWidget {
  const AssistantProse(this.text, {super.key, required this.style});

  final String text;
  final TextStyle style;

  static final _line = RegExp(r'[^\n]*\n|[^\n]+$');
  static final _marker = RegExp(r'^ {0,3}(?:[-+*•]|\d{1,3}[.)])[ \t]+(?=\S)');
  static final _strong = RegExp(
    r'(?<!\*)\*\*(?![\s*])([^*\n]+?)(?<!\s)\*\*(?!\*)',
  );

  Iterable<({String marker, String body})> _sections() sync* {
    var marker = '';
    var body = '';
    for (final match in _line.allMatches(text.replaceAll('\r\n', '\n'))) {
      final line = match.group(0)!;
      final nextMarker = _marker.firstMatch(line)?.group(0);
      if (nextMarker != null ||
          (marker.isNotEmpty &&
              line.trim().isNotEmpty &&
              !line.startsWith('  '))) {
        if (body.isNotEmpty) yield (marker: marker, body: body);
        marker = nextMarker ?? '';
        body = '';
      }
      body += line.substring(nextMarker?.length ?? 0);
    }
    if (body.isNotEmpty) yield (marker: marker, body: body);
  }

  TextSpan _spans(String body) {
    // Keep trailing line breaks in copied text. Layout supplies the spacing
    // between sections instead of laying out empty full-height lines.
    final end = body.lastIndexOf(RegExp(r'[^\n]')) + 1;
    final value = body.substring(0, end);
    final spans = <TextSpan>[];
    var start = 0;
    for (final bold in _strong.allMatches(value)) {
      spans
        ..add(TextSpan(text: value.substring(start, bold.start)))
        ..add(
          TextSpan(
            text: bold.group(1),
            style: const TextStyle(fontWeight: FontWeight.w700),
          ),
        );
      start = bold.end;
    }
    spans.add(TextSpan(text: value.substring(start)));
    return TextSpan(
      children: [
        TextSpan(style: style, children: spans),
        TextSpan(text: body.substring(end)),
      ],
    );
  }

  Widget _body(String body) =>
      Text.rich(_spans(body), style: style.copyWith(fontSize: 1, height: 1));

  @override
  Widget build(BuildContext context) => SelectionArea(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final section in _sections())
          Padding(
            padding: EdgeInsets.only(
              bottom: section.body.endsWith('\n\n') ? 10 : 3,
            ),
            child: section.marker.isEmpty
                ? _body(section.body)
                : Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(section.marker, style: style),
                      Expanded(child: _body(section.body)),
                    ],
                  ),
          ),
      ],
    ),
  );
}
