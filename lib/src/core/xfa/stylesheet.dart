// Copyright 2021 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

import 'namespaces.dart';
import 'xfa_object.dart';

final int _stylesheetNsId = NamespaceIds.stylesheet.id;

class Stylesheet extends XFAObject {
  Stylesheet(XFAAttributes attributes)
      : super(_stylesheetNsId, 'stylesheet', hasChildren: true);

  @override
  Stylesheet $createInstance() => Stylesheet(XFAAttributes());
}

class StylesheetNamespace extends XFABuilderTableNamespace {
  const StylesheetNamespace();

  static final Map<String, XFAObjectBuilder> _builders = {
    'stylesheet': Stylesheet.new,
  };

  @override
  Map<String, XFAObjectBuilder> get builders => _builders;
}
