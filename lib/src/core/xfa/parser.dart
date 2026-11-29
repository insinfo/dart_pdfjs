// Copyright 2021 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

import '../../shared/util.dart';
import '../xml_parser.dart';
import 'builder.dart';
import 'namespaces.dart';
import 'xfa_object.dart';

class XFAParser extends XMLParserBase {
  XFAParser([XFANamespace? rootNameSpace, bool richText = false])
      : _builder = Builder(rootNameSpace),
        _richText = richText {
    _current = _builder.buildRoot(_ids);
  }

  final Builder _builder;
  final List<XFAObject> _stack = <XFAObject>[];
  XFAGlobalData _globalData = XFAGlobalData();
  final XFAIds _ids = XFAIds();
  late XFAObject _current;
  int _errorCode = XMLParserErrorCode.noError;
  static final RegExp _whiteRegex = RegExp(r'^\s+$');
  static final RegExp _nbsps = RegExp('\xa0+');
  final bool _richText;

  XFAObject? parse(String data) {
    parseXml(data);

    if (_errorCode != XMLParserErrorCode.noError) {
      return null;
    }

    _current.$finalize();

    final current = _current;
    return current is Root ? current.element : null;
  }

  @override
  void onText(String text) {
    // Normally by definition a &nbsp is unbreakable
    // but in real life Acrobat can break strings on &nbsp.
    text = text.replaceAllMapped(
      _nbsps,
      (match) => '${match.group(0)!.substring(1)} ',
    );
    if (_richText || _current.$acceptWhitespace()) {
      _current.$onText(text, _richText);
      return;
    }

    if (_whiteRegex.hasMatch(text)) {
      return;
    }
    _current.$onText(text.trim());
  }

  @override
  void onCdata(String text) {
    _current.$onText(text);
  }

  (String?, List<XFANamespacePrefix>?, XFAAttributes) _mkAttributes(
    List<XMLAttribute> attributes,
    String tagName,
  ) {
    // Transform attributes into an object and get out
    // namespaces information.
    String? namespace;
    List<XFANamespacePrefix>? prefixes;
    final attributeObj = XFAAttributes();
    for (final XMLAttribute(:name, :value) in attributes) {
      if (name == 'xmlns') {
        if (namespace == null) {
          namespace = value;
        } else {
          warn('XFA - multiple namespace definition in <$tagName>');
        }
      } else if (name.startsWith('xmlns:')) {
        final prefix = name.substring('xmlns:'.length);
        (prefixes ??= <XFANamespacePrefix>[])
            .add(XFANamespacePrefix(prefix, value));
      } else {
        final i = name.indexOf(':');
        if (i == -1) {
          attributeObj[name] = value;
        } else {
          // Attributes can have their own namespace.
          // For example in data, we can have <foo xfa:dataNode="dataGroup"/>
          final nsAttrs =
              attributeObj.nsAttributes ??= <String, Map<String, String>>{};
          final ns = name.substring(0, i);
          final attrName = name.substring(i + 1);
          final attrs = nsAttrs[ns] ??= <String, String>{};
          attrs[attrName] = value;
        }
      }
    }

    return (namespace, prefixes, attributeObj);
  }

  (String, String?) _getNameAndPrefix(String name, bool nsAgnostic) {
    final i = name.indexOf(':');
    if (i == -1) {
      return (name, null);
    }
    return (name.substring(i + 1), nsAgnostic ? '' : name.substring(0, i));
  }

  @override
  void onBeginElement(
    String tagName,
    List<XMLAttribute> attributes,
    bool isEmpty,
  ) {
    final (namespace, prefixes, attributesObj) =
        _mkAttributes(attributes, tagName);
    final (name, nsPrefix) =
        _getNameAndPrefix(tagName, _builder.isNsAgnostic());
    final node = _builder.build(
      nsPrefix: nsPrefix,
      name: name,
      attributes: attributesObj,
      namespace: namespace,
      prefixes: prefixes,
    );
    node.$globalData = _globalData;

    if (isEmpty) {
      // No children: just push the node into its parent.
      node.$finalize();
      if (_current.$onChild(node)) {
        node.$setId(_ids);
      }
      node.$clean(_builder);
      return;
    }

    _stack.add(_current);
    _current = node;
  }

  @override
  void onEndElement(String name) {
    final node = _current;
    if (node.$isCDATAXml() && node.$content is String) {
      final parser = XFAParser();
      parser._globalData = _globalData;
      final root = parser.parse(node.$content as String);
      node.$content = null;
      if (root != null) {
        node.$onChild(root);
      }
    }

    node.$finalize();
    _current = _stack.removeLast();
    if (_current.$onChild(node)) {
      node.$setId(_ids);
    }
    node.$clean(_builder);
  }

  @override
  void onError(int code) {
    _errorCode = code;
  }
}
