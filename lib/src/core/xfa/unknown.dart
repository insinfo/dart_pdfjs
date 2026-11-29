// Copyright 2021 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

import 'namespaces.dart';
import 'xfa_object.dart';

class UnknownNamespace implements XFANamespace {
  UnknownNamespace(this.namespaceId);

  final int namespaceId;

  @override
  XFAObject? $buildXFAObject(String name, XFAAttributes attributes) {
    return XmlObject(namespaceId, name, attributes);
  }
}
