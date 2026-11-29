# Roteiro de Porte: pdf.js → em puro Dart para web usando pacote web (proibido dart:html)

> **Projeto:** pdfjs (Dart)  
> **Origem:** `referencia/pdf.js-master/src/` (Mozilla pdf.js)  
> **Destino:** `lib/src/`  
> **Data de Início:** 2026-04-23  

---

## 📋 Visão Geral

Porte completo da biblioteca **pdf.js** (Mozilla) para **Dart**, usando `dart:typed_data` para manipulação binária e exclusivamente o pacote `web` (com `dart:js_interop`) para interações DOM/navegador quando necessário. **O uso de `dart:html` é estritamente proibido** por estar depreciado. A estrutura de diretórios em Dart espelha a original JS.

---

## 🏗️ Estrutura de Diretórios

```
lib/src/
├── shared/            ← Utilitários compartilhados (util, math_clamp, etc.)
├── core/              ← Motor PDF (parser, primitives, streams, fonts, etc.)
│   ├── xfa/           ← Suporte XFA Forms
│   └── editor/        ← Editor de PDFs
├── display/           ← Camada de renderização (canvas, text_layer, etc.)
│   └── editor/        ← Editores visuais
└── scripting_api/     ← API de scripting JavaScript do PDF
```

---

## 📦 Fases do Porte — ✅ todas concluídas (2026-11-28)

| Fase | Escopo | Status |
|------|--------|--------|
| 1 | `shared/` (util, message_handler, scripting_utils, ...) | ✅ |
| 2 | Primitivas, streams, parser, xref | ✅ |
| 3 | Filtros (Flate, LZW, CCITT, JBIG2, JPEG, JPX, ...) | ✅ |
| 4 | Criptografia: hashes, RC4/AES, `CipherTransformFactory` (revisões 2–6) | ✅ |
| 5 | Fontes: `fonts.js` completo, Type1/CFF/TrueType, CMaps, métricas | ✅ |
| 6 | `evaluator`, `document`, `catalog`, `annotation`, `pattern`, `image`, `writer` | ✅ |
| 7 | Utilitários do core, PostScript (interpretador + compilador) | ✅ |
| 8 | XFA completo (FormCalc, objetos, template, layout, HTML, bind, integração) | ✅ |
| 9 | Display: API, worker real + fake worker, canvas, padrões, fontes, camadas de texto/anotações/XFA/desenho, editor de anotações completo | ✅ |
| 10 | Scripting API (18/18 arquivos; avaliador de scripts plugável) | ✅ |
| 11 | Pontos de entrada públicos (`pdfjs.dart`, `pdfjs_web.dart`, `pdf_worker.dart`) espelhando `src/pdf.js` | ✅ |
| 12 | Viewer completo em `example/` (app, viewer, page view, gerenciadores de comentário/assinatura/texto alternativo) | ✅ |

### Arquivos do upstream não portados (por design)

| Arquivo | Motivo |
|---------|--------|
| `display/node_stream.js`, `display/node_utils.js`, `display/stubs.js` | Específicos do Node.js |
| `web/firefoxcom.js`, `web/chromecom.js`, `web/firefox_print_service.js`, `web/*-geckoview.js` | Integrações específicas de Firefox, extensão do Chrome e GeckoView |
| `scripting_api` em sandbox QuickJS | Não há motor JavaScript em Dart: o modelo de objetos foi portado e a avaliação de scripts é plugável |

### Equivalentes em Dart de APIs do navegador

| Upstream | Dart |
|----------|------|
| `String.prototype.normalize` (NFC/NFD/NFKC/NFKD) | `shared/unicode_normalization.dart` (UAX #15), tabelas geradas por `tool/gen_unicode_normalization.py` a partir do `unicodedata` do Python (Unicode 17.0) e validadas contra 9.878 vetores (`test/assets/unicode/`) |
| `OffscreenCanvas.convertToBlob({type: "image/jpeg"})` (carimbos) | `core/jpeg_encoder.dart`: codificador JPEG baseline (JFIF, YCbCr 4:4:4, tabelas do Anexo K) |
| `RenderTask.onContinue` + `requestAnimationFrame` | `PDFContinuablePageRenderer.continueHook`, usado pelo viewer para priorizar páginas |
| qcms (Rust → WebAssembly) em `icc_colorspace.js` | `core/qcms/`: porte em Dart puro do gerenciamento de cor ICC (perfis v2/v4, matriz/TRC, `curv`/`para`, `mft1`/`mft2`/`mAB `, PCS XYZ/Lab, intents); igual ao qcms WASM a ±1 em ~1/20.000 amostras |
| `wasm_compiler.js` (PostScript → WebAssembly) | `core/postscript/wasm_compiler.dart`: gera o módulo em Dart e o instancia pela API `WebAssembly` no navegador; na VM usa `js_evaluator.dart` |
| `jbig2_ccittFax_wasm.js` + glue Emscripten | `core/jbig2_ccittfax_wasm.dart`: runtime Emscripten mínimo em Dart para o `jbig2.wasm` do PDFium; fallback para os decodificadores em Dart (que decodificam todos os arquivos de teste de forma idêntica) |
| `webgpu.js` | `display/webgpu.dart` + bindings `js_interop` próprios; malhas na GPU quando `enableWebGPU` e há adaptador |
| `web/debugger.mjs`, `canvas_dependency_tracker.js` (pdfBug) | `example/src/debugger.dart` (FontInspector, Stepper, Stats) e `display/canvas_dependency_tracker.dart` (`recordOperations`/`recordImages`) |

### Recursos de teste

Os PDFs, fontes padrão, CMaps e fontes de teste do upstream necessários aos
testes ficam em `test/assets/` (ver `test/assets/README.md` para origem e
licenças), de modo que todos os testes rodam na CI; a pasta é excluída do
pacote publicado (`.pubignore`).

### Arquitetura do worker

`getDocument` sempre usa o protocolo do worker (`WorkerTransport` ↔
`WorkerMessageHandler`). Com `GlobalWorkerOptions.workerSrc` apontando para um
script compilado de `runPdfWorker()` (`package:dart_pdfjs/pdf_worker.dart`), o
parsing roda em um Web Worker dedicado; sem ele, ou se o script falhar, o mesmo
protocolo roda na thread principal sobre um `LoopbackPort` ("fake worker"). As
mensagens atravessam o `postMessage` pelo codec de `shared/worker_codec.dart`,
que reconstrói `Ref`, `Name` e `Glyph` como tipos Dart, de modo que ambos os
modos entregam valores idênticos à camada de exibição.

## 🔧 Padrões de Conversão JS → Dart

### Execução segura dos testes

Use `./tool/run_tests.ps1` no lugar de executar `dart test` diretamente. O
script remove os artefatos `dart_test.kernel.*` de `%TEMP%` no bloco `finally`
e limpa o cache local `.dart_tool/test` antes de cada execução. O runner também
rastreia e encerra seus processos filhos (Chrome, compiladores e workers) no
`finally`, inclusive após timeout, para evitar processos órfãos em máquinas com
poucos recursos. O limite padrão é 15 minutos e pode ser ajustado definindo
`PDFJS_TEST_TIMEOUT_MINUTES` como um inteiro positivo.

```powershell
# Suíte Dart/VM
./tool/run_tests.ps1

# Teste que exige DOM/Chrome
./tool/run_tests.ps1 test/display/canvas_factory_test.dart -p chrome
```

| JavaScript | Dart |
|-----------|------|
| `class X { #private }` | `class X { dynamic _private; }` |
| `const obj = { a: 1 }` | `abstract class` com constantes estáticas |
| `Uint8Array` | `Uint8List` (de `dart:typed_data`) |
| `Float32Array` | `Float32List` |
| `ArrayBuffer` | `ByteBuffer` |
| `null ?? value` | `value ?? defaultValue` |
| `Symbol('X')` | Sentinela: `static final x = Object()` |
| `Object.create(null)` | `<String, dynamic>{}` |
| `Promise / async` | `Future / async` |
| `typeof x === 'undefined'` | `x == null` |
| `for...of` | `for (var x in iterable)` |
| `import/export` | `import/export` Dart |
| `throw new Error(msg)` | `throw Exception(msg)` ou classes custom |
| `console.warn` | `print('Warning: ...')` |
| `Math.min/max` | `import 'dart:math'; min()/max()` |
| `str.replaceAll(regex, fn)` | `str.replaceAllMapped(RegExp(...), fn)` |
| `crypto.randomUUID()` | Gerar com `Random.secure()` |
| `globalThis.pdfjsLib` | Não necessário — usar exports Dart |
| `PDFJSDev.test(...)` | Remover — constantes de build JS |
| `window / document / DOM` | **Pacote `web` e `dart:js_interop` (PROIBIDO usar `dart:html` depreciado)** |

---

## 📐 Regras do Porte

1. **Fidelidade funcional** — cada classe/função = mesmo comportamento.
2. **Tipagem forte** — tipos explícitos sempre que possível.
3. **Sem `dynamic` desnecessário** — preferir genéricos e tipos concretos.
4. **Documentação** — comentários do original preservados/traduzidos.
5. **Remover código JS-específico** — `PDFJSDev`, polyfills.
6. **Streams binários** — usar `Uint8List` e `ByteData`.
7. **Proibição de `dart:html`** — `dart:html` está oficialmente descontinuado/depreciado no Dart moderno. Toda integração web/navegador DEVE usar exclusivamente `package:web` e `dart:js_interop`.

---

## 📊 Estimativa de Escopo

| Módulo | Arquivos JS | Complexidade |
|--------|------------|-------------|
| shared/ | 8 | 🟡 Média |
| core/ (base) | ~85 | 🔴 Alta |
| core/xfa/ | 27 | 🔴 Alta (diferido) |
| display/ | ~35 | 🟡 Média |
| scripting_api/ | 18 | 🟡 Média (diferido) |
| **Total** | **~173** | - |

---

## 📈 Status Atual do Porte (2026-11-28)

- **Porte:** todos os módulos de `src/` (core, display, shared, scripting_api) e
  do viewer `web/` portados, exceto os listados acima como não aplicáveis.
- **Tamanho:** ~139 mil linhas Dart em `lib/` (234 arquivos) e ~32 mil em
  `example/` (78 arquivos); 182 arquivos de teste.
- **Testes Unitários:** **1.750 testes VM + 1.266 testes Chrome (3.016 no total), 100% passando** (os 4 testes de GPU são pulados quando o Chrome não tem adaptador WebGPU).
- **Análise Estática (`dart analyze --fatal-infos`):** **0 issues**.
