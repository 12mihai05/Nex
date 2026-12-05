import 'dart:ui' show SemanticsRole;

import 'package:flutter/material.dart';

/// A small, selectable subset of chat formatting, including during streaming.
class AssistantProse extends StatelessWidget {
  const AssistantProse(this.text, {super.key, required this.style});

  final String text;
  final TextStyle style;

  static final _line = RegExp(r'[^\n]*\n|[^\n]+$');
  static final _marker = RegExp(r'^ {0,3}([-+*•]|\d{1,3}[.)])[ \t]+(?=\S)');
  static final _heading = RegExp(r'^ {0,3}(#{1,6})[ \t]+(?=\S)');
  static final _inline = RegExp(
    r'(?<!\*)\*\*\*(?!\s)(.+?)(?<!\s)\*\*\*(?!\*)'
    r'|(?<!\*)\*\*(?![\s*])(.+?)(?<!\s)\*\*(?!\*)'
    r'|(?<!\*)\*(?![\s*])([^*\n]+?)(?<!\s)\*(?!\*)'
    r'|(?<!\w)__(?![\s_])(.+?)(?<!\s)__(?!\w)'
    r'|(?<!\w)_(?![\s_])([^_\n]+?)(?<!\s)_(?!\w)',
  );

  Iterable<({String marker, String body, int heading})> _sections() sync* {
    var marker = '';
    var body = '';
    for (final match in _line.allMatches(text.replaceAll('\r\n', '\n'))) {
      final line = match.group(0)!;
      final nextMarker = _marker.firstMatch(line);
      final heading = _heading.firstMatch(line);
      if (heading != null ||
          nextMarker != null ||
          (marker.isNotEmpty &&
              line.trim().isNotEmpty &&
              !line.startsWith('  '))) {
        if (body.isNotEmpty) yield (marker: marker, body: body, heading: 0);
        marker = '';
        body = '';
      }
      if (heading != null) {
        yield (
          marker: '',
          body: line.substring(heading.end),
          heading: heading.group(1)!.length,
        );
        continue;
      }
      if (nextMarker != null) {
        final value = nextMarker.group(1)!;
        marker = value.length == 1 ? '• ' : '$value ';
      }
      body += line.substring(nextMarker?.end ?? 0);
    }
    if (body.isNotEmpty) yield (marker: marker, body: body, heading: 0);
  }

  Iterable<TextSpan> _styledSpans(String value) sync* {
    var start = 0;
    for (final match in _inline.allMatches(value)) {
      yield TextSpan(text: value.substring(start, match.start));
      final emphasize = match.group(1) ?? match.group(3) ?? match.group(5);
      final strong = match.group(1) ?? match.group(2) ?? match.group(4);
      yield TextSpan(
        style: TextStyle(
          fontWeight: strong == null ? null : FontWeight.w700,
          fontStyle: emphasize == null ? null : FontStyle.italic,
        ),
        children: _styledSpans((strong ?? emphasize)!).toList(),
      );
      start = match.end;
    }
    yield TextSpan(text: value.substring(start));
  }

  Widget _body(String body, TextStyle textStyle) {
    // Keep trailing line breaks in copied text. Layout supplies the spacing
    // between sections instead of laying out empty full-height lines.
    final end = body.lastIndexOf(RegExp(r'[^\n]')) + 1;
    return Text.rich(
      TextSpan(
        children: [
          TextSpan(
            style: textStyle,
            children: _styledSpans(body.substring(0, end)).toList(),
          ),
          TextSpan(text: body.substring(end)),
        ],
      ),
      style: textStyle.copyWith(fontSize: 1, height: 1),
    );
  }

  @override
  Widget build(BuildContext context) {
    final blocks = <Widget>[];
    var items = <Widget>[];
    void finishList() {
      if (items.isEmpty) return;
      blocks.add(
        Semantics(
          role: SemanticsRole.list,
          explicitChildNodes: true,
          child: Column(children: items),
        ),
      );
      items = [];
    }

    for (final section in _sections()) {
      final heading = section.heading;
      final spaceAfter = section.body.endsWith('\n\n') ? 10.0 : 4.0;
      if (section.marker.isNotEmpty) {
        items.add(
          Semantics(
            role: SemanticsRole.listItem,
            child: Padding(
              padding: EdgeInsets.only(bottom: spaceAfter),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(section.marker, style: style),
                  Expanded(child: _body(section.body, style)),
                ],
              ),
            ),
          ),
        );
        continue;
      }
      finishList();
      blocks.add(
        Padding(
          padding: EdgeInsets.only(
            top: heading > 0 && blocks.isNotEmpty ? 6 : 0,
            bottom: spaceAfter,
          ),
          child: heading == 0
              ? _body(section.body, style)
              : Semantics(
                  headingLevel: heading,
                  child: _body(
                    section.body,
                    style.copyWith(
                      fontSize:
                          (style.fontSize ?? 16) +
                          (heading == 1
                              ? 8
                              : heading == 2
                              ? 5
                              : 2),
                      fontWeight: FontWeight.w700,
                      height: 1.3,
                    ),
                  ),
                ),
        ),
      );
    }
    finishList();
    return SelectionArea(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: blocks,
      ),
    );
  }
}
