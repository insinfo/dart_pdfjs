// Copyright 2026. Apache License 2.0.

import 'filter_factory.dart';

/// The `DOMFilterFactory` of a document (`FilterFactory` in pdf.js).
Object? createDefaultFilterFactory(String docId) =>
    DOMFilterFactory(docId: docId);
