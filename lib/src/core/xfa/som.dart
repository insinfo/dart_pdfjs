// Copyright 2021 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

import '../../shared/js_compat.dart';
import '../../shared/util.dart';
import 'xfa_object.dart';

final RegExp _namePattern = RegExp(r'^[^.[]+');
final RegExp _indexPattern = RegExp(r'^[^\]]+');

abstract final class _Operators {
  static const int dot = 0;
  static const int dotDot = 1;
  static const int dotHash = 2;
  static const int dotBracket = 3;
  static const int dotParen = 4;
}

/// An element of a parsed SOM expression.
class SomPathElement {
  SomPathElement({
    required this.name,
    required this.cacheName,
    required this.operator,
    this.index = 0,
  });

  final String name;
  final String cacheName;
  final int operator;

  /// The index (`double.infinity` for `[*]`).
  num index;
}

XFAObject? _rootChild(XFAObject? root, String name) {
  final value = root?[name];
  return value is XFAObject ? value : null;
}

XFAObject? _dataRoot(XFAObject? root) {
  final datasets = _rootChild(root, 'datasets');
  return datasets != null ? _rootChild(datasets, 'data') : root;
}

final Map<String, XFAObject? Function(XFAObject? root, XFAObject? current)>
    _shortcuts = {
  r'$data': (root, current) => _dataRoot(root),
  r'$record': (root, current) {
    final children = _dataRoot(root)?.$getChildren();
    return children == null || children.isEmpty ? null : children[0];
  },
  r'$template': (root, current) => _rootChild(root, 'template'),
  r'$connectionSet': (root, current) => _rootChild(root, 'connectionSet'),
  r'$form': (root, current) => _rootChild(root, 'form'),
  r'$layout': (root, current) => _rootChild(root, 'layout'),
  r'$host': (root, current) => _rootChild(root, 'host'),
  r'$dataWindow': (root, current) => _rootChild(root, 'dataWindow'),
  r'$event': (root, current) => _rootChild(root, 'event'),
  '!': (root, current) => _rootChild(root, 'datasets'),
  r'$xfa': (root, current) => root,
  'xfa': (root, current) => root,
  r'$': (root, current) => current,
};

final Expando<Map<String, List<XFANode>>> _somCache =
    Expando<Map<String, List<XFANode>>>();

num _parseIndex(String index) {
  index = index.trim();
  if (index == '*') {
    return double.infinity;
  }
  final n = jsParseInt(index);
  return n.isNaN ? 0 : n.toInt();
}

// For now expressions containing .[...] or .(...) are not
// evaluated so don't parse them.
// TODO: implement that stuff and the remove the noExpr param.
List<SomPathElement>? _parseExpression(
  String expr,
  bool dotDotAllowed, [
  bool noExpr = true,
]) {
  var match = _namePattern.firstMatch(expr);
  if (match == null) {
    return null;
  }

  var name = match.group(0)!;
  final parsed = <SomPathElement>[
    SomPathElement(
      name: name,
      cacheName: '.$name',
      operator: _Operators.dot,
    ),
  ];

  var pos = name.length;

  while (pos < expr.length) {
    final spos = pos;
    final char = expr[pos++];
    if (char == '[') {
      match = _indexPattern.firstMatch(expr.substring(pos));
      if (match == null) {
        warn('XFA - Invalid index in SOM expression');
        return null;
      }
      parsed.last.index = _parseIndex(match.group(0)!);
      pos += match.group(0)!.length + 1;
      continue;
    }

    int operator;
    switch (pos < expr.length ? expr[pos] : '') {
      case '.':
        if (!dotDotAllowed) {
          return null;
        }
        pos++;
        operator = _Operators.dotDot;
      case '#':
        pos++;
        operator = _Operators.dotHash;
      case '[':
        if (noExpr) {
          warn(
            'XFA - SOM expression contains a FormCalc subexpression which is '
            'not supported for now.',
          );
          return null;
        }
        // TODO: FormCalc expression so need to use the parser
        operator = _Operators.dotBracket;
      case '(':
        if (noExpr) {
          warn(
            'XFA - SOM expression contains a JavaScript subexpression which '
            'is not supported for now.',
          );
          return null;
        }
        // TODO:
        // JavaScript expression: should be a boolean operation with a path
        // so maybe we can have our own parser for that stuff or
        // maybe use the formcalc one.
        operator = _Operators.dotParen;
      default:
        operator = _Operators.dot;
    }

    match = _namePattern.firstMatch(expr.substring(pos));
    if (match == null) {
      break;
    }

    name = match.group(0)!;
    pos += name.length;
    parsed.add(
      SomPathElement(
        name: name,
        cacheName: expr.substring(spos, pos),
        operator: operator,
      ),
    );
  }
  return parsed;
}

/// Upstream `children.isXFAObjectArray ? children.children : [children]`
/// applied to the result of `$getChildrenByClass`.
List<XFANode> _childrenByClass(XFAObject node, String name) {
  final children = node.$getChildrenByClass(name);
  if (children is XFAObjectArray) {
    return List<XFANode>.of(children.children);
  }
  if (children is List<XFAObject>) {
    return List<XFANode>.of(children);
  }
  if (children is XFANode) {
    return <XFANode>[children];
  }
  return <XFANode>[];
}

List<XFANode>? searchNode(
  XFAObject? root,
  XFAObject? container,
  String expr, {
  bool dotDotAllowed = true,
  bool useCache = true,
}) {
  final parsed = _parseExpression(expr, dotDotAllowed);
  if (parsed == null) {
    return null;
  }

  final fn = _shortcuts[parsed[0].name];
  var i = 0;
  bool isQualified;
  List<XFANode?> nodesRoot;
  if (fn != null) {
    isQualified = true;
    nodesRoot = [fn(root, container)];
    i = 1;
  } else {
    isQualified = container == null;
    nodesRoot = [container ?? root];
  }

  for (var ii = parsed.length; i < ii; i++) {
    final SomPathElement(:name, :cacheName, :operator, :index) = parsed[i];
    final nodes = <List<XFANode>>[];
    for (final node in nodesRoot) {
      if (node is! XFAObject) {
        continue;
      }

      List<XFANode>? children;
      Map<String, List<XFANode>>? cached;

      if (useCache) {
        cached = _somCache[node] ??= <String, List<XFANode>>{};
        children = cached[cacheName];
      }

      if (children == null) {
        switch (operator) {
          case _Operators.dot:
            children = node.$getChildrenByName(name, false);
          case _Operators.dotDot:
            children = node.$getChildrenByName(name, true);
          case _Operators.dotHash:
            children = _childrenByClass(node, name);
          default:
            children = <XFANode>[];
        }
        if (useCache) {
          cached![cacheName] = children;
        }
      }

      if (children.isNotEmpty) {
        nodes.add(children);
      }
    }

    if (nodes.isEmpty && !isQualified && i == 0) {
      // We've an unqualified expression and we didn't find anything
      // so look at container and siblings of container and so on.
      // http://citeseerx.ist.psu.edu/viewdoc/download?doi=10.1.1.364.2157&rep=rep1&type=pdf#page=114
      final parent = container?.$getParent();
      container = parent;
      if (container == null) {
        return null;
      }
      i = -1;
      nodesRoot = [container];
      continue;
    }

    nodesRoot = index.isFinite
        ? [
            for (final node in nodes)
              if (index < node.length) node[index.toInt()],
          ]
        : [for (final node in nodes) ...node];
  }

  if (nodesRoot.isEmpty) {
    return null;
  }

  return nodesRoot.whereType<XFANode>().toList();
}

XFAObject? createDataNode(XFAObject root, XFAObject? container, String expr) {
  // Upstream calls `parseExpression(expr)`: `dotDotAllowed` is undefined.
  final parsed = _parseExpression(expr, false);
  if (parsed == null) {
    return null;
  }

  if (parsed.any((x) => x.operator == _Operators.dotDot)) {
    return null;
  }

  final fn = _shortcuts[parsed[0].name];
  var i = 0;
  XFAObject? current;
  if (fn != null) {
    current = fn(root, container);
    i = 1;
  } else {
    current = container ?? root;
  }
  if (current == null) {
    return null;
  }
  XFAObject currentNode = current;

  for (var ii = parsed.length; i < ii; i++) {
    final SomPathElement(:name, :operator, :index) = parsed[i];
    if (!index.isFinite) {
      parsed[i].index = 0;
      return currentNode.createNodes(parsed.sublist(i));
    }

    List<XFANode> children;
    switch (operator) {
      case _Operators.dot:
        children = currentNode.$getChildrenByName(name, false);
      case _Operators.dotDot:
        children = currentNode.$getChildrenByName(name, true);
      case _Operators.dotHash:
        children = _childrenByClass(currentNode, name);
      default:
        children = <XFANode>[];
    }

    if (children.isEmpty) {
      return currentNode.createNodes(parsed.sublist(i));
    }

    if (index < children.length) {
      final child = children[index.toInt()];
      if (child is! XFAObject) {
        warn('XFA - Cannot create a node.');
        return null;
      }
      currentNode = child;
    } else {
      parsed[i].index = index - children.length;
      return currentNode.createNodes(parsed.sublist(i));
    }
  }
  return null;
}
