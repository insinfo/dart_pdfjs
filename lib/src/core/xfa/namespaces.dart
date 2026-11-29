// Copyright 2021 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

import 'xfa_object.dart';

/// Description of a known XFA namespace: its numeric id and a predicate
/// telling whether a namespace URI belongs to it.
class XFANamespaceId {
  const XFANamespaceId(this.id, this._check);

  final int id;
  final bool Function(String ns) _check;

  bool check(String ns) => _check(ns);
}

/// Port of `NamespaceIds`.
abstract final class NamespaceIds {
  static final XFANamespaceId config = XFANamespaceId(
    0,
    (ns) => ns.startsWith('http://www.xfa.org/schema/xci/'),
  );
  static final XFANamespaceId connectionSet = XFANamespaceId(
    1,
    (ns) => ns.startsWith('http://www.xfa.org/schema/xfa-connection-set/'),
  );
  static final XFANamespaceId datasets = XFANamespaceId(
    2,
    (ns) => ns.startsWith('http://www.xfa.org/schema/xfa-data/'),
  );
  static final XFANamespaceId form = XFANamespaceId(
    3,
    (ns) => ns.startsWith('http://www.xfa.org/schema/xfa-form/'),
  );
  static final XFANamespaceId localeSet = XFANamespaceId(
    4,
    (ns) => ns.startsWith('http://www.xfa.org/schema/xfa-locale-set/'),
  );
  static final XFANamespaceId pdf = XFANamespaceId(
    5,
    (ns) => ns == 'http://ns.adobe.com/xdp/pdf/',
  );
  static final XFANamespaceId signature = XFANamespaceId(
    6,
    (ns) => ns == 'http://www.w3.org/2000/09/xmldsig#',
  );
  static final XFANamespaceId sourceSet = XFANamespaceId(
    7,
    (ns) => ns.startsWith('http://www.xfa.org/schema/xfa-source-set/'),
  );
  static final XFANamespaceId stylesheet = XFANamespaceId(
    8,
    (ns) => ns == 'http://www.w3.org/1999/XSL/Transform',
  );
  static final XFANamespaceId template = XFANamespaceId(
    9,
    (ns) => ns.startsWith('http://www.xfa.org/schema/xfa-template/'),
  );
  static final XFANamespaceId xdc = XFANamespaceId(
    10,
    (ns) => ns.startsWith('http://www.xfa.org/schema/xdc/'),
  );
  static final XFANamespaceId xdp = XFANamespaceId(
    11,
    (ns) => ns == 'http://ns.adobe.com/xdp/',
  );
  static final XFANamespaceId xfdf = XFANamespaceId(
    12,
    (ns) => ns == 'http://ns.adobe.com/xfdf/',
  );
  static final XFANamespaceId xhtml = XFANamespaceId(
    13,
    (ns) => ns == 'http://www.w3.org/1999/xhtml',
  );
  static final XFANamespaceId xmpmeta = XFANamespaceId(
    14,
    (ns) => ns == 'http://ns.adobe.com/xmpmeta/',
  );

  /// Equivalent of `Object.entries(NamespaceIds)` (insertion order is kept).
  static final Map<String, XFANamespaceId> entries = {
    'config': config,
    'connectionSet': connectionSet,
    'datasets': datasets,
    'form': form,
    'localeSet': localeSet,
    'pdf': pdf,
    'signature': signature,
    'sourceSet': sourceSet,
    'stylesheet': stylesheet,
    'template': template,
    'xdc': xdc,
    'xdp': xdp,
    'xfdf': xfdf,
    'xhtml': xhtml,
    'xmpmeta': xmpmeta,
  };
}

/// Signature of the per-element builders registered by each namespace.
typedef XFAObjectBuilder = XFAObject Function(XFAAttributes attributes);

/// An object able to build the XFA objects of a namespace.
///
/// Upstream uses the `$buildXFAObject` symbol as the method key; here it is a
/// regular interface method keeping the same name.
abstract class XFANamespace {
  XFAObject? $buildXFAObject(String name, XFAAttributes attributes);
}

/// Base class for the namespaces made of a static table of builders
/// (upstream: `static [$buildXFAObject](name, attributes)` combined with
/// `Object.hasOwn(XxxNamespace, name)`).
abstract class XFABuilderTableNamespace implements XFANamespace {
  const XFABuilderTableNamespace();

  Map<String, XFAObjectBuilder> get builders;

  @override
  XFAObject? $buildXFAObject(String name, XFAAttributes attributes) {
    final builder = builders[name];
    if (builder != null) {
      return builder(attributes);
    }
    return null;
  }
}
