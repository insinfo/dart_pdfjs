// Copyright 2016 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//     http://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.

/// Port of `web/viewer.js`: builds the [ViewerConfiguration] from the DOM of
/// `viewer.html` (see `example/index.html`) and starts the application.
library;

import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:web/web.dart' as web;

import 'annotation_editor_params.dart';
import 'app.dart';
import 'pdf_find_bar.dart';
import 'pdf_thumbnail_viewer.dart';
import 'secondary_toolbar.dart';
import 'toolbar.dart';
import 'views_manager.dart';

export 'app.dart' show PDFViewerApplication, ViewerConfiguration;

/// The application instance used by the standalone viewer, see
/// `window.PDFViewerApplication` upstream.
final PDFViewerApplication pdfViewerApplication = PDFViewerApplication();

/// Looks elements up by id, as `document.getElementById` in
/// `getViewerConfiguration()`.
final class _Elements {
  _Elements(this.root);

  final web.Document root;

  /// The first missing id, if any: the configuration part that needs it is
  /// then left out.
  final List<String> missing = <String>[];

  T? optional<T extends web.Element>(String id) =>
      root.getElementById(id) as T?;

  T required<T extends web.Element>(String id) {
    final element = root.getElementById(id);
    if (element == null) {
      missing.add(id);
      // Never used: the part is discarded (see [part]).
      return root.createElement('div') as T;
    }
    return element as T;
  }

  /// Builds a configuration part, or returns `null` when one of its required
  /// elements is missing.
  P? part<P>(P Function() build) {
    final before = missing.length;
    final result = build();
    if (missing.length != before) {
      missing.length = before;
      return null;
    }
    return result;
  }

  ViewerElementGroup group(Map<String, String> ids) => <String, web.Element?>{
        for (final MapEntry(key: name, value: id) in ids.entries)
          name: root.getElementById(id),
      };
}

/// Returns the viewer configuration, built from the DOM of [document]
/// (defaults to the current document).
///
/// Throws a [StateError] when one of the elements that the application can't
/// do without (`#mainContainer`, `#viewerContainer` and `#viewer`) is
/// missing.
ViewerConfiguration getViewerConfiguration([web.Document? document]) {
  final doc = document ?? web.document;
  final e = _Elements(doc);

  final principalContainer = e.optional<web.HTMLElement>('mainContainer');
  final mainContainer = e.optional<web.HTMLDivElement>('viewerContainer');
  final viewerContainer = e.optional<web.HTMLDivElement>('viewer');
  if (principalContainer == null ||
      mainContainer == null ||
      viewerContainer == null) {
    throw StateError(
      'The viewer requires the #mainContainer, #viewerContainer and #viewer '
      'elements.',
    );
  }

  return ViewerConfiguration(
    appContainer: doc.body!,
    principalContainer: principalContainer,
    mainContainer: mainContainer,
    viewerContainer: viewerContainer,
    viewerAlert: e.optional<web.HTMLElement>('viewer-alert'),
    toolbar: e.part(
      () => ToolbarOptions(
        container: e.required('toolbarContainer'),
        numPages: e.required('numPages'),
        pageNumber: e.required('pageNumber'),
        scaleSelect: e.required('scaleSelect'),
        customScaleOption: e.required('customScaleOption'),
        previous: e.required('previous'),
        next: e.required('next'),
        zoomIn: e.required('zoomInButton'),
        zoomOut: e.required('zoomOutButton'),
        print: e.required('printButton'),
        editorCommentButton: e.required('editorCommentButton'),
        editorCommentParamsToolbar: e.required('editorCommentParamsToolbar'),
        editorFreeTextButton: e.required('editorFreeTextButton'),
        editorFreeTextParamsToolbar: e.required('editorFreeTextParamsToolbar'),
        editorHighlightButton: e.required('editorHighlightButton'),
        editorHighlightParamsToolbar:
            e.required('editorHighlightParamsToolbar'),
        editorHighlightColorPicker:
            e.optional<web.HTMLElement>('editorHighlightColorPicker'),
        editorInkButton: e.required('editorInkButton'),
        editorInkParamsToolbar: e.required('editorInkParamsToolbar'),
        editorStampButton: e.required('editorStampButton'),
        editorStampParamsToolbar: e.required('editorStampParamsToolbar'),
        editorSignatureButton: e.required('editorSignatureButton'),
        editorSignatureParamsToolbar:
            e.required('editorSignatureParamsToolbar'),
        download: e.required('downloadButton'),
      ),
    ),
    secondaryToolbar: e.part(
      () => SecondaryToolbarOptions(
        toolbar: e.required('secondaryToolbar'),
        toggleButton: e.required('secondaryToolbarToggleButton'),
        presentationModeButton: e.required('presentationMode'),
        openFileButton: e.required('secondaryOpenFile'),
        printButton: e.required('secondaryPrint'),
        downloadButton: e.required('secondaryDownload'),
        viewBookmarkButton: e.required('viewBookmark'),
        firstPageButton: e.required('firstPage'),
        lastPageButton: e.required('lastPage'),
        pageRotateCwButton: e.required('pageRotateCw'),
        pageRotateCcwButton: e.required('pageRotateCcw'),
        cursorSelectToolButton: e.required('cursorSelectTool'),
        cursorHandToolButton: e.required('cursorHandTool'),
        scrollPageButton: e.required('scrollPage'),
        scrollVerticalButton: e.required('scrollVertical'),
        scrollHorizontalButton: e.required('scrollHorizontal'),
        scrollWrappedButton: e.required('scrollWrapped'),
        spreadNoneButton: e.required('spreadNone'),
        spreadOddButton: e.required('spreadOdd'),
        spreadEvenButton: e.required('spreadEven'),
        imageAltTextSettingsButton: e.required('imageAltTextSettings'),
        documentPropertiesButton: e.required('documentProperties'),
      ),
    ),
    imageAltTextSettingsSeparator:
        e.optional<web.HTMLElement>('imageAltTextSettingsSeparator'),
    viewsManager: e.part(
      () => ViewsManagerConfiguration(
        elements: ViewsManagerElements(
          outerContainer: e.required('outerContainer'),
          toggleButton: e.required('viewsManagerToggleButton'),
          sidebarContainer: e.required('viewsManager'),
          resizer: e.required('viewsManagerResizer'),
          thumbnailButton: e.required('thumbnailsViewMenu'),
          outlineButton: e.required('outlinesViewMenu'),
          attachmentsButton: e.required('attachmentsViewMenu'),
          layersButton: e.required('layersViewMenu'),
          selectorButton: e.required('viewsManagerSelectorButton'),
          selectorOptions: e.required('viewsManagerSelectorOptions'),
          thumbnailsView: e.required('thumbnailsView'),
          outlinesView: e.required('outlinesView'),
          attachmentsView: e.required('attachmentsView'),
          layersView: e.required('layersView'),
          addFileButton: e.required('viewsManagerAddFileButton'),
          currentOutlineButton: e.required('viewsManagerCurrentOutlineButton'),
          headerLabel: e.required('viewsManagerHeaderLabel'),
          status: e.required('viewsManagerStatus'),
        ),
        addFilePicker:
            e.optional<web.HTMLInputElement>('viewsManagerAddFilePicker'),
        statusBar: e.group(const {
          'viewsManagerStatusAction': 'viewsManagerStatusAction',
          'viewsManagerStatusActionDeselectButton':
              'viewsManagerStatusActionDeselectButton',
          'viewsManagerStatusActionLabel': 'viewsManagerStatusActionLabel',
        }),
        undoBar: e.group(const {
          'viewsManagerStatusUndo': 'viewsManagerStatusUndo',
          'viewsManagerStatusUndoLabel': 'viewsManagerStatusUndoLabel',
          'viewsManagerStatusUndoButton': 'viewsManagerStatusUndoButton',
          'viewsManagerStatusUndoCloseButton':
              'viewsManagerStatusUndoCloseButton',
        }),
        waitingBar: e.group(const {
          'container': 'viewsManagerStatusWaiting',
          'closeButton': 'viewsManagerStatusWaitingCloseButton',
          'label': 'viewsManagerStatusWaitingLabel',
        }),
        manageMenu: e.part(
          () => ThumbnailManageMenuOptions(
            button: e.required('viewsManagerStatusActionButton'),
            menu: e.required('viewsManagerStatusActionOptions'),
            copy: e.required('viewsManagerStatusActionCopy'),
            cut: e.required('viewsManagerStatusActionCut'),
            delete: e.required('viewsManagerStatusActionDelete'),
            exportSelected: e.required('viewsManagerStatusActionExport'),
          ),
        ),
      ),
    ),
    findBar: e.part(
      () => PDFFindBarOptions(
        bar: e.required('findbar'),
        toggleButton: e.required('viewFindButton'),
        findField: e.required('findInput'),
        highlightAllCheckbox: e.required('findHighlightAll'),
        caseSensitiveCheckbox: e.required('findMatchCase'),
        matchDiacriticsCheckbox: e.required('findMatchDiacritics'),
        entireWordCheckbox: e.required('findEntireWord'),
        findMsg: e.required('findMsg'),
        findResultsCount: e.required('findResultsCount'),
        findPreviousButton: e.required('findPreviousButton'),
        findNextButton: e.required('findNextButton'),
      ),
    ),
    passwordOverlay: e.part(
      () => PasswordOverlayConfiguration(
        dialog: e.required('passwordDialog'),
        label: e.required('passwordText'),
        input: e.required('password'),
        submitButton: e.required('passwordSubmit'),
        cancelButton: e.required('passwordCancel'),
      ),
    ),
    documentProperties: e.part(
      () => DocumentPropertiesConfiguration(
        dialog: e.required('documentPropertiesDialog'),
        closeButton: e.required('documentPropertiesClose'),
        fields: <String, web.HTMLElement>{
          'fileName': e.required('fileNameField'),
          'fileSize': e.required('fileSizeField'),
          'title': e.required('titleField'),
          'author': e.required('authorField'),
          'subject': e.required('subjectField'),
          'keywords': e.required('keywordsField'),
          'creationDate': e.required('creationDateField'),
          'modificationDate': e.required('modificationDateField'),
          'creator': e.required('creatorField'),
          'producer': e.required('producerField'),
          'version': e.required('versionField'),
          'pageCount': e.required('pageCountField'),
          'pageSize': e.required('pageSizeField'),
          'linearized': e.required('linearizedField'),
        },
      ),
    ),
    altTextDialog: e.group(const {
      'dialog': 'altTextDialog',
      'optionDescription': 'descriptionButton',
      'optionDecorative': 'decorativeButton',
      'textarea': 'descriptionTextarea',
      'cancelButton': 'altTextCancel',
      'saveButton': 'altTextSave',
    }),
    newAltTextDialog: e.group(const {
      'dialog': 'newAltTextDialog',
      'title': 'newAltTextTitle',
      'descriptionContainer': 'newAltTextDescriptionContainer',
      'textarea': 'newAltTextDescriptionTextarea',
      'disclaimer': 'newAltTextDisclaimer',
      'learnMore': 'newAltTextLearnMore',
      'imagePreview': 'newAltTextImagePreview',
      'createAutomatically': 'newAltTextCreateAutomatically',
      'createAutomaticallyButton': 'newAltTextCreateAutomaticallyButton',
      'downloadModel': 'newAltTextDownloadModel',
      'downloadModelDescription': 'newAltTextDownloadModelDescription',
      'error': 'newAltTextError',
      'errorCloseButton': 'newAltTextCloseButton',
      'cancelButton': 'newAltTextCancel',
      'notNowButton': 'newAltTextNotNow',
      'saveButton': 'newAltTextSave',
    }),
    altTextSettingsDialog: e.group(const {
      'dialog': 'altTextSettingsDialog',
      'createModelButton': 'createModelButton',
      'learnMore': 'altTextSettingsLearnMore',
      'showAltTextDialogButton': 'showAltTextDialogButton',
      'altTextSettingsCloseButton': 'altTextSettingsCloseButton',
      'closeButton': 'altTextSettingsCloseButton',
    }),
    addSignatureDialog: e.group(const {
      'dialog': 'addSignatureDialog',
      'panels': 'addSignatureActionContainer',
      'typeButton': 'addSignatureTypeButton',
      'typeInput': 'addSignatureTypeInput',
      'drawButton': 'addSignatureDrawButton',
      'drawSVG': 'addSignatureDraw',
      'drawPlaceholder': 'addSignatureDrawPlaceholder',
      'drawThickness': 'addSignatureDrawThickness',
      'imageButton': 'addSignatureImageButton',
      'imageSVG': 'addSignatureImage',
      'imagePlaceholder': 'addSignatureImagePlaceholder',
      'imagePicker': 'addSignatureFilePicker',
      'imagePickerLink': 'addSignatureImageBrowse',
      'description': 'addSignatureDescription',
      'clearButton': 'clearSignatureButton',
      'saveContainer': 'addSignatureSaveContainer',
      'saveCheckbox': 'addSignatureSaveCheckbox',
      'errorBar': 'addSignatureError',
      'errorTitle': 'addSignatureErrorTitle',
      'errorDescription': 'addSignatureErrorDescription',
      'errorCloseButton': 'addSignatureErrorCloseButton',
      'cancelButton': 'addSignatureCancelButton',
      'addButton': 'addSignatureAddButton',
    }),
    editSignatureDialog: e.group(const {
      'dialog': 'editSignatureDescriptionDialog',
      'description': 'editSignatureDescription',
      'editSignatureView': 'editSignatureView',
      'cancelButton': 'editSignatureCancelButton',
      'updateButton': 'editSignatureUpdateButton',
    }),
    annotationEditorParams: e.part(
      () => AnnotationEditorParamsOptions(
        editorFreeTextFontSize: e.required('editorFreeTextFontSize'),
        editorFreeTextColor: e.required('editorFreeTextColor'),
        editorInkColor: e.required('editorInkColor'),
        editorInkThickness: e.required('editorInkThickness'),
        editorInkOpacity: e.required('editorInkOpacity'),
        editorStampAddImage: e.required('editorStampAddImage'),
        editorSignatureAddSignature: e.required('editorSignatureAddSignature'),
        editorFreeHighlightThickness:
            e.required('editorFreeHighlightThickness'),
        editorHighlightShowAll: e.required('editorHighlightShowAll'),
      ),
    ),
    editorCommentsSidebar: e.group(const {
      'editorCommentsSidebar': 'editorCommentsSidebar',
      'editorCommentsSidebarCount': 'editorCommentsSidebarCount',
      'editorCommentsSidebarTitle': 'editorCommentsSidebarTitle',
      'editorCommentsSidebarCloseButton': 'editorCommentsSidebarCloseButton',
      'editorCommentsSidebarList': 'editorCommentsSidebarList',
      'editorCommentsSidebarResizer': 'editorCommentsSidebarResizer',
    }),
    printContainer: e.optional<web.HTMLElement>('printContainer'),
    editorUndoBar: e.part(
      () => EditorUndoBarConfiguration(
        container: e.required('editorUndoBar'),
        message: e.required('editorUndoBarMessage'),
        undoButton: e.required('editorUndoBarUndoButton'),
        closeButton: e.required('editorUndoBarCloseButton'),
      ),
    ),
    editCommentDialog: e.group(const {
      'dialog': 'commentManagerDialog',
      'toolbar': 'commentManagerToolbar',
      'title': 'commentManagerTitle',
      'textInput': 'commentManagerTextInput',
      'cancelButton': 'commentManagerCancelButton',
      'saveButton': 'commentManagerSaveButton',
    }),
  );
}

/// Builds the configuration and runs [app] (default: [pdfViewerApplication]).
Future<void> webViewerLoad([PDFViewerApplication? app]) async {
  final config = getViewerConfiguration();

  // Give custom implementations of the default viewer a simpler way to
  // set various `AppOptions`, by dispatching an event once all viewer
  // files are loaded but *before* the viewer initialization has run.
  final detail = JSObject()..setProperty('source'.toJS, web.window);
  final event = web.CustomEvent(
    'webviewerloaded',
    web.CustomEventInit(bubbles: true, cancelable: true, detail: detail),
  );
  try {
    // Attempt to dispatch the event at the embedding `document`,
    // in order to support cases where the viewer is embedded in
    // a *dynamically* created <iframe> element.
    web.window.parent!.document.dispatchEvent(event);
  } catch (ex) {
    // The viewer could be in e.g. a cross-origin <iframe> element,
    // fallback to dispatching the event at the current `document`.
    web.console.error('webviewerloaded: $ex'.toJS);
    web.document.dispatchEvent(event);
  }
  await (app ?? pdfViewerApplication).run(config);
}

/// Starts the viewer once the DOM is ready, as `viewer.js` does when it is
/// loaded.
void bootstrapViewer([PDFViewerApplication? app]) {
  // Block the "load" event until all pages are loaded, to ensure that printing
  // works in Firefox; see https://bugzilla.mozilla.org/show_bug.cgi?id=1618553
  final document = web.document as JSObject;
  if (document.has('blockUnblockOnload')) {
    document.callMethod('blockUnblockOnload'.toJS, true.toJS);
  }

  final readyState = web.document.readyState;
  if (readyState == 'interactive' || readyState == 'complete') {
    unawaited(webViewerLoad(app));
  } else {
    web.document.addEventListener(
      'DOMContentLoaded',
      ((web.Event _) => unawaited(webViewerLoad(app))).toJS,
      true.toJS,
    );
  }
}
