// qcms
// Copyright (C) 2009-2024 Mozilla Corporation
// Copyright (C) 1998-2007 Marti Maria
// MIT License, see the LICENSE_QCMS file in this directory.
//
// Ported to Dart, 2026.

/// Pure Dart port of the parts of the qcms color management library
/// (https://github.com/FirefoxGraphics/qcms) used by pdf.js, which upstream
/// runs as a WebAssembly module (`external/qcms/qcms_bg.wasm`).
///
/// Supported profiles: ICC v2 and v4 display, input, output and color space
/// class profiles with a Gray, RGB or CMYK color space and a XYZ or Lab PCS;
/// `curv`/`para` (types 0-4) TRCs, `XYZ ` colorants, and `mft1`, `mft2` and
/// `mAB ` AToB transforms. The destination is always the qcms built-in sRGB
/// profile.
library;

export 'iccread.dart' show IccProfile, IccProfileException;
export 'transform.dart' show QcmsDataType, QcmsIntent, QcmsTransform;
