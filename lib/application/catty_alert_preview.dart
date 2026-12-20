import 'package:flutter/widgets.dart' show StringCharacters;
import 'package:markdown/markdown.dart' as md;

/// The island and the notification share a short, plain-text summary.
/// Leave the original Markdown (including tables and code) in the chat.
String cattyAlertPreview(String message) {
  if (message.trim().isEmpty) return '';
  final document = md.Document(
    extensionSet: md.ExtensionSet.gitHubFlavored,
    encodeHtml: false,
  );
  // Bound the work even for very large responses. A preview is optional
  // and must never turn a successful reply into an error.
  try {
    final blocks = document.parse(clipAlertText(message, 4096));
    String? heading;
    for (final block in blocks.whereType<md.Element>()) {
      if (block.tag == 'pre' || block.tag == 'table') continue;
      if (block.tag == 'ul' || block.tag == 'ol') {
        final first = block.children?.firstOrNull;
        if (first is md.Element && first.tag == 'li') {
          return clipAlertText(_plainText(first), 120);
        }
        continue;
      }
      final line = _plainText(block);
      if (line.isEmpty) continue;
      if (block.tag == 'p') return clipAlertText(line, 120);
      if (block.tag.startsWith('h')) heading ??= line;
    }
    return clipAlertText(heading ?? '', 120);
  } catch (_) {
    return '';
  }
}

String _plainText(md.Element block) =>
    block.textContent.replaceAll(RegExp(r'\s+'), ' ').trim();

/// Keep the payload bounded in UTF-16 units without splitting an emoji,
/// a surrogate pair or a letter from its combining mark.
String clipAlertText(String text, int limit) {
  if (text.length <= limit) return text;
  var end = 0;
  for (final character in text.characters) {
    if (end + character.length > limit) break;
    end += character.length;
  }
  return '${text.substring(0, end)}…';
}
