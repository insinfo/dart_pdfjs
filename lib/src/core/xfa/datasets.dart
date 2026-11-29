// Copyright 2021 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

import 'namespaces.dart';
import 'xfa_object.dart';

final int _datasetsNsId = NamespaceIds.datasets.id;

class Data extends XmlObject {
  Data(XFAAttributes attributes) : super(_datasetsNsId, 'data', attributes);

  @override
  Data $createInstance() => Data(XFAAttributes());

  @override
  bool $isNsAgnostic() => true;
}

class Datasets extends XFAObject {
  Datasets(XFAAttributes attributes)
      : super(_datasetsNsId, 'datasets', hasChildren: true) {
    this['data'] = null;
    this['Signature'] = null;
  }

  XFAObject? get data => prop('data');
  // ignore: non_constant_identifier_names
  XFAObject? get Signature => prop('Signature');

  @override
  Datasets $createInstance() => Datasets(XFAAttributes());

  @override
  bool $onChild(XFAObject child) {
    final name = child.$nodeName;
    if ((name == 'data' && child.$namespaceId == _datasetsNsId) ||
        (name == 'Signature' &&
            child.$namespaceId == NamespaceIds.signature.id)) {
      this[name] = child;
    }
    $appendChild(child);
    // Upstream returns `undefined`.
    return false;
  }
}

class DatasetsNamespace extends XFABuilderTableNamespace {
  const DatasetsNamespace();

  static final Map<String, XFAObjectBuilder> _builders = {
    'datasets': Datasets.new,
    'data': Data.new,
  };

  @override
  Map<String, XFAObjectBuilder> get builders => _builders;
}
