// Copyright 2021 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

import 'namespaces.dart';
import 'xfa_object.dart';

final int _nsId = NamespaceIds.connectionSet.id;

class ConnectionSet extends XFAObject {
  ConnectionSet(XFAAttributes attributes)
      : super(_nsId, 'connectionSet', hasChildren: true) {
    this['wsdlConnection'] = XFAObjectArray<WsdlConnection>();
    this['xmlConnection'] = XFAObjectArray<XmlConnection>();
    this['xsdConnection'] = XFAObjectArray<XsdConnection>();
  }

  XFAObjectArray<WsdlConnection> get wsdlConnection => prop('wsdlConnection');
  XFAObjectArray<XmlConnection> get xmlConnection => prop('xmlConnection');
  XFAObjectArray<XsdConnection> get xsdConnection => prop('xsdConnection');

  @override
  ConnectionSet $createInstance() => ConnectionSet(XFAAttributes());
}

class EffectiveInputPolicy extends XFAObject {
  EffectiveInputPolicy(XFAAttributes attributes)
      : super(_nsId, 'effectiveInputPolicy') {
    this['id'] = attributes['id'] ?? '';
    this['name'] = attributes['name'] ?? '';
    this['use'] = attributes['use'] ?? '';
    this['usehref'] = attributes['usehref'] ?? '';
  }

  String get id => prop('id');
  String get name => prop('name');
  String get use => prop('use');
  String get usehref => prop('usehref');

  @override
  EffectiveInputPolicy $createInstance() =>
      EffectiveInputPolicy(XFAAttributes());
}

class EffectiveOutputPolicy extends XFAObject {
  EffectiveOutputPolicy(XFAAttributes attributes)
      : super(_nsId, 'effectiveOutputPolicy') {
    this['id'] = attributes['id'] ?? '';
    this['name'] = attributes['name'] ?? '';
    this['use'] = attributes['use'] ?? '';
    this['usehref'] = attributes['usehref'] ?? '';
  }

  String get id => prop('id');
  String get name => prop('name');
  String get use => prop('use');
  String get usehref => prop('usehref');

  @override
  EffectiveOutputPolicy $createInstance() =>
      EffectiveOutputPolicy(XFAAttributes());
}

class Operation extends StringObject {
  Operation(XFAAttributes attributes) : super(_nsId, 'operation') {
    this['id'] = attributes['id'] ?? '';
    this['input'] = attributes['input'] ?? '';
    this['name'] = attributes['name'] ?? '';
    this['output'] = attributes['output'] ?? '';
    this['use'] = attributes['use'] ?? '';
    this['usehref'] = attributes['usehref'] ?? '';
  }

  String get id => prop('id');
  String get input => prop('input');
  String get name => prop('name');
  String get output => prop('output');
  String get use => prop('use');
  String get usehref => prop('usehref');

  @override
  Operation $createInstance() => Operation(XFAAttributes());
}

class RootElement extends StringObject {
  RootElement(XFAAttributes attributes) : super(_nsId, 'rootElement') {
    this['id'] = attributes['id'] ?? '';
    this['name'] = attributes['name'] ?? '';
    this['use'] = attributes['use'] ?? '';
    this['usehref'] = attributes['usehref'] ?? '';
  }

  String get id => prop('id');
  String get name => prop('name');
  String get use => prop('use');
  String get usehref => prop('usehref');

  @override
  RootElement $createInstance() => RootElement(XFAAttributes());
}

class SoapAction extends StringObject {
  SoapAction(XFAAttributes attributes) : super(_nsId, 'soapAction') {
    this['id'] = attributes['id'] ?? '';
    this['name'] = attributes['name'] ?? '';
    this['use'] = attributes['use'] ?? '';
    this['usehref'] = attributes['usehref'] ?? '';
  }

  String get id => prop('id');
  String get name => prop('name');
  String get use => prop('use');
  String get usehref => prop('usehref');

  @override
  SoapAction $createInstance() => SoapAction(XFAAttributes());
}

class SoapAddress extends StringObject {
  SoapAddress(XFAAttributes attributes) : super(_nsId, 'soapAddress') {
    this['id'] = attributes['id'] ?? '';
    this['name'] = attributes['name'] ?? '';
    this['use'] = attributes['use'] ?? '';
    this['usehref'] = attributes['usehref'] ?? '';
  }

  String get id => prop('id');
  String get name => prop('name');
  String get use => prop('use');
  String get usehref => prop('usehref');

  @override
  SoapAddress $createInstance() => SoapAddress(XFAAttributes());
}

class Uri extends StringObject {
  Uri(XFAAttributes attributes) : super(_nsId, 'uri') {
    this['id'] = attributes['id'] ?? '';
    this['name'] = attributes['name'] ?? '';
    this['use'] = attributes['use'] ?? '';
    this['usehref'] = attributes['usehref'] ?? '';
  }

  String get id => prop('id');
  String get name => prop('name');
  String get use => prop('use');
  String get usehref => prop('usehref');

  @override
  Uri $createInstance() => Uri(XFAAttributes());
}

class WsdlAddress extends StringObject {
  WsdlAddress(XFAAttributes attributes) : super(_nsId, 'wsdlAddress') {
    this['id'] = attributes['id'] ?? '';
    this['name'] = attributes['name'] ?? '';
    this['use'] = attributes['use'] ?? '';
    this['usehref'] = attributes['usehref'] ?? '';
  }

  String get id => prop('id');
  String get name => prop('name');
  String get use => prop('use');
  String get usehref => prop('usehref');

  @override
  WsdlAddress $createInstance() => WsdlAddress(XFAAttributes());
}

class WsdlConnection extends XFAObject {
  WsdlConnection(XFAAttributes attributes)
      : super(_nsId, 'wsdlConnection', hasChildren: true) {
    this['dataDescription'] = attributes['dataDescription'] ?? '';
    this['name'] = attributes['name'] ?? '';
    this['effectiveInputPolicy'] = null;
    this['effectiveOutputPolicy'] = null;
    this['operation'] = null;
    this['soapAction'] = null;
    this['soapAddress'] = null;
    this['wsdlAddress'] = null;
  }

  String get dataDescription => prop('dataDescription');
  String get name => prop('name');
  EffectiveInputPolicy? get effectiveInputPolicy =>
      prop('effectiveInputPolicy');
  EffectiveOutputPolicy? get effectiveOutputPolicy =>
      prop('effectiveOutputPolicy');
  Operation? get operation => prop('operation');
  SoapAction? get soapAction => prop('soapAction');
  SoapAddress? get soapAddress => prop('soapAddress');
  WsdlAddress? get wsdlAddress => prop('wsdlAddress');

  @override
  WsdlConnection $createInstance() => WsdlConnection(XFAAttributes());
}

class XmlConnection extends XFAObject {
  XmlConnection(XFAAttributes attributes)
      : super(_nsId, 'xmlConnection', hasChildren: true) {
    this['dataDescription'] = attributes['dataDescription'] ?? '';
    this['name'] = attributes['name'] ?? '';
    this['uri'] = null;
  }

  String get dataDescription => prop('dataDescription');
  String get name => prop('name');
  Uri? get uri => prop('uri');

  @override
  XmlConnection $createInstance() => XmlConnection(XFAAttributes());
}

class XsdConnection extends XFAObject {
  XsdConnection(XFAAttributes attributes)
      : super(_nsId, 'xsdConnection', hasChildren: true) {
    this['dataDescription'] = attributes['dataDescription'] ?? '';
    this['name'] = attributes['name'] ?? '';
    this['rootElement'] = null;
    this['uri'] = null;
  }

  String get dataDescription => prop('dataDescription');
  String get name => prop('name');
  RootElement? get rootElement => prop('rootElement');
  Uri? get uri => prop('uri');

  @override
  XsdConnection $createInstance() => XsdConnection(XFAAttributes());
}

class ConnectionSetNamespace extends XFABuilderTableNamespace {
  const ConnectionSetNamespace();

  static final Map<String, XFAObjectBuilder> _builders = {
    'connectionSet': ConnectionSet.new,
    'effectiveInputPolicy': EffectiveInputPolicy.new,
    'effectiveOutputPolicy': EffectiveOutputPolicy.new,
    'operation': Operation.new,
    'rootElement': RootElement.new,
    'soapAction': SoapAction.new,
    'soapAddress': SoapAddress.new,
    'uri': Uri.new,
    'wsdlAddress': WsdlAddress.new,
    'wsdlConnection': WsdlConnection.new,
    'xmlConnection': XmlConnection.new,
    'xsdConnection': XsdConnection.new,
  };

  @override
  Map<String, XFAObjectBuilder> get builders => _builders;
}
