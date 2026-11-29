// Copyright 2014 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

part of 'annotation_layer.dart';

/// The focus state shared by the `Focus`/`Blur` listeners.
class _ElementData {
  bool focused = false;
}

/// The state of a text widget (upstream `elementData`).
class _TextElementData extends _ElementData {
  _TextElementData(this.userValue, this.formattedValue);

  Object? userValue;
  String? formattedValue;
  Object? lastCommittedValue;
  int commitKey = 1;
}

typedef _ValueGetter = Object? Function(web.Event event);

class WidgetAnnotationElement extends AnnotationElement {
  WidgetAnnotationElement(super.parameters, {super.isRenderable});

  @override
  web.HTMLElement render() {
    // Show only the container for unsupported field types.
    return container;
  }

  void showElementAndHideCanvas(web.HTMLElement element) {
    if (data['hasOwnCanvas'] == true) {
      final previousSibling = element.previousSibling;
      if (previousSibling?.nodeName == 'CANVAS') {
        (previousSibling! as web.HTMLElement).hidden = true.toJS;
      }
      element.hidden = false.toJS;
    }
  }

  bool _getKeyModifier(web.MouseEvent event) =>
      EditorFeatureTest.isMac ? event.metaKey : event.ctrlKey;

  Map<Object?, Object?>? get _actions {
    final actions = data['actions'];
    return actions is Map ? actions : null;
  }

  void _setEventListener(
    web.HTMLElement element,
    _ElementData? elementData,
    String baseName,
    String eventName,
    _ValueGetter? valueGetter,
  ) {
    if (baseName.contains('mouse')) {
      // Mouse events
      _addListener(element, baseName, (event) {
        final mouseEvent = event as web.MouseEvent;
        linkService.eventBus?.dispatch('dispatcheventinsandbox', {
          'source': this,
          'detail': {
            'id': data['id'],
            'name': eventName,
            'value': valueGetter?.call(event),
            'shift': mouseEvent.shiftKey,
            'modifier': _getKeyModifier(mouseEvent),
          },
        });
      });
    } else {
      // Non-mouse events
      _addListener(element, baseName, (event) {
        if (baseName == 'blur') {
          if (!elementData!.focused ||
              (event as web.FocusEvent).relatedTarget == null) {
            return;
          }
          elementData.focused = false;
        } else if (baseName == 'focus') {
          if (elementData!.focused) {
            return;
          }
          elementData.focused = true;
        }

        if (valueGetter == null) {
          return;
        }

        linkService.eventBus?.dispatch('dispatcheventinsandbox', {
          'source': this,
          'detail': {
            'id': data['id'],
            'name': eventName,
            'value': valueGetter(event),
          },
        });
      });
    }
  }

  void _setEventListeners(
    web.HTMLElement element,
    _ElementData? elementData,
    List<(String, String)> names,
    _ValueGetter getter,
  ) {
    final actions = _actions;
    for (final (baseName, eventName) in names) {
      if (eventName == 'Action' || actions?[eventName] != null) {
        if (eventName == 'Focus' || eventName == 'Blur') {
          elementData ??= _ElementData();
        }
        _setEventListener(element, elementData, baseName, eventName, getter);
        if (eventName == 'Focus' && actions?['Blur'] == null) {
          // Ensure that elementData will have the correct value.
          _setEventListener(element, elementData, 'blur', 'Blur', null);
        } else if (eventName == 'Blur' && actions?['Focus'] == null) {
          _setEventListener(element, elementData, 'focus', 'Focus', null);
        }
      }
    }
  }

  void _setBackgroundColor(web.HTMLElement element) {
    final color = _hexColor(data['backgroundColor']);
    element.style.backgroundColor = color ?? 'transparent';
  }

  /// Apply text styles to the text in the element.
  void _setTextStyle(web.HTMLElement element) {
    const textAlignment = ['left', 'center', 'right'];
    final defaultAppearanceData = data['defaultAppearanceData'] as Map? ?? {};
    final fontColor = defaultAppearanceData['fontColor'];
    final rawFontSize = _number(defaultAppearanceData['fontSize']);
    final fontSize = rawFontSize != 0 ? rawFontSize : _defaultFontSize;

    final style = element.style;

    // TODO: If the font-size is zero, calculate it based on the height and
    //       width of the element.
    // Not setting `style.fontSize` will use the default font-size for now.

    // We don't use the font, as specified in the PDF document, for the <input>
    // element. Hence using the original `fontSize` could look bad, which is why
    // it's instead based on the field height.
    // If the height is "big" then it could lead to a too big font size
    // so in this case use the one we've in the pdf (hence the min).
    double computedFontSize;
    const borderSize = 2;
    double roundToOneDecimal(double x) => (10 * x).roundToDouble() / 10;
    final rect = _doubles(data['rect'])!;
    if (data['multiLine'] == true) {
      final height = (rect[3] - rect[1] - borderSize).abs();
      var numberOfLines = (height / (lineFactor * fontSize)).round();
      if (numberOfLines == 0) {
        numberOfLines = 1;
      }
      final lineHeight = height / numberOfLines;
      computedFontSize = math.min(
        fontSize.toDouble(),
        roundToOneDecimal(lineHeight / lineFactor),
      );
    } else {
      final height = (rect[3] - rect[1] - borderSize).abs();
      computedFontSize = math.min(
        fontSize.toDouble(),
        roundToOneDecimal(height / lineFactor),
      );
    }
    style.fontSize =
        'calc(${_n(computedFontSize)}px * var(--total-scale-factor))';

    style.color = _hexColor(fontColor) ?? '';

    final alignment = data['textAlignment'];
    if (alignment is int && alignment >= 0 && alignment < 3) {
      style.textAlign = textAlignment[alignment];
    }
  }

  /// Dispatch a `dispatcheventinsandbox` event on the viewer event bus.
  void _dispatchInSandbox(Map<String, Object?> detail) {
    linkService.eventBus?.dispatch('dispatcheventinsandbox', {
      'source': this,
      'detail': detail,
    });
  }
}

class TextWidgetAnnotationElement extends WidgetAnnotationElement {
  TextWidgetAnnotationElement(AnnotationElementParameters parameters)
      : super(
          parameters,
          isRenderable: parameters.renderForms ||
              parameters.data['hasOwnCanvas'] == true ||
              (parameters.data['hasAppearance'] != true &&
                  jsTruthy(parameters.data['fieldValue'])),
        );

  void setPropertyOnSiblings(
    web.HTMLElement base,
    String key,
    Object? value,
    String keyInStorage,
  ) {
    final storage = annotationStorage;
    for (final element in _getElementsByName(
      base.getAttribute('name'),
      /* skipId = */ base.getAttribute('data-element-id'),
    )) {
      final domElement = element.domElement;
      if (domElement != null) {
        _setProperty(domElement, key, value);
      }
      final id = element.id;
      if (id != null) {
        storage.setValue(id, {keyInStorage: value});
      }
    }
  }

  @override
  web.HTMLElement render() {
    final storage = annotationStorage;
    final id = data['id'] as String;

    container.classList.add('textWidgetAnnotation');

    web.HTMLElement element;
    if (renderForms) {
      // NOTE: We cannot set the values using `element.value` below, since it
      //       prevents the AnnotationLayer rasterizer in `test/driver.js`
      //       from parsing the elements correctly for the reference tests.
      final storedData = storage.getValue(id, <String, Object?>{
        'value': data['fieldValue'],
      }) as Map;
      final storedValue = storedData['value'];
      var textContent = jsTruthy(storedValue) ? jsToString(storedValue) : '';
      final rawMaxLen = (storage.getValue(id, <String, Object?>{
        'charLimit': data['maxLen'],
      }) as Map)['charLimit'];
      final maxLen = rawMaxLen is num ? rawMaxLen.toInt() : 0;
      if (maxLen != 0 && textContent.length > maxLen) {
        textContent = textContent.substring(0, maxLen);
      }

      final textContentLines = data['textContent'];
      final formattedValue = storedData['formattedValue'];
      String? fieldFormattedValues = jsTruthy(formattedValue)
          ? jsToString(formattedValue)
          : (textContentLines is List && textContentLines.isNotEmpty
              ? textContentLines.join('\n')
              : null);
      if (fieldFormattedValues != null &&
          fieldFormattedValues.isNotEmpty &&
          data['comb'] == true) {
        fieldFormattedValues = fieldFormattedValues.replaceAll(
          RegExp(r'\s+'),
          '',
        );
      }

      final elementData = _TextElementData(textContent, fieldFormattedValues);

      if (data['multiLine'] == true) {
        element = web.document.createElement('textarea') as web.HTMLElement;
        element.textContent = fieldFormattedValues ?? textContent;
        if (data['doNotScroll'] == true) {
          element.style.overflowY = 'hidden';
        }
      } else {
        final input =
            web.document.createElement('input') as web.HTMLInputElement;
        element = input;
        input.type = data['password'] == true ? 'password' : 'text';
        input.setAttribute('value', fieldFormattedValues ?? textContent);
        if (data['doNotScroll'] == true) {
          input.style.overflowX = 'hidden';
        }
      }
      if (data['hasOwnCanvas'] == true) {
        element.hidden = true.toJS;
      }
      _getElementsByNameSet.add(element);
      contentElement = element;
      element.setAttribute('data-element-id', id);

      _setProperty(element, 'disabled', data['readOnly'] == true);
      _setProperty(element, 'name', data['fieldName'] as String? ?? '');
      element.tabIndex = 0;
      final datetimeFormat = data['datetimeFormat'];
      final datetimeType = data['datetimeType'] as String?;
      final timeStep = data['timeStep'];
      final hasDateOrTime =
          datetimeType != null && datetimeType.isNotEmpty && enableScripting;
      if (datetimeFormat is String && datetimeFormat.isNotEmpty) {
        element.title = datetimeFormat;
      }

      _setRequired(element, data['required'] == true);

      if (maxLen != 0) {
        _setProperty(element, 'maxLength', maxLen);
      }

      _addListener(element, 'input', (event) {
        final value = _valueOf(element);
        storage.setValue(id, {'value': value});
        setPropertyOnSiblings(element, 'value', value, 'value');
        elementData.formattedValue = null;
      });

      _addListener(element, 'resetform', (event) {
        final defaultValue = data['defaultFieldValue'] ?? '';
        elementData.userValue = defaultValue;
        _setValueOf(element, defaultValue);
        elementData.formattedValue = null;
      });

      void Function(web.Event event)? blurListener = (event) {
        final formattedValue = elementData.formattedValue;
        if (formattedValue != null) {
          _setValueOf(element, formattedValue);
        }
        // Reset the cursor position to the start of the field (issue 12359).
        element.scrollLeft = 0;
      };

      if (enableScripting && hasJSActions) {
        _addListener(element, 'focus', (event) {
          if (elementData.focused) {
            return;
          }
          final target = element;
          if (hasDateOrTime) {
            _setProperty(target, 'type', datetimeType);
            if (jsTruthy(timeStep)) {
              _setProperty(target, 'step', jsToString(timeStep));
            }
          }

          final userValue = elementData.userValue;
          if (jsTruthy(userValue)) {
            final value = userValue;
            if (hasDateOrTime) {
              final time = jsToNumber(value);
              if (time.isFinite) {
                if (datetimeType == 'time') {
                  final date =
                      DateTime.fromMillisecondsSinceEpoch(time.toInt());
                  final parts = [date.hour, date.minute, date.second];
                  _setValueOf(
                    target,
                    parts.map((v) => '$v'.padLeft(2, '0')).join(':'),
                  );
                } else {
                  _setValueOf(
                    target,
                    DateTime.fromMillisecondsSinceEpoch(
                      (time - _timezoneOffset).toInt(),
                      isUtc: true,
                    )
                        .toIso8601String()
                        .split(datetimeType == 'date' ? 'T' : '.')
                        .first,
                  );
                }
              }
            } else {
              _setValueOf(target, value);
            }
          }
          elementData.lastCommittedValue = _valueOf(target);
          elementData.commitKey = 1;
          if (_actions?['Focus'] == null) {
            elementData.focused = true;
          }
        });

        _addListener(element, 'updatefromsandbox', (event) {
          final jsEvent = AnnotationSandboxEvent.fromEvent(event);
          showElementAndHideCanvas(jsEvent.target);
          final actions = <String, AnnotationSandboxAction>{
            'value': (event) {
              elementData.userValue = event.detail['value'] ?? '';
              if (!hasDateOrTime) {
                storage.setValue(id, {
                  'value': jsToString(elementData.userValue),
                });
              }
              _setValueOf(event.target, elementData.userValue);
            },
            'formattedValue': (event) {
              final formattedValue = event.detail['formattedValue'];
              final formatted =
                  formattedValue == null ? null : jsToString(formattedValue);
              elementData.formattedValue = formatted;
              if (formatted != null &&
                  !identical(event.target, web.document.activeElement)) {
                // Input hasn't the focus so display formatted string
                _setValueOf(event.target, formatted);
              }
              final data = <String, Object?>{
                'formattedValue': formattedValue,
              };
              if (hasDateOrTime) {
                // If the field is a date or time, we store the formatted value
                // in the `value` property, so that it can be used by the
                // `Keystroke` action.
                data['value'] = formattedValue;
              }
              storage.setValue(id, data);
            },
            'selRange': (event) {
              final selRange = event.detail['selRange'];
              if (selRange is List && selRange.length >= 2) {
                (event.target as JSObject).callMethodVarArgs<JSAny?>(
                  'setSelectionRange'.toJS,
                  [for (final v in selRange) (v as num).toJS],
                );
              }
            },
            'charLimit': (event) {
              final charLimit =
                  (event.detail['charLimit'] as num? ?? 0).toInt();
              final target = event.target;
              if (charLimit == 0) {
                target.removeAttribute('maxLength');
                return;
              }

              target.setAttribute('maxLength', '$charLimit');
              final userValue = elementData.userValue;
              if (!jsTruthy(userValue)) {
                return;
              }
              var value = jsToString(userValue);
              if (value.length <= charLimit) {
                return;
              }
              value = value.substring(0, charLimit);
              elementData.userValue = value;
              _setValueOf(target, value);
              storage.setValue(id, {'value': value});

              _dispatchInSandbox({
                'id': id,
                'name': 'Keystroke',
                'value': value,
                'willCommit': true,
                'commitKey': 1,
                'selStart': _selectionStart(target),
                'selEnd': _selectionEnd(target),
              });
            },
          };
          _dispatchEventFromSandbox(actions, jsEvent);
        });

        // Even if the field hasn't any actions
        // leaving it can still trigger some actions with Calculate
        _addListener(element, 'keydown', (event) {
          final keyEvent = event as web.KeyboardEvent;
          elementData.commitKey = 1;
          // If the key is one of Escape, Enter then the data are committed.
          // If we've a Tab then data will be committed on blur.
          var commitKey = -1;
          if (keyEvent.key == 'Escape') {
            commitKey = 0;
          } else if (keyEvent.key == 'Enter' && data['multiLine'] != true) {
            // When we've a multiline field, "Enter" key is a key as the other
            // hence we don't commit the data (Acrobat behaves the same way)
            // (see issue #15627).
            commitKey = 2;
          } else if (keyEvent.key == 'Tab') {
            elementData.commitKey = 3;
          }
          if (commitKey == -1) {
            return;
          }
          final value = _valueOf(element);
          if (elementData.lastCommittedValue == value) {
            return;
          }
          elementData.lastCommittedValue = value;
          // Save the entered value
          elementData.userValue = value;
          _dispatchInSandbox({
            'id': id,
            'name': 'Keystroke',
            'value': value,
            'willCommit': true,
            'commitKey': commitKey,
            'selStart': _selectionStart(element),
            'selEnd': _selectionEnd(element),
          });
        });
        final blurListener0 = blurListener;
        blurListener = null;
        _addListener(element, 'blur', (event) {
          if (!elementData.focused ||
              (event as web.FocusEvent).relatedTarget == null) {
            return;
          }
          if (_actions?['Blur'] == null) {
            elementData.focused = false;
          }
          final target = element;
          Object value = _valueOf(target);
          if (hasDateOrTime) {
            final text = value as String;
            if (text.isNotEmpty && datetimeType == 'time') {
              final parts = [
                for (final v in text.split(':')) int.tryParse(v) ?? 0,
              ];
              value = DateTime(
                2000,
                1,
                1,
                parts[0],
                parts.length > 1 ? parts[1] : 0,
                parts.length > 2 ? parts[2] : 0,
              ).millisecondsSinceEpoch;
              _setProperty(target, 'step', '');
            } else {
              // Unfortunately, when the date is "2025-09-23", the parser
              // converts it to UTC time which may lead to the date being off by
              // one day depending on the timezone. To workaround this, we
              // append "T00:00" to the date so that it's parsed as local
              // time (bug 1989874).
              final dateText = text.contains('T') ? text : '${text}T00:00';
              value = DateTime.tryParse(dateText)?.millisecondsSinceEpoch ??
                  double.nan;
            }
            _setProperty(target, 'type', 'text');
          }
          elementData.userValue = value;
          if (elementData.lastCommittedValue != value) {
            _dispatchInSandbox({
              'id': id,
              'name': 'Keystroke',
              'value': value,
              'willCommit': true,
              'commitKey': elementData.commitKey,
              'selStart': _selectionStart(target),
              'selEnd': _selectionEnd(target),
            });
          }
          blurListener0(event);
        });

        if (_actions?['Keystroke'] != null) {
          _addListener(element, 'beforeinput', (event) {
            final inputEvent = event as web.InputEvent;
            elementData.lastCommittedValue = null;
            final change = inputEvent.data;
            final value = _valueOf(element);
            final selectionStart = _selectionStart(element) ?? 0;
            final selectionEnd = _selectionEnd(element) ?? 0;

            var selStart = selectionStart, selEnd = selectionEnd;

            switch (inputEvent.inputType) {
              // https://rawgit.com/w3c/input-events/v1/index.html#interface-InputEvent-Attributes
              case 'deleteWordBackward':
                final match = RegExp(r'\w*[^\w]*$')
                    .firstMatch(value.substring(0, selectionStart));
                if (match != null) {
                  selStart -= match[0]!.length;
                }
              case 'deleteWordForward':
                final match = RegExp(r'^[^\w]*\w*')
                    .firstMatch(value.substring(selectionStart));
                if (match != null) {
                  selEnd += match[0]!.length;
                }
              case 'deleteContentBackward':
                if (selectionStart == selectionEnd) {
                  selStart -= 1;
                }
              case 'deleteContentForward':
                if (selectionStart == selectionEnd) {
                  selEnd += 1;
                }
            }

            // We handle the event ourselves.
            event.preventDefault();
            _dispatchInSandbox({
              'id': id,
              'name': 'Keystroke',
              'value': value,
              'change': change ?? '',
              'willCommit': false,
              'selStart': selStart,
              'selEnd': selEnd,
            });
          });
        }

        _setEventListeners(
          element,
          elementData,
          const [
            ('focus', 'Focus'),
            ('blur', 'Blur'),
            ('mousedown', 'Mouse Down'),
            ('mouseenter', 'Mouse Enter'),
            ('mouseleave', 'Mouse Exit'),
            ('mouseup', 'Mouse Up'),
          ],
          (event) => _valueOf(element),
        );
      }

      if (blurListener != null) {
        _addListener(element, 'blur', blurListener);
      }

      if (data['comb'] == true) {
        final rect = _doubles(data['rect'])!;
        final fieldWidth = rect[2] - rect[0];
        final combWidth = fieldWidth / maxLen;

        element.classList.add('comb');
        element.style.letterSpacing =
            'calc(${_n(combWidth)}px * var(--total-scale-factor) - 1ch)';
      }
    } else {
      element = web.document.createElement('div') as web.HTMLDivElement;
      final fieldValue = data['fieldValue'];
      element.textContent = fieldValue == null ? '' : jsToString(fieldValue);
      element.style.verticalAlign = 'middle';
      element.style.display = 'table-cell';

      if (data['hasOwnCanvas'] == true) {
        element.hidden = true.toJS;
      }
    }

    _setTextStyle(element);
    _setBackgroundColor(element);
    _setDefaultPropertiesFromJS(element);

    container.append(element);
    return container;
  }
}

class SignatureWidgetAnnotationElement extends WidgetAnnotationElement {
  SignatureWidgetAnnotationElement(AnnotationElementParameters parameters)
      : super(
          parameters,
          isRenderable: parameters.data['hasOwnCanvas'] == true,
        );
}

class CheckboxWidgetAnnotationElement extends WidgetAnnotationElement {
  CheckboxWidgetAnnotationElement(AnnotationElementParameters parameters)
      : super(parameters, isRenderable: parameters.renderForms);

  @override
  web.HTMLElement render() {
    final storage = annotationStorage;
    final data = this.data;
    final id = data['id'] as String;
    Object? value = (storage.getValue(id, <String, Object?>{
      'value': data['exportValue'] == data['fieldValue'],
    }) as Map)['value'];
    if (value is String) {
      // The value has been changed through js and set in annotationStorage.
      value = value != 'Off';
      storage.setValue(id, {'value': value});
    }

    container.classList
      ..add('buttonWidgetAnnotation')
      ..add('checkBox');

    final element = web.document.createElement('input') as web.HTMLInputElement;
    _getElementsByNameSet.add(element);
    element.setAttribute('data-element-id', id);

    element.disabled = data['readOnly'] == true;
    _setRequired(element, data['required'] == true);
    element.type = 'checkbox';
    element.name = data['fieldName'] as String? ?? '';
    if (jsTruthy(value)) {
      element.setAttribute('checked', 'true');
    }
    element.setAttribute('exportValue', jsToString(data['exportValue']));
    element.tabIndex = 0;

    _addListener(element, 'change', (event) {
      final name = element.name, checked = element.checked;
      for (final checkbox in _getElementsByName(name, /* skipId = */ id)) {
        final curChecked =
            checked && checkbox.exportValue == data['exportValue'];
        final domElement = checkbox.domElement;
        if (domElement != null) {
          _setProperty(domElement, 'checked', curChecked);
        }
        final checkboxId = checkbox.id;
        if (checkboxId != null) {
          storage.setValue(checkboxId, {'value': curChecked});
        }
      }
      storage.setValue(id, {'value': checked});
    });

    _addListener(element, 'resetform', (event) {
      final defaultFieldValue = data['defaultFieldValue'];
      final defaultValue =
          jsTruthy(defaultFieldValue) ? defaultFieldValue : 'Off';
      element.checked = defaultValue == data['exportValue'];
    });

    if (enableScripting && hasJSActions) {
      _addListener(element, 'updatefromsandbox', (event) {
        final actions = <String, AnnotationSandboxAction>{
          'value': (event) {
            final checked = event.detail['value'] != 'Off';
            _setProperty(event.target, 'checked', checked);
            storage.setValue(id, {'value': checked});
          },
        };
        _dispatchEventFromSandbox(
          actions,
          AnnotationSandboxEvent.fromEvent(event),
        );
      });

      _setEventListeners(
        element,
        null,
        const [
          ('change', 'Validate'),
          ('change', 'Action'),
          ('focus', 'Focus'),
          ('blur', 'Blur'),
          ('mousedown', 'Mouse Down'),
          ('mouseenter', 'Mouse Enter'),
          ('mouseleave', 'Mouse Exit'),
          ('mouseup', 'Mouse Up'),
        ],
        (event) => element.checked,
      );
    }

    _setBackgroundColor(element);
    _setDefaultPropertiesFromJS(element);

    container.append(element);
    return container;
  }
}

class RadioButtonWidgetAnnotationElement extends WidgetAnnotationElement {
  RadioButtonWidgetAnnotationElement(AnnotationElementParameters parameters)
      : super(parameters, isRenderable: parameters.renderForms);

  @override
  web.HTMLElement render() {
    container.classList
      ..add('buttonWidgetAnnotation')
      ..add('radioButton');
    final storage = annotationStorage;
    final data = this.data;
    final id = data['id'] as String;
    Object? value = (storage.getValue(id, <String, Object?>{
      'value': data['fieldValue'] == data['buttonValue'],
    }) as Map)['value'];
    if (value is String) {
      // The value has been changed through js and set in annotationStorage.
      value = value != data['buttonValue'];
      storage.setValue(id, {'value': value});
    }

    if (jsTruthy(value)) {
      // It's possible that multiple radio buttons are checked.
      // So if this one is checked we just reset the other ones.
      // (see bug 1864136). Then when the other ones will be rendered they will
      // unchecked (because of their value in the storage).
      // Consequently, the first checked radio button will be the only checked
      // one.
      for (final radio in _getElementsByName(
        data['fieldName'] as String?,
        /* skipId = */ id,
      )) {
        final radioId = radio.id;
        if (radioId != null) {
          storage.setValue(radioId, {'value': false});
        }
      }
    }

    final element = web.document.createElement('input') as web.HTMLInputElement;
    _getElementsByNameSet.add(element);
    element.setAttribute('data-element-id', id);

    element.disabled = data['readOnly'] == true;
    _setRequired(element, data['required'] == true);
    element.type = 'radio';
    element.name = data['fieldName'] as String? ?? '';
    if (jsTruthy(value)) {
      element.setAttribute('checked', 'true');
    }
    element.tabIndex = 0;

    _addListener(element, 'change', (event) {
      final name = element.name, checked = element.checked;
      for (final radio in _getElementsByName(name, /* skipId = */ id)) {
        final radioId = radio.id;
        if (radioId != null) {
          storage.setValue(radioId, {'value': false});
        }
      }
      storage.setValue(id, {'value': checked});
    });

    _addListener(element, 'resetform', (event) {
      final defaultValue = data['defaultFieldValue'];
      element.checked =
          defaultValue != null && defaultValue == data['buttonValue'];
    });

    if (enableScripting && hasJSActions) {
      final pdfButtonValue = data['buttonValue'];
      _addListener(element, 'updatefromsandbox', (event) {
        final actions = <String, AnnotationSandboxAction>{
          'value': (event) {
            final checked = pdfButtonValue == event.detail['value'];
            for (final radio in _getElementsByName(
              event.target.getAttribute('name'),
            )) {
              final curChecked = checked && radio.id == id;
              final domElement = radio.domElement;
              if (domElement != null) {
                _setProperty(domElement, 'checked', curChecked);
              }
              final radioId = radio.id;
              if (radioId != null) {
                storage.setValue(radioId, {'value': curChecked});
              }
            }
          },
        };
        _dispatchEventFromSandbox(
          actions,
          AnnotationSandboxEvent.fromEvent(event),
        );
      });

      _setEventListeners(
        element,
        null,
        const [
          ('change', 'Validate'),
          ('change', 'Action'),
          ('focus', 'Focus'),
          ('blur', 'Blur'),
          ('mousedown', 'Mouse Down'),
          ('mouseenter', 'Mouse Enter'),
          ('mouseleave', 'Mouse Exit'),
          ('mouseup', 'Mouse Up'),
        ],
        (event) => element.checked,
      );
    }

    _setBackgroundColor(element);
    _setDefaultPropertiesFromJS(element);

    container.append(element);
    return container;
  }
}

class PushButtonWidgetAnnotationElement extends LinkAnnotationElement {
  PushButtonWidgetAnnotationElement(AnnotationElementParameters parameters)
      : super(
          parameters,
          ignoreBorder: parameters.data['hasAppearance'] == true,
        );

  @override
  web.HTMLElement render() {
    // The rendering and functionality of a push button widget annotation is
    // equal to that of a link annotation, but may have more functionality, such
    // as performing actions on form fields (resetting, submitting, et cetera).
    final container = super.render();
    container.classList
      ..add('buttonWidgetAnnotation')
      ..add('pushButton');

    final linkElement = container.lastChild;
    if (enableScripting && hasJSActions && linkElement != null) {
      final link = linkElement as web.HTMLElement;
      _setDefaultPropertiesFromJS(link);

      _addListener(link, 'updatefromsandbox', (event) {
        _dispatchEventFromSandbox(
          const {},
          AnnotationSandboxEvent.fromEvent(event),
        );
      });
    }

    return container;
  }
}

class ChoiceWidgetAnnotationElement extends WidgetAnnotationElement {
  ChoiceWidgetAnnotationElement(AnnotationElementParameters parameters)
      : super(parameters, isRenderable: parameters.renderForms);

  @override
  web.HTMLElement render() {
    container.classList.add('choiceWidgetAnnotation');
    final storage = annotationStorage;
    final id = data['id'] as String;

    final storedData = storage.getValue(id, <String, Object?>{
      'value': data['fieldValue'],
    }) as Map;

    final selectElement =
        web.document.createElement('select') as web.HTMLSelectElement;
    _getElementsByNameSet.add(selectElement);
    selectElement.setAttribute('data-element-id', id);

    selectElement.disabled = data['readOnly'] == true;
    _setRequired(selectElement, data['required'] == true);
    selectElement.name = data['fieldName'] as String? ?? '';
    selectElement.tabIndex = 0;

    final options = [
      for (final option in data['options'] as List? ?? const []) option as Map,
    ];
    final combo = data['combo'] == true;
    var addAnEmptyEntry = combo && options.isNotEmpty;

    if (!combo) {
      // List boxes have a size and (optionally) multiple selection.
      selectElement.size = options.length;
      if (data['multiSelect'] == true) {
        selectElement.multiple = true;
      }
    }

    List<web.HTMLOptionElement> optionElements() => [
          for (var i = 0; i < selectElement.options.length; i++)
            selectElement.options.item(i)! as web.HTMLOptionElement,
        ];

    _addListener(selectElement, 'resetform', (event) {
      final defaultValue = data['defaultFieldValue'];
      for (final option in optionElements()) {
        option.selected = option.value == defaultValue;
      }
    });

    void fixDisplayValue(web.HTMLOptionElement option, String value) {
      final newValue = value.replaceAll(' ', ' ');
      option.textContent = newValue;
      if (newValue != value) {
        option.setAttribute('display-value', value);
      }
    }

    bool storedIncludes(Object? stored, String exportValue) => switch (stored) {
          final List<Object?> list => list.contains(exportValue),
          final String string => string.contains(exportValue),
          _ => false,
        };

    // Insert the options into the choice field.
    for (final option in options) {
      final optionElement =
          web.document.createElement('option') as web.HTMLOptionElement;
      fixDisplayValue(optionElement, jsToString(option['displayValue']));
      final exportValue = jsToString(option['exportValue']);
      optionElement.value = exportValue;
      if (storedIncludes(storedData['value'], exportValue)) {
        optionElement.setAttribute('selected', 'true');
        addAnEmptyEntry = false;
      }
      selectElement.append(optionElement);
    }

    void Function()? removeEmptyEntry;
    if (addAnEmptyEntry) {
      final noneOptionElement =
          web.document.createElement('option') as web.HTMLOptionElement;
      noneOptionElement.value = ' ';
      noneOptionElement.setAttribute('hidden', 'true');
      noneOptionElement.setAttribute('selected', 'true');
      selectElement.prepend(noneOptionElement);

      late final JSFunction listener;
      removeEmptyEntry = () {
        noneOptionElement.remove();
        selectElement.removeEventListener('input', listener);
        removeEmptyEntry = null;
      };
      listener = ((web.Event _) => removeEmptyEntry?.call()).toJS;
      selectElement.addEventListener('input', listener);
    }

    Object? getValue(bool isExport) {
      String property(web.HTMLOptionElement option) =>
          isExport ? option.value : option.textContent ?? '';
      if (!selectElement.multiple) {
        final selectedIndex = selectElement.options.selectedIndex;
        return selectedIndex == -1
            ? null
            : property(
                selectElement.options.item(selectedIndex)!
                    as web.HTMLOptionElement,
              );
      }
      return [
        for (final option in optionElements())
          if (option.selected) property(option),
      ];
    }

    var selectedValues = getValue(/* isExport */ false);

    List<Map<String, Object?>> getItems(web.HTMLSelectElement select) => [
          for (var i = 0; i < select.options.length; i++)
            () {
              final option = select.options.item(i)! as web.HTMLOptionElement;
              final displayValue = option.getAttribute('display-value');
              return <String, Object?>{
                'displayValue': displayValue != null && displayValue.isNotEmpty
                    ? displayValue
                    : option.textContent,
                'exportValue': option.value,
              };
            }(),
        ];

    if (enableScripting && hasJSActions) {
      _addListener(selectElement, 'updatefromsandbox', (event) {
        final actions = <String, AnnotationSandboxAction>{
          'value': (event) {
            removeEmptyEntry?.call();
            final value = event.detail['value'];
            final values = <Object?>{
              if (value is List) ...value else value,
            };
            for (final option in optionElements()) {
              option.selected = values.contains(option.value);
            }
            storage.setValue(id, {
              'value': getValue(/* isExport */ true),
            });
            selectedValues = getValue(/* isExport */ false);
          },
          'multipleSelection': (event) {
            selectElement.multiple = true;
          },
          'remove': (event) {
            final options = selectElement.options;
            final index = (event.detail['remove'] as num).toInt();
            (options.item(index) as web.HTMLOptionElement?)?.selected = false;
            selectElement.remove(index);
            if (options.length > 0) {
              final i =
                  optionElements().indexWhere((option) => option.selected);
              if (i == -1) {
                (options.item(0)! as web.HTMLOptionElement).selected = true;
              }
            }
            storage.setValue(id, {
              'value': getValue(/* isExport */ true),
              'items': getItems(selectElement),
            });
            selectedValues = getValue(/* isExport */ false);
          },
          'clear': (event) {
            while (selectElement.length != 0) {
              selectElement.remove(0);
            }
            storage.setValue(id, {'value': null, 'items': <Object?>[]});
            selectedValues = getValue(/* isExport */ false);
          },
          'insert': (event) {
            final insert = event.detail['insert'] as Map;
            final index = (insert['index'] as num? ?? 0).toInt();
            final selectChild = selectElement.children.item(index);
            final optionElement =
                web.document.createElement('option') as web.HTMLOptionElement;
            fixDisplayValue(optionElement, jsToString(insert['displayValue']));
            optionElement.value = jsToString(insert['exportValue']);

            if (selectChild != null) {
              selectChild.before(optionElement);
            } else {
              selectElement.append(optionElement);
            }
            storage.setValue(id, {
              'value': getValue(/* isExport */ true),
              'items': getItems(selectElement),
            });
            selectedValues = getValue(/* isExport */ false);
          },
          'items': (event) {
            final items = event.detail['items'] as List? ?? const [];
            while (selectElement.length != 0) {
              selectElement.remove(0);
            }
            for (final item in items) {
              final itemMap = item as Map;
              final optionElement =
                  web.document.createElement('option') as web.HTMLOptionElement;
              fixDisplayValue(
                optionElement,
                jsToString(itemMap['displayValue']),
              );
              optionElement.value = jsToString(itemMap['exportValue']);
              selectElement.append(optionElement);
            }
            if (selectElement.options.length > 0) {
              (selectElement.options.item(0)! as web.HTMLOptionElement)
                  .selected = true;
            }
            storage.setValue(id, {
              'value': getValue(/* isExport */ true),
              'items': getItems(selectElement),
            });
            selectedValues = getValue(/* isExport */ false);
          },
          'indices': (event) {
            final indices = <int>{
              for (final index in event.detail['indices'] as List? ?? const [])
                (index as num).toInt(),
            };
            for (final option in optionElements()) {
              option.selected = indices.contains(option.index);
            }
            storage.setValue(id, {
              'value': getValue(/* isExport */ true),
            });
            selectedValues = getValue(/* isExport */ false);
          },
          'editable': (event) {
            _setProperty(
              event.target,
              'disabled',
              !jsTruthy(event.detail['editable']),
            );
          },
        };
        _dispatchEventFromSandbox(
          actions,
          AnnotationSandboxEvent.fromEvent(event),
        );
      });

      _addListener(selectElement, 'input', (event) {
        final exportValue = getValue(/* isExport */ true);
        final change = getValue(/* isExport */ false);
        storage.setValue(id, {'value': exportValue});

        event.preventDefault();

        _dispatchInSandbox({
          'id': id,
          'name': 'Keystroke',
          'value': selectedValues,
          'change': change,
          'changeEx': exportValue,
          'willCommit': false,
          'commitKey': 1,
          'keyDown': false,
        });
      });

      _setEventListeners(
        selectElement,
        null,
        const [
          ('focus', 'Focus'),
          ('blur', 'Blur'),
          ('mousedown', 'Mouse Down'),
          ('mouseenter', 'Mouse Enter'),
          ('mouseleave', 'Mouse Exit'),
          ('mouseup', 'Mouse Up'),
          ('input', 'Action'),
          ('input', 'Validate'),
        ],
        (event) => selectElement.value,
      );
    } else {
      _addListener(selectElement, 'input', (event) {
        storage.setValue(id, {'value': getValue(/* isExport */ true)});
      });
    }

    if (combo) {
      _setTextStyle(selectElement);
    } else {
      // Just use the default font size...
      // it's a bit hard to guess what is a good size.
    }
    _setBackgroundColor(selectElement);
    _setDefaultPropertiesFromJS(selectElement);

    container.append(selectElement);
    return container;
  }
}
