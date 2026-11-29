# Viewer de exemplo

Este diretório é o destino do porte incremental de `referencia/pdf.js-master/web`.
O `main.dart` inicia o `PDFViewerApplication` portado (`src/app.dart` e
`src/viewer.dart`, de `web/app.js` e `web/viewer.js`) sobre o markup de
`web/viewer.html` (`index.html`): barra de ferramentas, menu secundário, painel
lateral (miniaturas/outline/anexos/camadas), busca, diálogos de senha,
propriedades e impressão. `?file=<url>` abre outro PDF; o padrão é o PDF de
demonstração de `referencia/`.

`index.html` e `viewer.css` são gerados a partir de `web/viewer.html` e
`web/viewer.css` (com os `@import` incorporados e os blocos do pré-processador
resolvidos para o build GENERIC); `images/` é uma cópia de `web/images/`.

Compile e sirva a raiz do repositório:

```powershell
dart compile js example/main.dart -o example/main.dart.js
dart compile js -O2 example/pdf.worker.dart -o example/pdf.worker.js
dart pub global activate dhttpd
dart pub global run dhttpd --path .
```

O `pdf.worker.js` executa o parsing e a geração das listas de operadores fora
da thread principal; sem ele, o viewer continua funcionando com o "fake worker".
As pastas `cmaps/`, `standard_fonts/`, `iccs/` e `wasm/` trazem os mesmos
recursos que o build do pdf.js coloca junto do viewer (CMaps embutidas, fontes
padrão, perfil CMYK e os decodificadores JBIG2/CCITT em WebAssembly), com as
licenças originais.
Qualquer servidor HTTP estático pode ser usado. Abra `/example/` no navegador;
servir a raiz mantém acessível o PDF de demonstração em `referencia/`.
