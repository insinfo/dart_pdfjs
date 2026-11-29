// Copyright 2021 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

import 'config.dart';
import 'connection_set.dart';
import 'datasets.dart';
import 'locale_set.dart';
import 'namespaces.dart';
import 'signature.dart';
import 'stylesheet.dart';
import 'template.dart';
import 'xdp.dart';
import 'xhtml.dart';

abstract final class NamespaceSetUp {
  static const XFANamespace config = ConfigNamespace();
  static const XFANamespace connection = ConnectionSetNamespace();
  static const XFANamespace datasets = DatasetsNamespace();
  static const XFANamespace localeSet = LocaleSetNamespace();
  static const XFANamespace signature = SignatureNamespace();
  static const XFANamespace stylesheet = StylesheetNamespace();
  static const XFANamespace template = TemplateNamespace();
  static const XFANamespace xdp = XdpNamespace();
  static const XFANamespace xhtml = XhtmlNamespace();

  /// Upstream `NamespaceSetUp[name]`.
  ///
  /// As upstream, the connection set namespace is registered under the
  /// `connection` key, which doesn't match its `NamespaceIds` name
  /// (`connectionSet`): connection set elements are consequently built as
  /// unknown elements by the builder.
  static const Map<String, XFANamespace> all = {
    'config': config,
    'connection': connection,
    'datasets': datasets,
    'localeSet': localeSet,
    'signature': signature,
    'stylesheet': stylesheet,
    'template': template,
    'xdp': xdp,
    'xhtml': xhtml,
  };
}
