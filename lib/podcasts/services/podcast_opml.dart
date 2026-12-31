import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:xml/xml.dart';

import '../../desktop/platform.dart';
import '../../utils/linux_files.dart';
import 'podcast_url.dart';

const _maxBytes = 1024 * 1024;
const _maxFeeds = 1000;

typedef PodcastOpmlEntry = ({String title, Uri? feed});

Future<String?> pickPodcastOpml() => isLinuxDesktop
    ? LinuxFiles.openText(['opml', 'xml'], maxBytes: _maxBytes)
    : const MethodChannel('videre/files').invokeMethod<String>('openOpml');

List<PodcastOpmlEntry> parsePodcastOpml(String text) {
  if (text.length > _maxBytes ||
      utf8.encode(text).length > _maxBytes ||
      text.contains('<!DOCTYPE')) {
    throw const FormatException('Unsupported OPML document.');
  }
  final document = XmlDocument.parse(text.replaceFirst(RegExp(r'^\uFEFF'), ''));
  final root = document.rootElement;
  final body = root.getElement('body');
  if (root.name.local != 'opml' || body == null) {
    throw const FormatException('Expected an OPML document.');
  }
  final entries = <PodcastOpmlEntry>[];
  final seen = <String>{};
  final outlines = <Iterator<XmlElement>>[
    body.findElements('outline').iterator
  ];
  while (outlines.isNotEmpty) {
    final iterator = outlines.last;
    if (!iterator.moveNext()) {
      outlines.removeLast();
      continue;
    }
    final outline = iterator.current;
    outlines.add(outline.findElements('outline').iterator);
    final link = outline.getAttribute('xmlUrl')?.trim();
    if (link == null) continue;
    Uri? feed;
    try {
      feed = PodcastUrlPolicy.parse(link);
    } on FormatException {
      // Retain invalid entries so the preview explains why they can't import.
    }
    if (!seen.add(feed?.toString() ?? link)) continue;
    if (entries.length == _maxFeeds) {
      throw const FormatException(
          'This OPML document contains too many feeds.');
    }
    final title = outline.getAttribute('title')?.trim();
    final label = title == null || title.isEmpty
        ? outline.getAttribute('text')?.trim()
        : title;
    entries.add((
      title: String.fromCharCodes((label ?? '').runes.take(300)),
      feed: feed,
    ));
  }
  return List.unmodifiable(entries);
}
