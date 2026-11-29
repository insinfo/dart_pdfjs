@TestOn('browser')
library;

import 'package:dart_pdfjs/src/display/editor/drawers/outline.dart';
import 'package:dart_pdfjs/src/display/editor/editor_delegates.dart';
import 'package:dart_pdfjs/src/display/editor/editor_utils.dart';
import 'package:dart_pdfjs/src/display/editor/toolbar.dart';
import 'package:dart_pdfjs/src/display/editor/tools.dart';
import 'package:dart_pdfjs/src/shared/util.dart';
import 'package:test/test.dart';
import 'package:web/web.dart' as web;

web.KeyboardEvent key(
  String key, {
  bool ctrl = false,
  bool meta = false,
  bool shift = false,
  bool alt = false,
}) =>
    web.KeyboardEvent(
      'keydown',
      web.KeyboardEventInit(
        key: key,
        ctrlKey: ctrl,
        metaKey: meta,
        shiftKey: shift,
        altKey: alt,
        cancelable: true,
        bubbles: true,
      ),
    );

void main() {
  // Ported from test/unit/editor_spec.js.
  group('Command Manager', () {
    test('should check undo/redo', () {
      final manager = CommandManager(4);
      var x = 0;
      void add(int n) =>
          manager.add(cmd: () => x += n, undo: () => x -= n, mustExec: true);

      add(1);
      expect(x, 1);

      add(2);
      expect(x, 3);

      add(3);
      expect(x, 6);

      manager.undo();
      expect(x, 3);

      manager.undo();
      expect(x, 1);

      manager.undo();
      expect(x, 0);

      manager.undo();
      expect(x, 0);

      manager.redo();
      expect(x, 1);

      manager.redo();
      expect(x, 3);

      manager.redo();
      expect(x, 6);

      manager.redo();
      expect(x, 6);

      manager.undo();
      expect(x, 3);

      manager.redo();
      expect(x, 6);
    });

    test('should hit the limit of the manager', () {
      final manager = CommandManager(3);
      var x = 0;
      void add(int n) =>
          manager.add(cmd: () => x += n, undo: () => x -= n, mustExec: true);

      add(1); // 1
      add(2); // 3
      add(3); // 6
      add(4); // 10
      expect(x, 10);

      manager.undo();
      manager.undo();
      expect(x, 3);

      manager.undo();
      expect(x, 1);

      manager.undo();
      expect(x, 1);

      manager.redo();
      manager.redo();
      expect(x, 6);
      add(5);
      expect(x, 11);
    });

    test('overwrites commands of the same type and keeps the first undo', () {
      final manager = CommandManager();
      var value = 0;
      manager.add(
        cmd: () => value = 1,
        undo: () => value = 0,
        mustExec: true,
        type: 'color',
        overwriteIfSameType: true,
        keepUndo: true,
      );
      manager.add(
        cmd: () => value = 2,
        undo: () => value = 1,
        mustExec: true,
        type: 'color',
        overwriteIfSameType: true,
        keepUndo: true,
      );
      expect(value, 2);
      manager.undo();
      expect(value, 0);
      expect(manager.hasSomethingToUndo(), isFalse);
      expect(manager.hasSomethingToRedo(), isTrue);
    });

    test('commands without a type never overwrite each other', () {
      final manager = CommandManager();
      var x = 0;
      manager.add(
        cmd: () => x += 1,
        undo: () => x -= 1,
        mustExec: true,
        overwriteIfSameType: true,
      );
      manager.add(
        cmd: () => x += 1,
        undo: () => x -= 1,
        mustExec: true,
        overwriteIfSameType: true,
      );
      manager.undo();
      manager.undo();
      expect(x, 0);
    });

    test('runs post callbacks and locks additions while undoing', () {
      final manager = CommandManager();
      final log = <String>[];
      manager.add(
        cmd: () => log.add('cmd'),
        undo: () {
          log.add('undo');
          manager.add(cmd: () {}, undo: () {});
        },
        post: () => log.add('post'),
        mustExec: true,
      );
      manager.undo();
      manager.redo();
      expect(log, ['cmd', 'undo', 'post', 'cmd', 'post']);
      expect(manager.hasSomethingToRedo(), isFalse);
    });

    test('cleanType removes the trailing commands of a type', () {
      final manager = CommandManager();
      var x = 0;
      manager.add(cmd: () => x += 1, undo: () => x -= 1, mustExec: true);
      manager.add(
        cmd: () => x += 10,
        undo: () => x -= 10,
        mustExec: true,
        type: 'draw',
      );
      manager.add(
        cmd: () => x += 100,
        undo: () => x -= 100,
        mustExec: true,
        type: 'draw',
      );
      manager.cleanType('draw');
      expect(manager.hasSomethingToUndo(), isTrue);
      manager.undo();
      expect(x, 110);
      expect(manager.hasSomethingToUndo(), isFalse);

      manager.add(
        cmd: () {},
        undo: () {},
        type: 'draw',
      );
      manager.cleanType('draw');
      expect(manager.hasSomethingToUndo(), isFalse);
    });
  });

  group('KeyboardManager', () {
    test('matches non-mac shortcuts and serializes modifiers', () {
      final calls = <String>[];
      final manager = KeyboardManager<List<String>>(
        [
          KeyboardShortcut(['ctrl+z', 'mac+meta+z'], (s, _) => s.add('undo')),
          KeyboardShortcut(
            ['ctrl+shift+z', 'mac+meta+shift+z'],
            (s, _) => s.add('redo'),
          ),
          KeyboardShortcut(
            ['alt+Backspace'],
            (s, _) => s.add('alt-backspace'),
          ),
        ],
        isMac: false,
      );

      expect(manager.allKeys, {'z', 'Backspace'});
      expect(manager.callbacks.keys, contains('ctrl+z'));
      expect(manager.callbacks.keys, isNot(contains('meta+z')));

      final undo = key('z', ctrl: true);
      manager.exec(calls, undo);
      expect(calls, ['undo']);
      expect(undo.defaultPrevented, isTrue);

      manager.exec(calls, key('z', ctrl: true, shift: true));
      manager.exec(calls, key('z', meta: true));
      manager.exec(calls, key('Backspace', alt: true));
      manager.exec(calls, key('x', ctrl: true));
      expect(calls, ['undo', 'redo', 'alt-backspace']);
    });

    test('uses the mac+ shortcuts on mac', () {
      final calls = <String>[];
      final manager = KeyboardManager<List<String>>(
        [
          KeyboardShortcut(['ctrl+a', 'mac+meta+a'], (s, _) => s.add('all')),
        ],
        isMac: true,
      );
      expect(manager.callbacks.keys, ['meta+a']);
      manager.exec(calls, key('a', ctrl: true));
      expect(calls, isEmpty);
      manager.exec(calls, key('a', meta: true));
      expect(calls, ['all']);
    });

    test('honors checkers and bubbling', () {
      var allowed = false;
      var count = 0;
      final manager = KeyboardManager<Object>(
        [
          KeyboardShortcut(
            ['Enter'],
            (_, __) => count++,
            checker: (_, __) => allowed,
          ),
          KeyboardShortcut(['ctrl+s'], (_, __) => count += 10, bubbles: true),
        ],
        isMac: false,
      );
      final blocked = key('Enter');
      manager.exec(Object(), blocked);
      expect(count, 0);
      expect(blocked.defaultPrevented, isFalse);

      allowed = true;
      manager.exec(Object(), key('Enter'));
      expect(count, 1);

      final save = key('s', ctrl: true);
      manager.exec(Object(), save);
      expect(count, 11);
      expect(save.defaultPrevented, isFalse);
    });
  });

  group('ColorManager', () {
    test('converts colors and resolves system color names', () {
      final manager = ColorManager();
      expect(manager.convert('#ff0000'), [255, 0, 0]);
      expect(manager.convert('rgb(1, 2, 3)'), [1, 2, 3]);
      expect(manager.getHexCode('#123456'), '#123456');
      final canvasText = manager.getHexCode('CanvasText');
      expect(canvasText, matches(RegExp(r'^#[0-9a-f]{6}$')));
      expect(manager.colors.keys, ['CanvasText', 'Canvas']);
      expect(ColorManager.colorsMapping['Canvas'], [255, 255, 255]);
    });
  });

  group('IdManager', () {
    test('generates prefixed ids', () {
      final manager = IdManager();
      expect(manager.id, '${annotationEditorPrefix}0');
      expect(manager.id, '${annotationEditorPrefix}1');
      expect(manager.getNextId(), 2);
      manager.reset();
      expect(manager.id, '${annotationEditorPrefix}0');
    });
  });

  group('CurrentPointers', () {
    tearDown(() {
      CurrentPointers.clearPointerIds();
      CurrentPointers.clearPointerType();
      CurrentPointers.clearTimeStamp();
    });

    test('tracks the pointers', () {
      CurrentPointers.setPointer('touch', 3);
      CurrentPointers.setPointer('mouse', 4);
      expect(CurrentPointers.isSamePointerId(3), isTrue);
      expect(CurrentPointers.isSamePointerType('touch'), isTrue);
      expect(
        CurrentPointers.isInitializedAndDifferentPointerType('pen'),
        isTrue,
      );
      expect(CurrentPointers.isUsingMultiplePointers(), isFalse);
      CurrentPointers.initializeAndAddPointerId(5);
      expect(CurrentPointers.isUsingMultiplePointers(), isTrue);
      expect(CurrentPointers.isSamePointerIdOrRemove(5), isFalse);
      expect(CurrentPointers.isUsingMultiplePointers(), isFalse);
      CurrentPointers.setTimeStamp(12);
      expect(CurrentPointers.isSameTimeStamp(12), isTrue);
      CurrentPointers.clearPointerType();
      expect(
        CurrentPointers.isInitializedAndDifferentPointerType('pen'),
        isFalse,
      );
    });
  });

  group('ImageManager', () {
    test('caches canvas images and restores them after deletion', () async {
      final manager = ImageManager();
      final canvas = web.HTMLCanvasElement()
        ..width = 4
        ..height = 2;
      final data = manager.getFromCanvas('canvas1', canvas);
      expect(manager.isValidId(data.id), isTrue);
      expect(ImageManager().isValidId(data.id), isFalse);
      expect(identical(manager.getFromCanvas('canvas1', canvas), data), isTrue);
      expect(data.refCounter, 2);

      manager.deleteId(data.id);
      expect(data.bitmap, isNotNull);
      manager.deleteId(data.id);
      expect(data.bitmap, isNull);
      expect(data.blobPromise, isNotNull);

      final restored = await manager.getFromId(data.id);
      expect(restored, isNotNull);
      expect(restored!.bitmap, isNotNull);
      expect(await manager.getFromId('unknown'), isNull);
    });

    test('loads images from blobs and urls', () async {
      final manager = ImageManager();
      const svg =
          '<svg xmlns="http://www.w3.org/2000/svg" width="2" height="2"></svg>';
      final url = 'data:image/svg+xml,${Uri.encodeComponent(svg)}';
      final data = await manager.getFromUrl(url);
      expect(data, isNotNull);
      expect(data!.isSvg, isTrue);
      expect(manager.getSvgUrl(data.id), startsWith('data:image/svg+xml'));
      expect(await manager.getFromUrl(url), same(data));
      expect(data.refCounter, 2);

      expect(await manager.getFromUrl('data:image/png;base64,AAAA'), isNull);
      // A failed load is remembered.
      expect(await manager.getFromUrl('data:image/png;base64,AAAA'), isNull);
    });
  });

  group('EditorFeatureTest helpers', () {
    test('combines abort signals', () {
      final a = web.AbortController();
      final b = web.AbortController();
      final combined = combineSignals(a.signal, b.signal);
      expect(combined.aborted, isFalse);
      b.abort();
      expect(combined.aborted, isTrue);
    });

    test('addDomListener respects the signal', () {
      final div = web.document.createElement('div');
      final ac = web.AbortController();
      var count = 0;
      addDomListener(div, 'click', (_) => count++, signal: ac.signal);
      div.dispatchEvent(web.Event('click'));
      ac.abort();
      div.dispatchEvent(web.Event('click'));
      expect(count, 1);

      var once = 0;
      addDomListener(div, 'click', (_) => once++, once: true);
      div.dispatchEvent(web.Event('click'));
      div.dispatchEvent(web.Event('click'));
      expect(once, 1);
    });

    test('setLayerDimensions sets the size and the rotation', () {
      final div = web.document.createElement('div') as web.HTMLDivElement;
      setLayerDimensions(div, rotation: 90);
      expect(div.getAttribute('data-main-rotation'), '90');
      expect(div.style.width, isEmpty);
    });
  });

  group('SimpleEditorEventBus', () {
    test('runs internal listeners first and supports once/signal', () {
      final bus = SimpleEditorEventBus();
      final log = <String>[];
      bus.internalOn('evt', (_) => log.add('external'), external: true);
      bus.internalOn('evt', (_) => log.add('internal'));
      bus.internalOn('evt', (_) => log.add('once'), once: true);
      final ac = web.AbortController();
      bus.internalOn('evt', (_) => log.add('signal'), signal: ac.signal);
      bus.dispatch('evt');
      ac.abort();
      bus.dispatch('evt');
      expect(log, [
        'internal',
        'once',
        'signal',
        'external',
        'internal',
        'external',
      ]);
    });
  });

  group('FloatingToolbar', () {
    test('computes the position of the last selection box', () {
      const boxes = [
        SelectionBox(x: 0.1, y: 0.1, width: 0.2, height: 0.05),
        SelectionBox(x: 0.1, y: 0.2, width: 0.5, height: 0.05),
        SelectionBox(x: 0.4, y: 0.2, width: 0.1, height: 0.05),
      ];
      final ltr = FloatingToolbar.getLastPoint(boxes, true);
      expect(ltr[0], closeTo(0.4, 1e-9));
      expect(ltr[1], closeTo(0.25, 1e-9));
      final rtl = FloatingToolbar.getLastPoint(boxes, false);
      expect(rtl[0], closeTo(0.1, 1e-9));
      expect(rtl[1], closeTo(0.25, 1e-9));
    });
  });

  group('Outline', () {
    test('rescales, swaps and translates points', () {
      final src = [1.0, 2.0, 3.0, 4.0];
      expect(Outline.rescale(src, 1, 2, 2, 3), [3, 8, 7, 14]);
      expect(Outline.rescaleAndSwap(src, 1, 2, 2, 3), [5, 5, 9, 11]);
      expect(Outline.translate(src, 1, 1), [2, 3, 4, 5]);
      expect(Outline.svgRound(0.1236), 1236);
      expect(Outline.svgRound(0.5), 5000);
    });

    test('normalizes points for every rotation', () {
      expect(Outline.normalizePoint(10, 20, 100, 200, 0), [0.1, 0.1]);
      expect(Outline.normalizePoint(10, 20, 100, 200, 90), [0.8, 0.05]);
      expect(Outline.normalizePoint(10, 20, 100, 200, 180), [0.9, 0.9]);
      expect(Outline.normalizePoint(10, 20, 100, 200, 270), [0.2, 0.95]);
      expect(Outline.normalizePagePoint(0.25, 0.5, 90), [0.5, 0.25]);
      expect(Outline.normalizePagePoint(0.25, 0.5, 270), [0.5, 0.75]);
      expect(
        Outline.createBezierPoints(0, 0, 6, 6, 12, 0),
        [5, 5, 7, 5, 9, 3],
      );
    });
  });
}
