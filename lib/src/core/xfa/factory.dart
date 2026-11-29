// Copyright 2021 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

import 'dart:async';
import 'dart:typed_data';

import '../../shared/js_compat.dart';
import '../../shared/util.dart';
import 'bind.dart';
import 'data.dart';
import 'fonts.dart';
import 'parser.dart';
import 'template.dart';
import 'utils.dart';
import 'xfa_object.dart';
import 'xhtml.dart';

class XFAFactory {
  /// [data] maps the XFA packet names (`xdp:xdp`, `template`, `datasets`,
  /// ...) to their XML content.
  XFAFactory(Map<String, String> data) {
    try {
      root = XFAParser().parse(_createDocument(data));
      final binder = Binder(root!);
      form = binder.bind();
      dataHandler = DataHandler(root!, binder.getData());
      form!.$globalData!.template = form;
    } catch (e) {
      warn('XFA - an error occurred during parsing and binding: $e');
    }
  }

  XFAObject? root;
  XFAObject? form;
  DataHandler? dataHandler;
  XFAHtml? pages;
  List<List<num>> dims = <List<num>>[];

  bool isValid() => root != null && form != null;

  /// In order to avoid to block the event loop, the conversion
  /// into pages is made asynchronously.
  Future<XFAHtml?> _createPagesHelper() async {
    XFAHtml? result;
    for (final value in (form! as Template).$toPages()) {
      await Future<void>.delayed(Duration.zero);
      result = value;
    }
    return result;
  }

  Future<void> _createPages() async {
    try {
      pages = await _createPagesHelper();
      dims = [
        for (final c in pages!['children']! as List<Object?>)
          () {
            final style = ((c! as XFAHtml)['attributes']! as XFAHtml)['style']!
                as XFAStyle;
            return <num>[
              0,
              0,
              jsParseInt(style['width'] as String? ?? ''),
              jsParseInt(style['height'] as String? ?? ''),
            ];
          }(),
      ];
    } catch (e) {
      warn('XFA - an error occurred during layout: $e');
    }
  }

  List<num>? getBoundingBox(int pageIndex) =>
      pageIndex >= 0 && pageIndex < dims.length ? dims[pageIndex] : null;

  Future<int> getNumPages() async {
    if (pages == null) {
      await _createPages();
    }
    return dims.length;
  }

  void setImages(Map<String, Uint8List> images) {
    form!.$globalData!.images = images;
  }

  List<String>? setFonts(List<XFAPdfFont> fonts) {
    final globalData = form!.$globalData!;
    final fontFinder = globalData.fontFinder = FontFinder(fonts);
    final missingFonts = <String>[];
    for (var typeface in globalData.usedTypefaces) {
      typeface = stripQuotes(typeface);
      final font = fontFinder.find(typeface);
      if (font == null) {
        missingFonts.add(typeface);
      }
    }

    if (missingFonts.isNotEmpty) {
      return missingFonts;
    }

    return null;
  }

  void appendFonts(List<XFAPdfFont> fonts, Set<String> reallyMissingFonts) {
    form!.$globalData!.fontFinder!.add(fonts, reallyMissingFonts);
  }

  Future<XFAHtml?> getPages() async {
    if (pages == null) {
      await _createPages();
    }
    final result = pages;
    pages = null;
    return result;
  }

  /// [storage] maps the data node uids to annotation storage entries.
  String? serializeData(Map<String, Object?> storage) {
    return dataHandler?.serialize(storage);
  }

  static String _createDocument(Map<String, String> data) {
    if (!jsTruthy(data['/xdp:xdp'])) {
      return data['xdp:xdp'] ?? '';
    }
    return data.values.join('');
  }

  static ({XFAHtml html, String str})? getRichTextAsHtml(Object? rc) {
    if (rc is! String || rc.isEmpty) {
      return null;
    }

    try {
      var root =
          XFAParser(const XhtmlNamespace(), /* richText */ true).parse(rc);
      if (root == null) {
        return null;
      }
      if (!['body', 'xhtml'].contains(root.$nodeName)) {
        // No body, so create one.
        final newRoot = XhtmlNamespace.body(XFAAttributes());
        newRoot.$appendChild(root);
        root = newRoot;
      }

      final result = root.$toHTML();
      if (!result.success) {
        return null;
      }

      final html = result.html! as XFAHtml;
      final attributes = html['attributes'] as XFAHtml?;
      if (attributes != null) {
        final classes = attributes['class'];
        if (classes is List<String>) {
          attributes['class'] =
              classes.where((attr) => !attr.startsWith('xfa')).toList();
        }
        attributes['dir'] = 'auto';
      }

      return (html: html, str: root.$text());
    } catch (e) {
      warn('XFA - an error occurred during parsing of rich text: $e');
    }
    return null;
  }
}
