// Copyright 2012 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

/// The hooks used by the display layer for the pdf.js developer tools
/// (`web/debugger.mjs`).
///
/// pdf.js looks the tools up on `globalThis` (`globalThis.StepperManager`,
/// `globalThis.FontInspector` and `globalThis.Stats`), when the `pdfBug` API
/// parameter is set; the Dart port registers them in [PDFBugGlobals]
/// instead.
library;

import '../core/operator_list.dart';
import 'canvas_bbox_reader.dart';
import 'display_utils.dart' show StatTimer;
import 'font_face_object.dart';

/// The properties of a debugging tool used by the display layer.
abstract interface class PDFBugTool {
  /// Whether the tool has been enabled (through the `#pdfbug=` hash
  /// parameter of the viewer).
  bool get enabled;
}

/// The stepper of the operator list of a page: it pauses the rendering on
/// the break points.
abstract interface class PDFBugStepper {
  /// The index of the next operation to break on, if any.
  int? get nextBreakPoint;
  set nextBreakPoint(int? value);

  /// Called when the rendering starts, with the (possibly partial) operator
  /// list of the page.
  void init(OperatorList operatorList);

  /// Called when operations are appended to the operator list.
  void updateOperatorList(OperatorList operatorList);

  /// The first break point after the current one.
  int? getNextBreakPoint();

  /// Pauses the rendering at [idx]; [callback] resumes it.
  void breakIt(int idx, void Function() callback);

  /// Whether the operation at [idx] must not be executed.
  bool shouldSkip(int idx);

  /// Receives the bounding boxes and the dependencies recorded during the
  /// rendering.
  void setOperatorBBoxes(
    BBoxReader bboxes,
    Map<int, DependencyDebugMetadata> metadata,
  );
}

/// `globalThis.StepperManager`.
abstract interface class PDFBugStepperManager implements PDFBugTool {
  /// Creates the stepper of the page at [pageIndex].
  PDFBugStepper create(int pageIndex);
}

/// `globalThis.FontInspector`.
abstract interface class PDFBugFontInspector implements PDFBugTool {
  /// Called when a font is loaded; [url] is the `src` of the `@font-face`
  /// rule, when the font is loaded through CSS.
  void fontAdded(FontFaceObject fontObj, [String? url]);
}

/// `globalThis.Stats`.
abstract interface class PDFBugStats implements PDFBugTool {
  /// Shows the timings of the rendering of the page [pageNumber].
  void add(int pageNumber, StatTimer? stat);
}

/// The registered debugging tools (the `globalThis` properties set by
/// `web/debugger.mjs` in pdf.js).
abstract final class PDFBugGlobals {
  /// `globalThis.StepperManager`.
  static PDFBugStepperManager? stepperManager;

  /// `globalThis.FontInspector`.
  static PDFBugFontInspector? fontInspector;

  /// `globalThis.Stats`.
  static PDFBugStats? stats;

  /// Unregisters all the tools.
  static void reset() {
    stepperManager = null;
    fontInspector = null;
    stats = null;
  }
}
