// Copyright 2021 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

import 'namespaces.dart';
import 'xfa_object.dart';

final int _xdpNsId = NamespaceIds.xdp.id;

class Xdp extends XFAObject {
  Xdp(XFAAttributes attributes) : super(_xdpNsId, 'xdp', hasChildren: true) {
    this['uuid'] = attributes['uuid'] ?? '';
    this['timeStamp'] = attributes['timeStamp'] ?? '';
    this['config'] = null;
    this['connectionSet'] = null;
    this['datasets'] = null;
    this['localeSet'] = null;
    this['stylesheet'] = XFAObjectArray<XFAObject>();
    this['template'] = null;
  }

  String get uuid => prop('uuid');
  String get timeStamp => prop('timeStamp');
  XFAObject? get config => prop('config');
  XFAObject? get connectionSet => prop('connectionSet');
  XFAObject? get datasets => prop('datasets');
  XFAObject? get localeSet => prop('localeSet');
  XFAObjectArray<XFAObject> get stylesheet => prop('stylesheet');
  XFAObject? get template => prop('template');

  @override
  Xdp $createInstance() => Xdp(XFAAttributes());

  @override
  bool $onChildCheck(XFAObject child) {
    final ns = NamespaceIds.entries[child.$nodeName];
    return ns != null && child.$namespaceId == ns.id;
  }
}

class XdpNamespace extends XFABuilderTableNamespace {
  const XdpNamespace();

  static final Map<String, XFAObjectBuilder> _builders = {
    'xdp': Xdp.new,
  };

  @override
  Map<String, XFAObjectBuilder> get builders => _builders;
}
