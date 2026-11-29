// Copyright 2021 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

import 'namespaces.dart';
import 'xfa_object.dart';

final int _signatureNsId = NamespaceIds.signature.id;

class Signature extends XFAObject {
  Signature(XFAAttributes attributes)
      : super(_signatureNsId, 'signature', hasChildren: true);

  @override
  Signature $createInstance() => Signature(XFAAttributes());
}

class SignatureNamespace extends XFABuilderTableNamespace {
  const SignatureNamespace();

  static final Map<String, XFAObjectBuilder> _builders = {
    'signature': Signature.new,
  };

  @override
  Map<String, XFAObjectBuilder> get builders => _builders;
}
