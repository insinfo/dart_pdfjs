// Copyright 2021 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

// Porting conventions used by every file under `core/xfa/`
// ========================================================
//
// * Upstream keys the internal methods/properties of the XFA objects with JS
//   `Symbol`s (see `symbol_utils.js`) in order to avoid conflicts with the
//   XFA element/attribute names, which are stored as ordinary JS properties.
//   In Dart the symbol-keyed members are **real members whose name keeps the
//   upstream `$` prefix**: `node[$toHTML](space)` becomes
//   `node.$toHTML(space)`, `node[$content]` becomes `node.$content`, ... The
//   private symbols of `xfa_object.js` (`_children`, `_parent`,
//   `_attributeNames`, ...) are Dart library-private members. The constants of
//   `symbol_utils.dart` are therefore not needed by this port.
//
// * The XFA element attributes and children (upstream: `this.foo = ...`
//   properties created in the constructors) live in an insertion-ordered map
//   of "own properties" so that the generic algorithms relying on
//   `Object.getOwnPropertyNames` (prototypes, clone, dump, SOM, binding) work
//   unchanged. They are accessed with `node['foo']` / `node['foo'] = v`;
//   subclasses expose strongly typed getters (`Edge? get edge`, ...) on top
//   of that map. Getters whose name is a Dart reserved word get a trailing
//   underscore (`break_`).
//
// * Upstream `$extra` is an ad-hoc object whose shape depends on the node; it
//   is modeled by [XFAExtra], a class gathering every field used upstream.
//
// * The HTML trees produced by `$toHTML` are JSON-like
//   `Map<String, Object?>` (see [XFAHtml]) exactly as upstream, because they
//   are sent as is to the display layer.

import 'dart:convert';
import 'dart:typed_data';

import '../../shared/js_compat.dart';
import '../../shared/util.dart';
import '../core_utils.dart';
import 'builder.dart';
import 'fonts.dart';
import 'namespaces.dart';
import 'som.dart';
import 'utils.dart';

/// JSON-like HTML node produced by `$toHTML`:
/// `{name, attributes: {style, class, ...}, children, value}`.
typedef XFAHtml = Map<String, Object?>;

/// CSS style object (`Object.create(null)` upstream).
typedef XFAStyle = Map<String, Object?>;

/// Available space passed to `$toHTML` (`{width, height}` upstream).
typedef XFAAvailableSpace = ({double width, double height});

/// The attributes given to the XFA object constructors.
///
/// Upstream these are plain objects (`attributes.foo`), with an optional
/// symbol-keyed entry `$nsAttributes` holding the namespaced attributes
/// (`{prefix: {name: value}}`).
class XFAAttributes {
  XFAAttributes([Map<String, String>? values, this.nsAttributes])
      : values = values ?? <String, String>{};

  final Map<String, String> values;

  /// Upstream `attributes[$nsAttributes]`.
  Map<String, Map<String, String>>? nsAttributes;

  String? operator [](String name) => values[name];

  void operator []=(String name, String value) {
    values[name] = value;
  }

  bool hasOwn(String name) => values.containsKey(name);

  /// Upstream `attributes.name || def`.
  String or(String name, String def) {
    final value = values[name];
    return value == null || value.isEmpty ? def : value;
  }

  /// Upstream `!!attributes.name`.
  bool isSet(String name) => values[name]?.isNotEmpty ?? false;

  Iterable<String> get keys => values.keys;

  Iterable<MapEntry<String, String>> get entries => values.entries;
}

/// Data shared by all the nodes of a parsed XFA document
/// (upstream `$globalData`).
class XFAGlobalData {
  final Set<String> usedTypefaces = <String>{};

  /// The template root (set by `Template`).
  XFAObject? template;

  FontFinder? fontFinder;

  Map<String, Uint8List>? images;
}

/// Map of the ids defined in a document (upstream `$ids`, a `Map` with an
/// extra `$root` symbol key).
class XFAIds {
  final Map<String, XFAObject> _ids = <String, XFAObject>{};

  /// Upstream `ids.get($root)`.
  XFAObject? root;

  XFAObject? get(String id) => _ids[id];

  void set(String id, XFAObject node) {
    _ids[id] = node;
  }

  bool has(String id) => _ids.containsKey(id);
}

/// Upstream `node[$cleanup]`.
class XFACleanup {
  const XFACleanup({
    required this.hasNamespace,
    required this.prefixes,
    required this.nsAgnostic,
  });

  final bool hasNamespace;
  final List<XFANamespacePrefix>? prefixes;
  final bool nsAgnostic;
}

/// A `xmlns:prefix="value"` definition.
class XFANamespacePrefix {
  const XFANamespacePrefix(this.prefix, this.value);

  final String prefix;
  final String value;
}

/// Upstream `node[$extra]`: a bag of layout/rendering state whose content
/// depends on the node type.
class XFAExtra {
  XFAExtra();

  // Containers (layout).
  List<Object?> children = <Object?>[];
  Iterator<HTMLResult>? generator;
  XFAObject? failingNode;
  XFAAvailableSpace? availableSpace;
  double width = 0;
  double height = 0;
  double prevHeight = 0;
  double currentWidth = 0;
  int attempt = 0;
  int numberInLine = 0;
  XFAHtml? line;
  List<double>? columnWidths;
  int currentColumn = 0;
  XFAHtml? attributes;
  HTMLResult? afterBreakAfter;
  bool? isSplittable;

  // Template root.
  List<XFAObject?> paraStack = <XFAObject?>[];
  XFAObject? firstUnsplittable;
  bool noLayoutFailure = false;
  XFAObject? currentPageArea;
  XFAObject? currentContentArea;
  int pageNumber = 0;
  XFAObject? overflowNode;

  // Break nodes.
  XFAObject? target;
  int index = 0;

  // PageArea / PageSet.
  int numberOfUse = 0;
  int pageIndex = 0;
  int pageSetIndex = 0;
  int currentIndex = 0;

  // PageArea.
  XFAAvailableSpace? space;

  // Overflow (`$getExtra`).
  XFAObject? leader;
  XFAObject? trailer;
  bool addLeader = false;
  bool addTrailer = false;

  /// Border (`$getExtra`).
  List<double>? widths;
  List<double>? insets;
  List<XFAObject>? edges;

  /// Caption (`$getExtra`): result of `layoutNode`.
  double? w;
  double? h;
  bool isBroken = false;
}

int _uid = 0;

/// Returns a new unique id with the given prefix (upstream: `${name}${uid++}`).
String newXFAUid(String prefix) => '$prefix${_uid++}';

final int _nsDatasets = NamespaceIds.datasets.id;

/// Members shared by [XFAObject] and [XFAAttribute] (the objects returned by
/// the SOM searches).
abstract class XFANode {
  String get $nodeName;

  Object? get $content;
  set $content(Object? value);

  String get $uid;

  bool $consumed = false;

  /// Upstream `node.isXFAObject`.
  bool get isXFAObject;

  XFAObject? $getParent();

  bool $isDataValue();

  String? $getDataValue();

  void $setValue(Object? value);

  String $text();

  bool $isDescendent(XFAObject? parent);
}

class XFAObject extends XFANode {
  XFAObject(this.$namespaceId, this.$nodeName, {bool hasChildren = false})
      : _hasChildren = hasChildren,
        $uid = newXFAUid($nodeName);

  final int $namespaceId;

  @override
  final String $nodeName;

  bool _hasChildren;
  XFAObject? _parent;
  List<XFAObject> _children = <XFAObject>[];

  @override
  String $uid;

  XFAGlobalData? $globalData;

  Object? _content;
  bool _hasContent = false;

  /// Upstream `this[$content]`.
  @override
  Object? get $content => _content;

  @override
  set $content(Object? value) {
    _content = value;
    _hasContent = true;
  }

  /// Upstream `Object.hasOwn(node, $content)`.
  bool get $hasContent => _hasContent;

  /// Upstream `delete this[$content]`.
  void $deleteContent() {
    _content = null;
    _hasContent = false;
  }

  XFAExtra? $extra;

  /// Upstream `this[$data]`: the data node bound to this form node.
  XFANode? $data;

  int? $tabIndex;

  XFAIds? $ids;

  XFACleanup? $cleanup;

  Set<String>? _setAttributes;

  /// Upstream replaces the `$getSubformParent` method of a node on the fly
  /// (see `handleOverflow` in template.js): when set, this function is used.
  XFAObject? Function()? subformParentOverride;

  final Map<String, Object?> _props = <String, Object?>{};

  /// Read an own property (attribute or child), `this[name]` upstream.
  Object? operator [](String name) => _props[name];

  /// Write an own property, `this[name] = value` upstream.
  void operator []=(String name, Object? value) {
    _props[name] = value;
  }

  /// Typed read of an own property, used by the subclasses' getters.
  T prop<T>(String name) => _props[name] as T;

  /// Upstream `Object.hasOwn(this, name)`.
  bool hasOwn(String name) => _props.containsKey(name);

  /// Upstream `Object.getOwnPropertyNames(this)` (string keys only).
  Iterable<String> get ownPropertyNames => _props.keys;

  /// Creates a fresh instance of the same class, used by [$clone] (upstream:
  /// `Object.create(Object.getPrototypeOf(this))`).
  XFAObject $createInstance() => XFAObject($namespaceId, $nodeName);

  @override
  bool get isXFAObject => true;

  bool get isXFAObjectArray => false;

  XFAObject? createNodes(List<SomPathElement> path) {
    XFAObject root = this;
    XFAObject? node;
    for (final element in path) {
      final index = element.index;
      for (var i = 0, ii = index.isFinite ? index.toInt() : 0; i <= ii; i++) {
        final nsId = root.$namespaceId == _nsDatasets ? -1 : root.$namespaceId;
        node = XmlObject(nsId, element.name);
        root.$appendChild(node);
      }
      root = node!;
    }
    return node;
  }

  bool $onChild(XFAObject child) {
    if (!_hasChildren || !$onChildCheck(child)) {
      return false;
    }

    final name = child.$nodeName;
    final node = _props[name];

    if (node is XFAObjectArray) {
      if (node.push(child)) {
        $appendChild(child);
        return true;
      }
    } else {
      // IRL it's possible to already have a node.
      // So just replace it with the last version.
      if (node is XFAObject) {
        $removeChild(node);
      }
      _props[name] = child;
      $appendChild(child);
      return true;
    }

    var id = '';
    if (jsTruthy(this['id'])) {
      id = ' (id: ${this['id']})';
    } else if (jsTruthy(this['name'])) {
      id = ' (name: ${this['name']} ${this['h']})';
    }
    warn('XFA - node "${$nodeName}"$id has already enough "$name"!');
    return false;
  }

  bool $onChildCheck(XFAObject child) {
    return _props.containsKey(child.$nodeName) &&
        child.$namespaceId == $namespaceId;
  }

  bool $isNsAgnostic() => false;

  bool $acceptWhitespace() => false;

  bool $isCDATAXml() => false;

  bool $isBindable() => false;

  void $popPara() {
    if (this['para'] != null) {
      final stack = $getTemplateRoot().$extra!.paraStack;
      if (stack.isNotEmpty) {
        stack.removeLast();
      }
    }
  }

  void $pushPara() {
    $getTemplateRoot().$extra!.paraStack.add(this['para'] as XFAObject?);
  }

  void $setId(XFAIds ids) {
    final id = this['id'];
    if (id is String &&
        id.isNotEmpty &&
        $namespaceId == NamespaceIds.template.id) {
      ids.set(id, this);
    }
  }

  XFAObject $getTemplateRoot() => $globalData!.template!;

  bool $isSplittable() => false;

  /// Return true if this node (typically a container)
  /// can provide more width during layout.
  /// The goal is to help to know what a descendant must
  /// do in case of horizontal overflow.
  bool $isThereMoreWidth() => false;

  void $appendChild(XFAObject child) {
    child._parent = this;
    _children.add(child);
    if (child.$globalData == null && $globalData != null) {
      child.$globalData = $globalData;
    }
  }

  void $removeChild(XFAObject child) {
    // Upstream uses `splice(indexOf(child), 1)` which removes the last child
    // when `child` isn't found: only remove an existing child here.
    final i = _children.indexOf(child);
    if (i != -1) {
      _children.removeAt(i);
    }
  }

  bool $hasSettableValue() => _props.containsKey('value');

  @override
  void $setValue(Object? value) {}

  void $onText(String str, [bool richText = false]) {}

  void $finalize() {}

  void $clean(Builder builder) {
    _hasChildren = false;
    final cleanup = $cleanup;
    if (cleanup != null) {
      builder.clean(cleanup);
      $cleanup = null;
    }
  }

  int $indexOf(XFAObject child) => _children.indexOf(child);

  void $insertAt(int i, XFAObject child) {
    child._parent = this;
    _children.insert(i, child);
    if (child.$globalData == null && $globalData != null) {
      child.$globalData = $globalData;
    }
  }

  /// If true the element is transparent when searching a node using
  /// a SOM expression which means that looking for "foo.bar" in
  /// <... name="foo"><toto><titi><... name="bar"></titi></toto>...
  /// is fine because toto and titi are transparent.
  bool $isTransparent() => !jsTruthy(this['name']);

  String $lastAttribute() => '';

  @override
  String $text() {
    if (_children.isEmpty) {
      return _contentToString($content);
    }
    return _children.map((c) => c.$text()).join('');
  }

  static final Map<Type, Set<String>> _attributeNamesCache =
      <Type, Set<String>>{};

  Set<String> get _attributeNames {
    // Lazily get attributes names
    return _attributeNamesCache.putIfAbsent(runtimeType, () {
      final attributes = <String>{};
      for (final MapEntry(:key, :value) in _props.entries) {
        if (value == null || value is XFAObject || value is XFAObjectArray) {
          break;
        }
        attributes.add(key);
      }
      return attributes;
    });
  }

  /// Upstream `this[_attributeNames]`.
  Set<String> get $attributeNames => _attributeNames;

  @override
  bool $isDescendent(XFAObject? parent) {
    XFAObject? node = this;
    while (node != null) {
      if (identical(node, parent)) {
        return true;
      }
      node = node.$getParent();
    }
    return false;
  }

  @override
  XFAObject? $getParent() => _parent;

  XFAObject? $getSubformParent() {
    final override = subformParentOverride;
    if (override != null) {
      return override();
    }
    return $getParent();
  }

  /// Upstream `this[$dump]()`; [hasNS] is only used by [XmlObject].
  Map<String, Object?> $dump([bool hasNS = false]) {
    final dumped = <String, Object?>{};
    if (jsTruthy($content)) {
      dumped[r'$content'] = $content;
    }

    for (final MapEntry(:key, :value) in _props.entries) {
      if (value == null) {
        continue;
      }
      if (value is XFAObject) {
        dumped[key] = value.$dump();
      } else if (value is XFAObjectArray) {
        if (!value.isEmpty()) {
          dumped[key] = value.dump();
        }
      } else {
        dumped[key] = value;
      }
    }

    return dumped;
  }

  /// Upstream `$toStyle` returns either a style object or a string (colors,
  /// gradients) and some overrides take an argument.
  Object? $toStyle([Object? arg]) => null;

  HTMLResult $toHTML([XFAAvailableSpace? availableSpace]) => HTMLResult.empty;

  Iterable<XFAObject> $getContainedChildren() sync* {
    // This function is overriden in Subform and SubformSet.
    for (final node in $getChildren()) {
      yield node;
    }
  }

  Iterable<HTMLResult> _filteredChildrenGenerator(
    Set<String>? filter,
    bool include,
  ) sync* {
    for (final node in $getContainedChildren()) {
      if (filter == null || include == filter.contains(node.$nodeName)) {
        final availableSpace = $getAvailableSpace();
        final res = node.$toHTML(availableSpace);
        if (!res.success) {
          $extra!.failingNode = node;
        }
        yield res;
      }
    }
  }

  XFAHtml? $flushHTML() => null;

  void $addHTML(Object? html, List<double>? bbox) {
    $extra!.children.add(html);
  }

  XFAAvailableSpace? $getAvailableSpace() => null;

  HTMLResult $childrenToHTML({Set<String>? filter, bool include = true}) {
    final extra = $extra!;
    if (extra.generator == null) {
      extra.generator = _filteredChildrenGenerator(filter, include).iterator;
    } else {
      final availableSpace = $getAvailableSpace();
      final res = extra.failingNode!.$toHTML(availableSpace);
      if (!res.success) {
        return res;
      }
      if (res.html != null) {
        $addHTML(res.html, res.bbox);
      }
      extra.failingNode = null;
    }

    while (true) {
      final gen = extra.generator!;
      if (!gen.moveNext()) {
        break;
      }
      final res = gen.current;
      if (!res.success) {
        return res;
      }
      if (res.html != null) {
        $addHTML(res.html, res.bbox);
      }
    }

    extra.generator = null;

    return HTMLResult.empty;
  }

  void $setSetAttributes(XFAAttributes attributes) {
    // Just keep set attributes because it can be used in a proto.
    _setAttributes = attributes.keys.toSet();
  }

  /// Get attribute names which have been set in the proto but not in this.
  List<String> _getUnsetAttributes(Set<String>? protoAttributes) {
    final allAttr = _attributeNames;
    final setAttr = _setAttributes;
    return [
      for (final x in protoAttributes ?? const <String>{})
        if (allAttr.contains(x) && !(setAttr?.contains(x) ?? false)) x,
    ];
  }

  /// Update the node with properties coming from a prototype and apply
  /// this function recursively to all children.
  void $resolvePrototypes(XFAIds ids, [Set<XFAObject>? ancestors]) {
    ancestors ??= <XFAObject>{};
    for (final child in List<XFAObject>.of(_children)) {
      child._resolvePrototypesHelper(ids, ancestors);
    }
  }

  void _resolvePrototypesHelper(XFAIds ids, Set<XFAObject> ancestors) {
    final proto = _getPrototype(ids, ancestors);
    if (proto != null) {
      // _applyPrototype will apply $resolvePrototypes with correct ancestors
      // to avoid infinite loop.
      _applyPrototype(proto, ids, ancestors);
    } else {
      $resolvePrototypes(ids, ancestors);
    }
  }

  XFAObject? _getPrototype(XFAIds ids, Set<XFAObject> ancestors) {
    final use = _props['use'] as String? ?? '';
    final usehref = _props['usehref'] as String? ?? '';
    if (use.isEmpty && usehref.isEmpty) {
      return null;
    }

    XFAObject? proto;
    String? somExpression;
    String? id;
    var ref = use;

    // If usehref and use are non-empty then use usehref.
    if (usehref.isNotEmpty) {
      ref = usehref;
      // Href can be one of the following:
      // - #ID
      // - URI#ID
      // - #som(expression)
      // - URI#som(expression)
      // - URI
      // For now we don't handle URI other than "." (current document).
      if (usehref.startsWith('#som(') && usehref.endsWith(')')) {
        somExpression = usehref.substring('#som('.length, usehref.length - 1);
      } else if (usehref.startsWith('.#som(') && usehref.endsWith(')')) {
        somExpression = usehref.substring('.#som('.length, usehref.length - 1);
      } else if (usehref.startsWith('#')) {
        id = usehref.substring(1);
      } else if (usehref.startsWith('.#')) {
        id = usehref.substring(2);
      }
    } else if (use.startsWith('#')) {
      id = use.substring(1);
    } else {
      somExpression = use;
    }

    _props['use'] = _props['usehref'] = '';
    if (id != null && id.isNotEmpty) {
      proto = ids.get(id);
    } else if (somExpression != null) {
      final nodes = searchNode(
        ids.root,
        this,
        somExpression,
        dotDotAllowed: true,
        useCache: false,
      );
      if (nodes != null) {
        final first = nodes[0];
        if (first is XFAObject) {
          proto = first;
        } else {
          warn(
            'XFA - Incompatible prototype: ${first.$nodeName} !== '
            '${$nodeName}.',
          );
          return null;
        }
      }
    }

    if (proto == null) {
      warn('XFA - Invalid prototype reference: $ref.');
      return null;
    }

    if (proto.$nodeName != $nodeName) {
      warn(
        'XFA - Incompatible prototype: ${proto.$nodeName} !== ${$nodeName}.',
      );
      return null;
    }

    if (ancestors.contains(proto)) {
      // We've a cycle so break it.
      warn('XFA - Cycle detected in prototypes use.');
      return null;
    }

    ancestors.add(proto);

    // The prototype can have a "use" attribute itself.
    final protoProto = proto._getPrototype(ids, ancestors);
    if (protoProto != null) {
      proto._applyPrototype(protoProto, ids, ancestors);
    }

    // The prototype can have a child which itself has a "use" property.
    proto.$resolvePrototypes(ids, ancestors);

    ancestors.remove(proto);

    return proto;
  }

  void _applyPrototype(
    XFAObject proto,
    XFAIds ids,
    Set<XFAObject> ancestors,
  ) {
    if (ancestors.contains(proto)) {
      // We've a cycle so break it.
      warn('XFA - Cycle detected in prototypes use.');
      return;
    }

    if (!jsTruthy($content) && jsTruthy(proto.$content)) {
      $content = proto.$content;
    }

    for (final unsetAttrName in _getUnsetAttributes(proto._setAttributes)) {
      _props[unsetAttrName] = proto._props[unsetAttrName];
      _setAttributes?.add(unsetAttrName);
    }

    for (final name in List<String>.of(_props.keys)) {
      if (_attributeNames.contains(name)) {
        continue;
      }
      final value = _props[name];
      final protoValue = proto._props[name];

      if (value is XFAObjectArray) {
        for (final child in List<XFAObject>.of(value._children)) {
          child._resolvePrototypesHelper(ids, ancestors);
        }

        if (protoValue is! XFAObjectArray) {
          continue;
        }
        for (var i = value._children.length, ii = protoValue._children.length;
            i < ii;
            i++) {
          // Upstream clones `proto[_children][i]` (the i-th child of the
          // prototype, whatever its type) which is a typo: the i-th element
          // of the prototype array is the one which must be cloned.
          final child = protoValue._children[i].$clone();
          if (value.push(child)) {
            child._parent = this;
            _children.add(child);
            child._resolvePrototypesHelper(ids, ancestors);
          } else {
            // No need to continue: other nodes will be rejected.
            break;
          }
        }
        continue;
      }

      if (value is XFAObject) {
        value.$resolvePrototypes(ids, ancestors);
        if (protoValue is XFAObject) {
          // protoValue must be treated as a prototype for value.
          value._applyPrototype(protoValue, ids, ancestors);
        }
        continue;
      }

      if (value == null && protoValue is XFAObject) {
        final child = protoValue.$clone();
        child._parent = this;
        _props[name] = child;
        _children.add(child);
        child._resolvePrototypesHelper(ids, ancestors);
      }
    }
  }

  static Object? _cloneAttribute(Object? obj) {
    // Upstream deep-copies the arrays and shallow-copies the objects. The
    // attribute values of this port are strings, numbers, immutable records
    // or lists of such values: copying the lists (while keeping their
    // element type) is enough.
    if (obj is List) {
      return obj.toList();
    }
    return obj;
  }

  /// Copy the internal (symbol-keyed upstream) state into [clone].
  void $copyInternalsTo(XFAObject clone) {
    clone._hasChildren = _hasChildren;
    clone._parent = _parent;
    clone.$globalData = $globalData;
    clone._content = _content;
    clone._hasContent = _hasContent;
    clone.$extra = $extra;
    clone.$data = $data;
    clone.$tabIndex = $tabIndex;
    clone.$ids = $ids;
    clone.$cleanup = $cleanup;
    clone._setAttributes = _setAttributes;
    clone.subformParentOverride = subformParentOverride;
    clone.$consumed = $consumed;
  }

  XFAObject $clone() {
    final clone = $createInstance();
    $copyInternalsTo(clone);
    clone.$uid = newXFAUid(clone.$nodeName);
    clone._children = <XFAObject>[];

    for (final MapEntry(:key, :value) in _props.entries) {
      if (_attributeNames.contains(key)) {
        clone._props[key] = _cloneAttribute(value);
        continue;
      }
      clone._props[key] = value is XFAObjectArray ? value._cloneEmpty() : null;
    }

    for (final child in _children) {
      final name = child.$nodeName;
      final clonedChild = child.$clone();
      clone._children.add(clonedChild);
      clonedChild._parent = clone;
      final slot = clone._props[name];
      if (slot is XFAObjectArray) {
        slot._children.add(clonedChild);
      } else if (slot == null && clone._props.containsKey(name)) {
        clone._props[name] = clonedChild;
      }
    }

    return clone;
  }

  List<XFAObject> $getChildren([String? name]) {
    if (name == null || name.isEmpty) {
      return _children;
    }

    return _children.where((c) => c.$nodeName == name).toList();
  }

  /// Returns either a node, a [XFAObjectArray], an attribute or a list.
  Object? $getChildrenByClass(String name) => _props[name];

  List<XFANode> $getChildrenByName(
    String name,
    bool allTransparent, [
    bool first = true,
  ]) {
    return $getChildrenByNameIt(name, allTransparent, first).toList();
  }

  Iterable<XFANode> $getChildrenByNameIt(
    String name,
    bool allTransparent, [
    bool first = true,
  ]) sync* {
    if (name == 'parent') {
      final parent = _parent;
      if (parent != null) {
        yield parent;
      }
      return;
    }

    for (final child in _children) {
      if (child.$nodeName == name) {
        yield child;
      }

      if (child['name'] == name) {
        yield child;
      }

      if (allTransparent || child.$isTransparent()) {
        yield* child.$getChildrenByNameIt(name, allTransparent, false);
      }
    }

    if (first && _attributeNames.contains(name)) {
      yield XFAAttribute(this, name, _props[name]);
    }
  }

  // The following members only make sense for data nodes ([XmlObject]) but
  // are declared here because upstream calls them on any node.

  @override
  bool $isDataValue() => false;

  @override
  String? $getDataValue() => null;

  void $toString(List<String> buf) {}

  /// Upstream `this[$getAttributes]()`.
  Map<String, XFAAttribute> $getAttributes() => const {};
}

String _contentToString(Object? content) {
  if (content == null) {
    return '';
  }
  if (content is String) {
    return content;
  }
  return jsToString(content);
}

class XFAObjectArray<T extends XFAObject> {
  XFAObjectArray([this._max = double.infinity]);

  final num _max;
  List<T> _children = <T>[];

  bool get isXFAObject => false;

  bool get isXFAObjectArray => true;

  bool push(XFAObject child) {
    final len = _children.length;
    if (child is! T) {
      warn('XFA - node "${child.$nodeName}" has an unexpected type.');
      return false;
    }
    if (len <= _max) {
      _children.add(child);
      return true;
    }
    warn(
      'XFA - node "${child.$nodeName}" accepts no more than '
      '${jsNumberToString(_max)} children',
    );
    return false;
  }

  bool isEmpty() => _children.isEmpty;

  Object dump() {
    return _children.length == 1
        ? _children[0].$dump()
        : _children.map((x) => x.$dump()).toList();
  }

  XFAObjectArray<T> _cloneEmpty() => XFAObjectArray<T>(_max);

  XFAObjectArray<T> $clone() {
    final clone = XFAObjectArray<T>(_max);
    clone._children = _children.map((c) => c.$clone() as T).toList();
    return clone;
  }

  List<T> get children => _children;

  void clear() {
    _children.clear();
  }
}

class XFAAttribute extends XFANode {
  XFAAttribute(this._parent, this.$nodeName, this.$content)
      : $uid = newXFAUid('attribute');

  final XFAObject _parent;

  @override
  final String $nodeName;

  @override
  Object? $content;

  @override
  final String $uid;

  @override
  bool get isXFAObject => false;

  @override
  XFAObject? $getParent() => _parent;

  @override
  bool $isDataValue() => true;

  @override
  String? $getDataValue() => _contentToString($content).trim();

  @override
  void $setValue(Object? value) {
    $content = _storageValueToString(value);
  }

  @override
  String $text() => _contentToString($content);

  @override
  bool $isDescendent(XFAObject? parent) {
    return identical(_parent, parent) || _parent.$isDescendent(parent);
  }
}

/// Upstream: `value = value.value || ""; this[$content] = value.toString();`
/// where `value` is an annotation storage entry.
String _storageValueToString(Object? entry) {
  Object? value;
  if (entry is Map) {
    value = entry['value'];
  } else if (entry is XFAObject) {
    value = entry['value'];
  }
  if (!jsTruthy(value)) {
    return '';
  }
  if (value is List) {
    return value.map(_contentToString).join(',');
  }
  return _contentToString(value);
}

/// Upstream `utf8StringToString` (`unescape(encodeURIComponent(str))`):
/// returns the "binary string" made of the UTF-8 bytes of [str].
String utf8StringToString(String str) {
  return String.fromCharCodes(utf8.encode(str));
}

class XmlObject extends XFAObject {
  XmlObject(super.nsId, super.name, [XFAAttributes? attributes]) {
    $content = '';
    if ($nodeName != '#text') {
      final map = _attributes;
      if (attributes != null) {
        for (final MapEntry(:key, :value) in attributes.entries) {
          map[key] = XFAAttribute(this, key, value);
        }
        final nsAttributes = attributes.nsAttributes;
        if (nsAttributes != null) {
          // XFA attributes.
          final dataNode = nsAttributes['xfa']?['dataNode'];
          if (dataNode != null) {
            if (dataNode == 'dataGroup') {
              _dataValue = false;
            } else if (dataNode == 'dataValue') {
              _dataValue = true;
            }
          }
        }
      }
    }
    $consumed = false;
  }

  Map<String, XFAAttribute> _attributes = <String, XFAAttribute>{};
  bool? _dataValue;

  @override
  XmlObject $createInstance() => XmlObject($namespaceId, $nodeName);

  @override
  void $copyInternalsTo(XFAObject clone) {
    super.$copyInternalsTo(clone);
    if (clone is XmlObject) {
      clone._attributes = _attributes;
      clone._dataValue = _dataValue;
    }
  }

  @override
  void $toString(List<String> buf) {
    final tagName = $nodeName;
    if (tagName == '#text') {
      buf.add(encodeToXmlString(_contentToString($content)));
      return;
    }
    final utf8TagName = utf8StringToString(tagName);
    final prefix = $namespaceId == _nsDatasets ? 'xfa:' : '';
    buf.add('<$prefix$utf8TagName');
    for (final MapEntry(:key, :value) in _attributes.entries) {
      final utf8Name = utf8StringToString(key);
      buf.add(
        ' $utf8Name="${encodeToXmlString(_contentToString(value.$content))}"',
      );
    }
    final dataValue = _dataValue;
    if (dataValue != null) {
      if (dataValue) {
        buf.add(' xfa:dataNode="dataValue"');
      } else {
        buf.add(' xfa:dataNode="dataGroup"');
      }
    }
    final content = $content;
    if (!jsTruthy(content) && _children.isEmpty) {
      buf.add('/>');
      return;
    }

    buf.add('>');
    if (jsTruthy(content)) {
      if (content is XFAObject) {
        content.$toString(buf);
      } else {
        buf.add(encodeToXmlString(_contentToString(content)));
      }
    } else {
      for (final child in _children) {
        child.$toString(buf);
      }
    }
    buf.add('</$prefix$utf8TagName>');
  }

  @override
  bool $onChild(XFAObject child) {
    if (jsTruthy($content)) {
      final node = XmlObject($namespaceId, '#text');
      $appendChild(node);
      node.$content = $content;
      $content = '';
    }
    $appendChild(child);
    return true;
  }

  @override
  void $onText(String str, [bool richText = false]) {
    $content = '${_contentToString($content)}$str';
  }

  @override
  void $finalize() {
    if (jsTruthy($content) && _children.isNotEmpty) {
      final node = XmlObject($namespaceId, '#text');
      $appendChild(node);
      node.$content = $content;
      $deleteContent();
    }
  }

  @override
  HTMLResult $toHTML([XFAAvailableSpace? availableSpace]) {
    if ($nodeName == '#text') {
      return HTMLResult.withSuccess(<String, Object?>{
        'name': '#text',
        'value': $content,
      });
    }

    return HTMLResult.empty;
  }

  @override
  List<XFAObject> $getChildren([String? name]) {
    if (name == null || name.isEmpty) {
      return _children;
    }

    return _children.where((c) => c.$nodeName == name).toList();
  }

  @override
  Map<String, XFAAttribute> $getAttributes() => _attributes;

  @override
  Object? $getChildrenByClass(String name) {
    final value = _attributes[name];
    if (value != null) {
      return value;
    }
    return $getChildren(name);
  }

  @override
  Iterable<XFANode> $getChildrenByNameIt(
    String name,
    bool allTransparent, [
    bool first = true,
  ]) sync* {
    final value = _attributes[name];
    if (value != null) {
      yield value;
    }

    for (final child in _children) {
      if (child.$nodeName == name) {
        yield child;
      }

      if (allTransparent) {
        yield* child.$getChildrenByNameIt(name, allTransparent);
      }
    }
  }

  Iterable<XFANode> $getAttributeIt(String name, bool skipConsumed) sync* {
    final value = _attributes[name];
    if (value != null && (!skipConsumed || !value.$consumed)) {
      yield value;
    }
    for (final child in _children) {
      if (child is XmlObject) {
        yield* child.$getAttributeIt(name, skipConsumed);
      }
    }
  }

  Iterable<XmlObject> $getRealChildrenByNameIt(
    String name,
    bool allTransparent,
    bool skipConsumed,
  ) sync* {
    for (final child in _children) {
      if (child is! XmlObject) {
        continue;
      }
      if (child.$nodeName == name && (!skipConsumed || !child.$consumed)) {
        yield child;
      }

      if (allTransparent) {
        yield* child.$getRealChildrenByNameIt(
          name,
          allTransparent,
          skipConsumed,
        );
      }
    }
  }

  @override
  bool $isDataValue() {
    final dataValue = _dataValue;
    if (dataValue == null) {
      return _children.isEmpty ||
          _children[0].$namespaceId == NamespaceIds.xhtml.id;
    }
    return dataValue;
  }

  @override
  String? $getDataValue() {
    if (_dataValue == null) {
      if (_children.isEmpty) {
        return _contentToString($content).trim();
      }
      if (_children[0].$namespaceId == NamespaceIds.xhtml.id) {
        return _children[0].$text().trim();
      }
      return null;
    }
    return _contentToString($content).trim();
  }

  @override
  void $setValue(Object? value) {
    $content = _storageValueToString(value);
  }

  @override
  Map<String, Object?> $dump([bool hasNS = false]) {
    final dumped = <String, Object?>{};
    if (hasNS) {
      dumped[r'$ns'] = $namespaceId;
    }
    if (jsTruthy($content)) {
      dumped[r'$content'] = $content;
    }
    dumped[r'$name'] = $nodeName;

    dumped['children'] = [
      for (final child in _children) child.$dump(hasNS),
    ];

    dumped['attributes'] = <String, Object?>{
      for (final MapEntry(:key, :value) in _attributes.entries)
        key: value.$content,
    };

    return dumped;
  }
}

class ContentObject extends XFAObject {
  ContentObject(super.nsId, super.name) {
    $content = '';
  }

  @override
  ContentObject $createInstance() => ContentObject($namespaceId, $nodeName);

  @override
  void $onText(String str, [bool richText = false]) {
    $content = '${_contentToString($content)}$str';
  }

  @override
  void $finalize() {}
}

class OptionObject extends ContentObject {
  OptionObject(super.nsId, super.name, this._options);

  final List<String> _options;

  @override
  OptionObject $createInstance() =>
      OptionObject($namespaceId, $nodeName, _options);

  @override
  void $finalize() {
    $content = getKeyword(
      data: $content as String?,
      defaultValue: _options[0],
      validate: _options.contains,
    );
  }
}

class StringObject extends ContentObject {
  StringObject(super.nsId, super.name);

  @override
  StringObject $createInstance() => StringObject($namespaceId, $nodeName);

  @override
  void $finalize() {
    $content = _contentToString($content).trim();
  }
}

class IntegerObject extends ContentObject {
  IntegerObject(super.nsId, super.name, this._defaultValue, this._validator);

  /// Upstream sometimes uses a non integer default value (e.g. `null`).
  final Object? _defaultValue;
  final bool Function(int n) _validator;

  @override
  IntegerObject $createInstance() =>
      IntegerObject($namespaceId, $nodeName, _defaultValue, _validator);

  @override
  void $finalize() {
    $content = getIntegerOr(
      data: $content as String?,
      defaultValue: _defaultValue,
      validate: _validator,
    );
  }
}

class Option01 extends IntegerObject {
  Option01(int nsId, String name) : super(nsId, name, 0, (n) => n == 1);

  @override
  Option01 $createInstance() => Option01($namespaceId, $nodeName);
}

class Option10 extends IntegerObject {
  Option10(int nsId, String name) : super(nsId, name, 1, (n) => n == 0);

  @override
  Option10 $createInstance() => Option10($namespaceId, $nodeName);
}
