# Roadmap: atualização do porte para o pdf.js atual

> **Situação em:** 2026-11-29
> **Versão portada hoje:** dart_pdfjs 1.0.x = pdf.js `fe4873684` (2026-04-21)
> **Alvo proposto:** pdf.js **v6.5.438** (2026-10-31, última release estável)
> **Versão resultante:** dart_pdfjs **2.0.0** (a API do upstream mudou de forma incompatível)

---

## 1. Ponto de partida

A cópia de referência em `referencia/pdf.js-master` corresponde exatamente ao
commit [`fe48736846e2`](https://github.com/mozilla/pdf.js/commit/fe48736846e2043696738bd54435ebb5ab24ecff)
do `master` do pdf.js. É o merge do PR #21135, de 21/04/2026.

- `git describe`: `v5.6.205-220`, ou seja, 220 commits depois da 5.6.205,
  durante o desenvolvimento da 5.7. Como a cópia não tem `.git`, o build se
  rotula "5.7.0".
- A primeira release oficial que contém esse código é a **v5.7.284**
  (27/04/2026).
- **Como foi identificado:** o hash de cada arquivo versionado de `src/` e
  `web/` (313 arquivos) foi comparado com o histórico do pdf.js, e todos batem
  com esse commit. Os outros 113 arquivos locais são traduções em
  `web/locale/`, que não ficam no git.

Releases do pdf.js publicadas depois desse ponto:

| Versão | Data |
| --- | --- |
| v5.7.284 | 27/04/2026 |
| v6.1.200 | 27/06/2026 |
| v6.2.108 | 28/07/2026 |
| v6.3.289 | 29/08/2026 |
| v6.4.299 | 03/10/2026 |
| v6.5.438 | 31/10/2026 |

## 2. Tamanho do trabalho (`fe4873684..v6.5.438`)

São **1.032 commits** sem contar merges, em 409 arquivos. Cerca de 150 desses
commits são traduções e atualização de dependências, sem trabalho de porte.

| Área | Arquivos | Linhas + | Linhas − |
| --- | ---: | ---: | ---: |
| `src/core` (parser, avaliador, fontes, anotações) | 105 | 10.309 | 9.094 |
| `src/display` (canvas, API, editor) | 59 | 9.390 | 4.238 |
| `web` (viewer) | 107 | 7.745 | 3.036 |
| `src/scripting_api` | 15 | 1.692 | 1.586 |
| `external` (jbig2, quickjs…) | 27 | 1.253 | 522 |
| `src/shared` e outros | 15 | ~400 | ~350 |
| **Código de produção (total)** | **~330** | **~30.800** | **~18.800** |
| `test/unit` (testes) | 76 | 18.409 | 2.472 |

Arquivos com mais alterações:

| Arquivo | + | − |
| --- | ---: | ---: |
| `src/display/canvas.js` | 1.496 | 573 |
| `src/core/annotation.js` | 1.225 | 552 |
| `web/app_options.js` | 934 | 543 |
| `src/core/editor/pdf_editor.js` | 922 | 301 |
| `src/display/api.js` | 645 | 441 |
| `src/display/editor/highlight.js` | 288 | 733 |
| `src/scripting_api/field.js` | 493 | 355 |
| `src/core/evaluator.js` | 424 | 382 |
| `src/core/fonts.js` | 431 | 373 |
| `src/display/display_utils.js` | 50 | 698 |
| `src/display/annotation_layer.js` | 449 | 202 |
| `web/app.js` | 474 | 165 |
| `src/core/cff_parser.js` | 415 | 201 |
| `src/core/worker.js` | 335 | 256 |
| `src/core/document.js` | 415 | 157 |
| `src/core/catalog.js` | 338 | 209 |

Arquivos novos: `src/display/renderer_worker.js`,
`renderer_worker_proxy.js`, `offscreen_canvas_factory.js`,
`dom_canvas_factory.js`, `dom_filter_factory.js`, `dom_utils.js`,
`object_handler.js`, `page_viewport.js`, `editor/drawers/input_smoother.js`;
`src/core/char_code_map.js`, `data_builder.js`, `evaluator_utils.js`,
`jbig2_ccittFax.js`, `sasl_prep.js`, `sound.js`, `string_utils.js`,
`wasm_image.js`, `editor/pdf_images.js`, `editor/print_appearances.js`;
`src/shared/css_utils.js`, `internal_evt.js`;
`web/digital_signature_properties_manager.js`, `web/internal_evt.js`;
`external/quickjs/*` e `external/jbig2/jbig2_nowasm_fallback.js`.

Arquivos removidos: `src/core/jbig2.js`, `ccitt.js`, `arithmetic_decoder.js`,
`jbig2_ccittFax_wasm.js`, `src/scripting_api/proxy.js`.

Renomeados: `src/scripting_api/pdf_object.js` →
`src/display/worker_filter_factory.js`, `src/scripting_api/error.js` →
`src/pdf.renderer.js`.

## 3. Mudanças grandes no upstream

1. **Renderização no worker** (`[api-minor] Add a RendererWorker class` e
   `Enable worker rendering`, PR #21860, 06/10/2026). O desenho da página
   passa a acontecer num `RendererWorker` próprio, com `OffscreenCanvas`; a
   página só copia o `ImageBitmap` devolvido. Também trouxe:
   - quadros parciais (`RenderTask.onFrame`, `partialFrames`);
   - WebGPU no worker;
   - cache de listas de operadores.

   O ganho é de **responsividade** da thread principal; nenhum commit promete
   render mais rápido, e há custo extra de encaminhar objetos e transferir
   bitmaps. **Vem desligado por padrão** na v6.5.438 e no `master`:
   `GlobalWorkerOptions.rendererSrc` vazio na API, e `disableWorkerRendering`
   verdadeiro no viewer dos builds publicados ("Worker rendering is disabled by
   default in built targets"). Também volta para a thread principal com
   pdfBug, `pageColors` ou sem `OffscreenCanvas`. **Decidido: opcional, depois
   da 2.0.0** (veja a seção 5).
2. **JavaScript de PDF via QuickJS em WebAssembly**
   (`external/quickjs/quickjs-eval.wasm`). O pdf.js passa a executar os
   scripts de formulários. **Decidido: não será portado.** O dart_pdfjs não
   vai executar JavaScript de PDF (veja a seção 5).
3. **JBIG2/CCITT** (`[api-minor] Replace the CCITT and JBig2 fallback decoders
   with a JS version of the PDFium decoder`, 22/04/2026). Os decodificadores
   em JS foram apagados, e o upstream usa só o decodificador do PDFium (wasm,
   com um fallback gerado automaticamente). **Decidido: o dart_pdfjs mantém
   os seus decodificadores** (veja a seção 5).
4. **Mudanças incompatíveis na API** (por isso a 2.0.0):
   - remoção de `PDFDocumentProxy.prototype.destroy`;
   - remoção do `getDocument` sem objeto de parâmetros;
   - `getAttachments`, `getDestinations`, `getViewerPreferences`,
     `getOpenAction`, `getJSActions`, `getFieldObjects`, `markInfo` e os dados
     "Custom" de `documentInfo` passam a devolver `Map`; `getPermissions`
     passa a devolver `Set`;
   - `operationsFilter` passa a receber também a `operatorList`;
   - remoção de `PageViewport.convertToViewportRectangle`;
   - `getXfaPageViewport` vai para a classe `XfaLayer`;
   - a mensagem separada de "test" no carregamento do worker deixa de existir;
   - os navegadores mínimos suportados mudam, e polyfills são removidos.
5. **Imagens:**
   - o `ImageDecoder` volta a ser usado no Chrome (PR #20961, integrado em
     01/05/2026, publicado na **v6.0.227** em 30/05/2026; veja a seção 4.1);
   - JPEGs grandes são reduzidos durante a decodificação (bug 2063570);
   - o `ImageDecoder` é usado quando as dimensões do JPEG diferem do original
     (bug 2066163);
   - o `/Decode` sai do `JpegStream`/`JpegImage`;
   - novo `wasm_image.js`.
6. **Editor e anotações:** `annotation.js`, `pdf_editor.js`, os novos
   `pdf_images.js` e `print_appearances.js`, a reescrita do destaque
   (`highlight.js`), o `draw_layer.js` e o `input_smoother.js`.
7. **Viewer:** painel de propriedades de assinatura digital, `app_options.js`,
   `app.js` e CSS novos (`buttons.css`, `annotation_editor_layer_common.css`,
   `digital_signature_properties.css`).
8. **Reorganização de módulos:** o `display_utils.js` foi dividido em
   `dom_utils`, `page_viewport`, `dom_filter_factory` e outros. No core
   surgiram `char_code_map`, `string_utils`, `evaluator_utils`, `sasl_prep` e
   `sound`.

## 4. Plano em ondas

O plano segue o método do porte original: ondas com agentes em paralelo, cada
agente num conjunto de arquivos separado, com as especificações do upstream
levantadas antes de começar.

| Onda | Escopo | Porte | Entrega |
| --- | --- | --- | --- |
| 1 | **Core:** avaliador, fontes, CFF, catálogo, documento, worker, novos utilitários do core, imagens/JPEG e `ImageDecoder` no Chrome | Grande | pode sair como **1.1.0**, sem mudança incompatível |
| 2 | **Display:** `api.js` (com as quebras da 2.0), `canvas.js`, divisão do `display_utils`, camadas de anotação e desenho | Grande | 2.0.0-dev |
| 3 | **Editor e anotações:** `annotation.js`, `pdf_editor`, `pdf_images`, `print_appearances`, destaque | Média/grande | 2.0.0-dev |
| 4 | **Renderização no worker (opcional):** `RendererWorker`, `renderer_worker_proxy`, quadros parciais, WebGPU no worker | Grande (maior risco) | **depois da 2.0.0** (por exemplo 2.1.0) |
| 5 | **Viewer (`web/`):** opções, app, assinaturas digitais, CSS, traduções | Média | 2.0.0-dev |
| 6 | **Scripting:** só as mudanças do modelo de objetos em `scripting_api` que afetem a API pública ou os dados das anotações; sem QuickJS | Pequena | 2.0.0 |
| 7 | **Testes e validação:** porte dos testes novos (~18 mil linhas), benchmark e comparação de pixels e texto | Média | **2.0.0** |

Em linhas, o trabalho fica entre **um quarto e um terço do esforço do porte
original**: cerca de 31 mil linhas JS novas ou alteradas, mais ~18 mil linhas
de testes. Com o QuickJS e a remoção do JBIG2 fora do escopo (seção 5), o
total fica um pouco menor. As ondas 1 a 3, 5 e 6 seguem o mesmo padrão do
porte já feito e formam a 2.0.0. A onda 4, a única com arquitetura nova, saiu
do caminho crítico: a 2.0.0 fica fiel ao comportamento padrão do upstream sem
ela.

As partes da série do PR #21860 que mudam o código da thread principal entram
na onda 2, para a estrutura do código continuar alinhada com o upstream e a
onda 4 poder ser acrescentada depois sem refatoração:

- `ObjectHandler` extraído do `WorkerTransport` (`object_handler.js`);
- cache de `Path2D` na lista de operadores em vez de nos argumentos;
- divisão em `dom_canvas_factory.js` e `offscreen_canvas_factory.js`.

### 4.1 Ação imediata, antes das ondas: `ImageDecoder` no Chrome

Essa mudança do upstream é pequena e não exige portar o pdf.js 6. Pode sair
sozinha numa 1.0.2 ou 1.1.0.

**Histórico.** O pdf.js desligou o `ImageDecoder` em navegadores Chromium
(PR #19045, nov/2024) por causa de dois bugs do Chrome, e o religou depois
que ambos foram corrigidos:

| Bug do Chromium | Problema | Corrigido em |
| --- | --- | --- |
| [374807001](https://issues.chromium.org/issues/374807001) | Travamento (`NOTREACHED` em `ImageDecoderCore::Decode`) com imagens enormes, por exemplo um BMP de 24688×14400 no redimensionamento | **Chrome 132** (CLs 5949426 e 5955549; estável em 14/01/2025) |
| [378869810](https://issues.chromium.org/issues/378869810) | JPEG com perfil ICC de primárias e função de transferência próprias decodificado com cores erradas | **Chrome 133** (CL 6019844, commit `3e205daa0b8b`; estável em 04/02/2025) |

| pdf.js | Comportamento padrão no Chrome |
| --- | --- |
| v5.7.284 (27/04/2026) e a nossa referência `fe4873684` | Desligado (`!globalThis.chrome`) |
| v6.0.227 (30/05/2026) em diante (PR [#20961](https://github.com/mozilla/pdf.js/pull/20961)) | Ligado (`!isNodeJS`) |

**Onde está no dart_pdfjs.** O caminho nativo já existe:

- `JpegStream.getTransferableImage`, que usa `JpegImage.canUseImageDecoder`
  para excluir CMYK e `ColorTransform` 0 e neutraliza o bloco EXIF;
- `image_bitmap_web.dart`, que testa `ImageDecoder.isTypeSupported`,
  decodifica, devolve um `VideoFrame` e fecha o decoder.

O bloqueio está só no padrão, em `FeatureTest.defaultUseImageDecoder`
(`lib/src/display/display_utils.dart`), que repassa ao worker o valor
`isImageDecoderSupported` em `api.dart`. Para testar sem mudar a biblioteca,
passe a opção em `evaluatorOptions`; ela tem precedência sobre o padrão:

```dart
final document = await getDocument({
  'data': pdfBytes,
  'evaluatorOptions': {'isImageDecoderSupported': true},
}).promise;
```

**Alteração proposta.**

1. **Padrão:** ligar o `ImageDecoder` quando a API existe, exceto em Chromium
   com versão menor que 133 (lida do `userAgent`) ou cuja versão não se
   consegue identificar. Só detectar a API não protege do bug de cores: o
   navegador afetado aceita o JPEG e gera a imagem errada sem lançar exceção.
   Se o pacote declarar suporte mínimo ao Chrome 133, basta
   `defaultUseImageDecoder => isImageDecoderSupported`, igual ao upstream.
2. **Imagens grandes:** em `PDFImage.createImageData`
   (`lib/src/core/image.dart`), o primeiro caminho rápido chama `_getImage`
   mesmo quando `mustBeResized` é verdadeiro. Se a decodificação nativa
   funcionar, a imagem sai na resolução integral e o redimensionamento é
   pulado, porque o `decodeJpeg` não passa `desiredWidth`/`desiredHeight`.
   A referência `fe4873684` tem a mesma ordem; o upstream só resolveu isso
   depois, ao reduzir JPEGs na decodificação (bug 2063570, ago/2026). Antes de
   ligar o padrão, só tentar `_getImage` quando `!mustBeResized`.
3. **Manter os fallbacks:** CMYK, `ColorTransform`, `/Decode`, EXIF e falha
   da decodificação nativa (`getTransferableImage` devolve `null` e segue pelo
   decodificador Dart).

**Fora desta ação.** O redimensionamento via `ImageDecoder` de BMP
(`ImageResizer`) não existe no port: o `encodeBMP` e a flag
`canUseImageDecoder` estão lá, mas `_createImage` reduz em Dart. Ligar o
padrão libera só o JPEG; o BMP e a redução de JPEGs na decodificação entram
na onda 1.

**Como validar.**

- Rodar o benchmark nas duas configurações (`isImageDecoderSupported` falso e
  verdadeiro, nos dois lados), em execuções separadas. O
  `JpegStream._isImageDecoderSupported` é estático e vale para o worker
  inteiro.
- Comparar pixels com o upstream em JPEG comum, JPEG com perfil ICC, EXIF com
  orientação, CMYK e imagens grandes.
- Atenção: para comparar com o upstream com o `ImageDecoder` ligado, a
  referência precisa ser a v6.0.227 ou posterior, ou o upstream.html precisa
  forçar `isImageDecoderSupported: true`.

## 5. Decisões

### Tomadas (29/11/2026)

- **Execução de JavaScript: não.** O dart_pdfjs não executa JavaScript de
  PDF. O QuickJS (`external/quickjs/*`) e os `sandbox` do upstream ficam fora
  do porte. A onda 6 se limita ao modelo de objetos do `scripting_api` quando
  isso afetar a API pública ou os dados das anotações.
- **JBIG2/CCITT: manter.** Os decodificadores em Dart (JBIG2, CCITT e o
  decodificador aritmético) continuam no pacote, assim como o caminho do
  PDFium em wasm no navegador. A remoção feita no upstream (`jbig2.js`,
  `ccitt.js`, `arithmetic_decoder.js`, PR de 22/04/2026) não será seguida, e
  `external/jbig2/jbig2_nowasm_fallback.js` não será portado. Mudanças de
  comportamento do upstream nessa área (mensagens de erro, opções) devem ser
  avaliadas uma a uma.

- **Renderização no worker: opcional, depois da 2.0.0.** No upstream ela é
  opcional e vem desligada por padrão, e o ganho é de responsividade, não de
  velocidade. Fica para uma versão posterior (por exemplo 2.1.0), avaliada
  com medição de responsividade da thread principal.

### Pendentes

- **Alvo:** a tag estável v6.5.438 ou o `master`? Recomendação: **v6.5.438**.
  Só em novembro/2026 o `master` recebeu mais 166 commits (+10,7 mil / −7,2
  mil linhas em `src` e `web`).
- **1.1.0 antes:** publicar a onda 1 como 1.1.0 (ganho de desempenho em
  imagens, sem quebrar a API) antes de começar a 2.0.0?
- **`ImageDecoder` (seção 4.1):** corte de versão do Chromium (< 133 fica no
  fallback) ou exigir oficialmente Chrome 133+ e seguir o padrão do upstream?

## 6. Como validar cada onda

- **Testes:** `dart analyze --fatal-infos`, a suíte de VM e a suíte de Chrome
  do CI (veja o README), mais os testes novos do upstream portados na onda.
- **Desempenho:** `dart run tool/benchmark/run.dart` compara com o pdf.js da
  mesma versão (atualizar `referencia/pdf.js-master` e refazer
  `npx gulp generic`). Na 1.0.1, o dart_pdfjs levava 1,37× o tempo do pdf.js.
- **Fidelidade:** o texto extraído deve ser idêntico ao do upstream, e os
  pixels renderizados devem ser comparados com os do upstream. Na 1.0.1,
  TAMReview.pdf (1,1%) e freeculture.pdf (2,4%) já tinham pequenas diferenças
  na página 1, herdadas da 1.0.0.

## 7. Como refazer as medições

```shell
# Clone parcial (só histórico e árvores; os arquivos são baixados sob demanda)
git clone --filter=blob:none --no-checkout https://github.com/mozilla/pdf.js.git pdfjs-git
cd pdfjs-git

# Tamanho do diff
git log --oneline --no-merges fe4873684..v6.5.438 | wc -l
git diff --numstat fe4873684 v6.5.438 -- src web external test/unit

# Arquivos novos, removidos e renomeados
git diff --diff-filter=A --name-only fe4873684 v6.5.438 -- src web external
git diff --diff-filter=D --name-only fe4873684 v6.5.438 -- src web external
git diff -M --diff-filter=R --name-status fe4873684 v6.5.438 -- src web external

# Mudanças de API
git log --no-merges --format='%cs %s' fe4873684..v6.5.438 | grep -E "\[api-(major|minor)\]"
```
