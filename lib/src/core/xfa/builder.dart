// Copyright 2021 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

import 'dart:math' as math;

import '../../shared/util.dart';
import 'namespaces.dart';
import 'setup.dart';
import 'template.dart';
import 'unknown.dart';
import 'xfa_object.dart';

class Root extends XFAObject {
  Root(XFAIds ids) : super(-1, 'root') {
    this['element'] = null;
    $ids = ids;
  }

  XFAObject? get element => prop('element');

  @override
  Root $createInstance() => Root($ids!);

  @override
  bool $onChild(XFAObject child) {
    this['element'] = child;
    return true;
  }

  @override
  void $finalize() {
    super.$finalize();
    final element = this.element;
    final template = element?['template'];
    if (template is Template) {
      // Set the root element in $ids using a symbol in order
      // to avoid conflict with real IDs.
      $ids!.root = element;

      template.$resolvePrototypes($ids!);
      template.$ids = $ids;
    }
  }
}

class Empty extends XFAObject {
  Empty() : super(-1, '');

  @override
  Empty $createInstance() => Empty();

  @override
  bool $onChild(XFAObject child) => false;
}

class Builder {
  Builder([XFANamespace? rootNameSpace]) {
    _nextNsId = NamespaceIds.entries.values.map((e) => e.id).reduce(math.max);
    _currentNamespace = rootNameSpace ?? UnknownNamespace(++_nextNsId);
  }

  final List<XFANamespace> _namespaceStack = <XFANamespace>[];
  int _nsAgnosticLevel = 0;

  // Each prefix has its own stack
  final Map<String, List<XFANamespace>> _namespacePrefixes =
      <String, List<XFANamespace>>{};
  final Map<String, XFANamespace> _namespaces = <String, XFANamespace>{};
  late int _nextNsId;
  late XFANamespace _currentNamespace;

  Root buildRoot(XFAIds ids) => Root(ids);

  XFAObject build({
    required String? nsPrefix,
    required String name,
    required XFAAttributes attributes,
    required String? namespace,
    required List<XFANamespacePrefix>? prefixes,
  }) {
    final hasNamespaceDef = namespace != null;
    if (hasNamespaceDef) {
      // Define the current namespace to use.
      _namespaceStack.add(_currentNamespace);
      _currentNamespace = _searchNamespace(namespace);
    }

    if (prefixes != null) {
      // The xml node may have namespace prefix definitions
      _addNamespacePrefix(prefixes);
    }

    final nsAttrs = attributes.nsAttributes;
    if (nsAttrs != null) {
      // Only support xfa-data namespace.
      final dataTemplate = NamespaceSetUp.datasets;
      Map<String, Map<String, String>>? xfaAttrs;
      for (final MapEntry(key: ns, value: attrs) in nsAttrs.entries) {
        final nsToUse = _getNamespaceToUse(ns);
        if (identical(nsToUse, dataTemplate)) {
          xfaAttrs = {'xfa': attrs};
          break;
        }
      }
      attributes.nsAttributes = xfaAttrs;
    }

    final namespaceToUse = _getNamespaceToUse(nsPrefix);
    final node = namespaceToUse?.$buildXFAObject(name, attributes) ?? Empty();

    if (node.$isNsAgnostic()) {
      _nsAgnosticLevel++;
    }

    // In case the node has some namespace things,
    // we must pop the different stacks.
    if (hasNamespaceDef || prefixes != null || node.$isNsAgnostic()) {
      node.$cleanup = XFACleanup(
        hasNamespace: hasNamespaceDef,
        prefixes: prefixes,
        nsAgnostic: node.$isNsAgnostic(),
      );
    }

    return node;
  }

  bool isNsAgnostic() => _nsAgnosticLevel > 0;

  XFANamespace _searchNamespace(String nsName) {
    var ns = _namespaces[nsName];
    if (ns != null) {
      return ns;
    }
    for (final MapEntry(key: name, value: entry)
        in NamespaceIds.entries.entries) {
      if (entry.check(nsName)) {
        ns = NamespaceSetUp.all[name];
        if (ns != null) {
          _namespaces[nsName] = ns;
          return ns;
        }
        // The namespace is known but not handled.
        break;
      }
    }

    ns = UnknownNamespace(++_nextNsId);
    _namespaces[nsName] = ns;
    return ns;
  }

  void _addNamespacePrefix(List<XFANamespacePrefix> prefixes) {
    for (final XFANamespacePrefix(:prefix, :value) in prefixes) {
      final namespace = _searchNamespace(value);
      (_namespacePrefixes[prefix] ??= <XFANamespace>[]).add(namespace);
    }
  }

  XFANamespace? _getNamespaceToUse(String? prefix) {
    if (prefix == null || prefix.isEmpty) {
      return _currentNamespace;
    }
    final prefixStack = _namespacePrefixes[prefix];
    if (prefixStack != null && prefixStack.isNotEmpty) {
      return prefixStack.last;
    }

    warn('Unknown namespace prefix: $prefix.');
    return null;
  }

  void clean(XFACleanup data) {
    final XFACleanup(:hasNamespace, :prefixes, :nsAgnostic) = data;
    if (hasNamespace) {
      _currentNamespace = _namespaceStack.removeLast();
    }
    if (prefixes != null) {
      for (final XFANamespacePrefix(:prefix) in prefixes) {
        _namespacePrefixes[prefix]?.removeLast();
      }
    }
    if (nsAgnostic) {
      _nsAgnosticLevel--;
    }
  }
}
