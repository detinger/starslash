// StarSlash live preview runtime. Loaded from starslash://asset under a strict CSP.
// The native side calls (via WKWebView.callAsyncJavaScript with arguments, never string-built JS):
//   StarSlashPreview.configure(config)  { userStyle: bool, mermaid: { theme, themeVariables } | null, zoom }
//   StarSlashPreview.setZoom(zoom)      the web view's page zoom changed (slides rescale)
//   StarSlashPreview.update(html)       replace the document body, keep the scroll position
//   StarSlashPreview.slides(markdown)   show a `marp: true` note as slides (marp-core, loaded once)
//   StarSlashPreview.slidesForExport(markdown)  lay the slides out at their own size, one under
//                                       the other, once images and fonts are in; resolves with
//                                       each slide's [x, y, width, height] (PDF export)
//   StarSlashPreview.translucentBackgrounds() / isolateBackground(i, 'black'|'white') /
//     useBackgrounds(urls)              backgrounds whose gradients WebKit's PDF would draw
//                                       opaque, drawn into images first (PDF export)
//   StarSlashPreview.slidesForHTML(markdown, themes, prefix)  the deck for one HTML page:
//                                       { slides, css, runtime, files, count } (HTML export)
//   StarSlashPreview.scrollToLine(n)    scroll to the block mapped from 1-based source line n
//   StarSlashPreview.topLine()          source line of the first visible block
//   StarSlashPreview.idle()             promise settled when pending diagram work is done
//   StarSlashPreview.diagnostics()      script errors and CSP violations (for tests)
(function () {
  'use strict';

  const MERMAID_SRC = 'starslash://asset/vendor/mermaid/mermaid.min.js';
  const MARP_SRC = 'starslash://asset/vendor/marp/marp.min.js';
  const PREVIEW_SCHEME = 'starslash';   // Branding.previewURLScheme: starslash://asset, starslash://doc
  const CACHE_LIMIT = 400;

  const state = {
    config: { userStyle: false, mermaid: null, zoom: 1 },
    generation: 0,
    mathCache: new Map(),
    mermaidCache: new Map(),
    mermaidLoad: null,      // Promise<mermaid|null>
    mermaidTheme: null,     // theme key mermaid was last initialised with
    marpLoad: null,         // Promise<StarSlashMarp|null>
    marp: null,             // the Marp converter, made once
    marpPolyfills: null,    // Promise<[function]>: what this WebKit needs to scale slides
    slides: null,           // { host, root } while slides are shown
    work: Promise.resolve(),
    diagramCounter: 0,
    errors: [],
    violations: [],
  };

  function record(list, item) {
    if (list.length < 100) list.push(item);
  }

  window.addEventListener('error', (e) => {
    // A notice, not a failure: marp-core's fitted elements resize within one frame.
    if (String(e.message).startsWith('ResizeObserver loop')) return;
    record(state.errors, String(e.message || e.error || 'error'));
  });
  window.addEventListener('unhandledrejection', (e) => {
    record(state.errors, 'unhandled rejection: ' + String(e.reason && e.reason.message || e.reason));
  });
  document.addEventListener('securitypolicyviolation', (e) => {
    record(state.violations, e.violatedDirective + ' ' + e.blockedURI);
  });

  function remember(cache, key, value) {
    if (cache.size >= CACHE_LIMIT) cache.clear();
    cache.set(key, value);
  }

  // Diagram colours for the default (Obsidianite-inspired) look. A user style's mermaid.json wins.
  const BODY_FONT = 'system-ui, -apple-system, sans-serif';
  // 'base' is the theme Mermaid lets fully customise; darkMode makes its derived colours dark.
  const OBSIDIANITE_MERMAID = Object.freeze({
    theme: 'base',
    themeVariables: {
      darkMode: true,
      fontFamily: BODY_FONT,
      background: '#0f0e16',
      mainBkg: '#181620',
      primaryColor: '#181620',
      primaryTextColor: '#bebebe',
      primaryBorderColor: '#0fb6d6',
      secondaryColor: '#221d2e',
      secondaryTextColor: '#bebebe',
      secondaryBorderColor: '#f4569d',
      tertiaryColor: '#0d0b12',
      tertiaryTextColor: '#bebebe',
      tertiaryBorderColor: '#7aa2f7',
      nodeBorder: '#0fb6d6',
      nodeTextColor: '#bebebe',
      lineColor: '#7aa2f7',
      textColor: '#bebebe',
      titleColor: '#cbdbe5',
      edgeLabelBackground: '#181620',
      clusterBkg: '#0d0b12',
      clusterBorder: '#f4569d',
      noteBkgColor: '#181620',
      noteTextColor: '#bebebe',
      noteBorderColor: '#f4569d',
      actorBkg: '#181620',
      actorBorder: '#0fb6d6',
      actorTextColor: '#bebebe',
      actorLineColor: '#7aa2f7',
      signalColor: '#bebebe',
      signalTextColor: '#bebebe',
      labelBoxBkgColor: '#181620',
      labelBoxBorderColor: '#f4569d',
      labelTextColor: '#bebebe',
      loopTextColor: '#bebebe',
      activationBkgColor: '#221d2e',
      activationBorderColor: '#0fb6d6',
      sequenceNumberColor: '#0f0e16',
      pie1: '#0fb6d6', pie2: '#f4569d', pie3: '#7aa2f7', pie4: '#bb9af7',
      pie5: '#17b978', pie6: '#ffc93c', pie7: '#45aaff', pie8: '#be2e5e',
      pieTitleTextColor: '#cbdbe5',
      pieSectionTextColor: '#0f0e16',
      pieLegendTextColor: '#bebebe',
      pieStrokeColor: '#0f0e16',
    },
  });

  function usesDefaultTheme() {
    return document.documentElement.classList.contains('theme-obsidianite');
  }

  // ---------- Math (KaTeX) ----------

  function renderMath(root) {
    if (typeof katex === 'undefined') return;
    for (const el of root.querySelectorAll('span.math')) {
      const display = el.classList.contains('display');
      const tex = el.textContent;
      const key = (display ? 'D' : 'I') + tex;
      let html = state.mathCache.get(key);
      if (html === undefined) {
        try {
          html = katex.renderToString(tex, {
            displayMode: display,
            throwOnError: false,
            strict: false,
            trust: false,
            output: 'htmlAndMathml',
          });
        } catch (err) {
          html = null;
          el.classList.add('math-error');
          el.title = String(err && err.message || err);
        }
        if (html !== null) remember(state.mathCache, key, html);
      }
      if (html) el.innerHTML = html;
    }
  }

  // ---------- Diagrams (Mermaid) ----------

  function loadMermaid() {
    if (state.mermaidLoad) return state.mermaidLoad;
    state.mermaidLoad = new Promise((resolve) => {
      if (typeof mermaid !== 'undefined') { resolve(mermaid); return; }
      const script = document.createElement('script');
      script.src = MERMAID_SRC;
      script.async = true;
      script.onload = () => resolve(typeof mermaid !== 'undefined' ? mermaid : null);
      script.onerror = () => { record(state.errors, 'failed to load mermaid'); resolve(null); };
      document.head.appendChild(script);
    });
    return state.mermaidLoad;
  }

  function mermaidSettings() {
    const custom = state.config.mermaid;
    const settings = {
      startOnLoad: false,
      securityLevel: 'strict',
      theme: 'default',
      fontFamily: 'system-ui, -apple-system, sans-serif',
    };
    if (!(custom && typeof custom === 'object') && usesDefaultTheme()) {
      settings.theme = OBSIDIANITE_MERMAID.theme;
      settings.themeVariables = Object.assign({}, OBSIDIANITE_MERMAID.themeVariables);
      settings.fontFamily = BODY_FONT;
    } else if (!(custom && typeof custom === 'object') && document.documentElement.classList.contains('theme-native')) {
      settings.theme = window.matchMedia('(prefers-color-scheme: dark)').matches ? 'dark' : 'default';
    }
    if (custom && typeof custom === 'object') {
      if (typeof custom.theme === 'string') settings.theme = custom.theme;
      if (custom.themeVariables && typeof custom.themeVariables === 'object') {
        settings.themeVariables = custom.themeVariables;
        if (typeof custom.themeVariables.fontFamily === 'string') {
          settings.fontFamily = custom.themeVariables.fontFamily;
        }
      }
    }
    return settings;
  }

  function themeKey() {
    return JSON.stringify(mermaidSettings());
  }

  function showDiagramError(el, source, message) {
    el.classList.add('mermaid-error');
    el.classList.remove('mermaid-stale');
    el.textContent = '';
    const box = document.createElement('div');
    box.className = 'starslash-diagram-error';
    const title = document.createElement('strong');
    title.textContent = 'Mermaid diagram error';
    const detail = document.createElement('pre');
    detail.textContent = message;
    const src = document.createElement('pre');
    src.className = 'starslash-diagram-source';
    src.textContent = source;
    box.append(title, detail, src);
    el.appendChild(box);
  }

  // Mermaid measures text while it draws. Drawing straight into the document made every
  // measurement lay out the whole document again (about 1.5 s per diagram in a 100 KB document).
  // This stage is invisible and has CSS containment (preview.css), so a measurement only lays out
  // the diagram being drawn. It must be inside <body>, where Mermaid's renderers look up the
  // diagram; update() replaces the body, so it is created again when missing.
  function mermaidStage() {
    let stage = document.getElementById('starslash-mermaid-stage');
    if (!stage) {
      stage = document.createElement('div');
      stage.id = 'starslash-mermaid-stage';
      stage.setAttribute('aria-hidden', 'true');
      document.body.appendChild(stage);
    }
    // Same width as the content, for diagram types that size themselves to their container.
    stage.style.width = Math.max(320, document.body.clientWidth) + 'px';
    return stage;
  }

  function showDiagram(el, svg) {
    el.innerHTML = svg;
    el.classList.remove('mermaid-stale');
    el.dataset.processed = 'true';
  }

  async function renderDiagram(m, el, source, generation) {
    const key = state.mermaidTheme + '\u0000' + source;
    const id = 'starslash-mermaid-' + (++state.diagramCounter);
    const stage = mermaidStage();
    try {
      await m.parse(source);
      const { svg } = await m.render(id, source, stage);
      remember(state.mermaidCache, key, svg);
      if (generation !== state.generation || !el.isConnected) return;
      showDiagram(el, svg);
    } catch (err) {
      if (generation !== state.generation || !el.isConnected) return;
      showDiagramError(el, source, String(err && err.message || err));
    } finally {
      // Mermaid's temporary elements ("d" + id) can be left behind on failure.
      stage.replaceChildren();
      for (const leftover of document.querySelectorAll('[id="d' + id + '"], [id="' + id + '"]')) {
        if (!leftover.closest('pre.mermaid')) leftover.remove();
      }
    }
  }

  // Applies cached SVGs synchronously; returns the diagrams that still need rendering.
  function placeDiagrams(root, previous) {
    const pending = [];
    const blocks = root.querySelectorAll('pre.mermaid');
    blocks.forEach((el, index) => {
      const source = el.textContent;
      el.dataset.source = source;
      const svg = state.mermaidTheme !== null
        ? state.mermaidCache.get(state.mermaidTheme + '\u0000' + source)
        : undefined;
      if (svg !== undefined) {
        showDiagram(el, svg);
        return;
      }
      // While an edited diagram re-renders, keep showing the previous drawing in its place.
      if (previous[index]) {
        el.innerHTML = previous[index];
        el.classList.add('mermaid-stale');
      }
      pending.push({ el, source });
    });
    return pending;
  }

  function renderDiagrams(pending, generation) {
    if (pending.length === 0) return;
    state.work = state.work.then(async () => {
      if (generation !== state.generation) return;
      const m = await loadMermaid();
      if (generation !== state.generation) return;
      if (!m) {
        for (const { el, source } of pending) showDiagramError(el, source, 'Mermaid is unavailable.');
        return;
      }
      const key = themeKey();
      if (state.mermaidTheme !== key) {
        m.initialize(mermaidSettings());
        state.mermaidTheme = key;
      }
      for (const { el, source } of pending) {
        if (generation !== state.generation) return;
        // A diagram repeated in the document, or drawn earlier in this loop, is drawn only once.
        const svg = state.mermaidCache.get(key + '\u0000' + source);
        if (svg !== undefined) {
          if (el.isConnected) showDiagram(el, svg);
          continue;
        }
        await renderDiagram(m, el, source, generation);
      }
    }).catch((err) => record(state.errors, String(err && err.message || err)));
  }

  // ---------- Slides (Marp) ----------

  function loadMarp() {
    if (state.marpLoad) return state.marpLoad;
    state.marpLoad = new Promise((resolve) => {
      const script = document.createElement('script');
      script.src = MARP_SRC;
      script.onload = () => resolve(window.StarSlashMarp || null);
      script.onerror = () => { record(state.errors, 'failed to load marp'); resolve(null); };
      document.head.appendChild(script);
    });
    return state.marpLoad;
  }

  // `script`: marp-core's browser runtime in the output, inline (for an exported page) or not.
  function newMarp(lib, script) {
    const marp = new lib.Marp({
      script,
      emoji: { shortcode: true, unicode: false },     // twemoji would load images from a CDN
      math: { lib: 'mathjax', katexFontPath: 'starslash://asset/vendor/katex/fonts/' },
    });
    // The workspace's own themes (.starslash/marp-themes), each named by `/* @theme name */`.
    for (const css of state.marpThemes || []) {
      try {
        marp.themeSet.add(css);
      } catch (err) {
        record(state.errors, 'marp theme: ' + String(err && err.message || err));
      }
    }
    return marp;
  }

  function marpConverter(lib) {
    // The page's CSP admits no inline script; the preview runs the runtime itself (prepareSlides).
    if (!state.marp) state.marp = newMarp(lib, false);
    return state.marp;
  }

  // Custom theme CSS from the app; the converter is made again only when it changes.
  function setMarpThemes(themes) {
    const list = Array.isArray(themes) ? themes.map(String) : [];
    const key = list.join('\u0000');
    if (key === (state.marpThemesKey || '')) return true;
    state.marpThemesKey = key;
    state.marpThemes = list;
    state.marp = null;
    return true;
  }

  // Theme CSS may @import web fonts (gaia, uncover, a Google Fonts URL); the CSP blocks them, so
  // leave them out rather than report a violation on every keystroke. The themes fall back to
  // installed fonts. The URL is matched whole, quoted or not: a Google Fonts URL holds `;`
  // (`wght@400;700`), and cutting there would leave its tail in front of the next rule.
  const REMOTE_IMPORT = /@import\s+(?:url\(\s*(?:"(?:https?:)?\/\/[^"]*"|'(?:https?:)?\/\/[^']*'|(?:https?:)?\/\/[^)'"\s]*)\s*\)|"(?:https?:)?\/\/[^"]*"|'(?:https?:)?\/\/[^']*')[^;]*;/gi;
  function withoutRemoteImports(css) {
    return css.replace(REMOTE_IMPORT, '');
  }

  // 1-based source line where each slide starts, from marpit's slide tokens.
  function slideLines(marp, markdown) {
    const lines = [];
    try {
      for (const token of marp.markdown.parse(markdown, {})) {
        if (token.type === 'marpit_slide_open') lines.push(token.map ? token.map[0] + 1 : (lines.length ? lines[lines.length - 1] : 1));
      }
    } catch (err) {
      record(state.errors, 'marp: ' + String(err && err.message || err));
    }
    return lines;
  }

  const SLIDE_PAGE_CSS = `
    :host { display: block; }
    div.marpit pre, div.marpit code { tab-size: 4; }
    div.marpit { display: block; padding: 18px; }
    div.marpit > svg[data-marpit-svg] {
      display: block; width: 100%; height: auto; margin-bottom: 18px;
      box-shadow: 0 1px 4px rgba(0, 0, 0, 0.35); border-radius: 2px;
    }
    .ss-slides-error { font: 13px -apple-system, sans-serif; color: #d66; white-space: pre-wrap; padding: 18px; }`;

  function leaveSlides() {
    if (!state.slides) return;
    state.slides = null;
    document.documentElement.classList.remove('ss-slides');
  }

  function slidesHost() {
    if (state.slides && state.slides.host.isConnected) return state.slides;
    leaveSlides();
    document.body.innerHTML = '';
    const host = document.createElement('div');
    host.id = 'starslash-slides';
    document.body.appendChild(host);
    // A shadow root keeps the deck's theme CSS and preview.css apart.
    state.slides = { host, root: host.attachShadow({ mode: 'open' }) };
    document.documentElement.classList.add('ss-slides');
    return state.slides;
  }

  // marp-core's browser helper defines the elements behind fitted headings and, in WebKit (no
  // customized built-ins), swaps <h1 is="marp-h1"> for them, once per call. It also starts a
  // loop that re-applies the SVG polyfill on every animation frame for as long as the page
  // lives, which would keep the CPU busy while a deck is merely shown: stop it at once, and
  // apply the polyfill here after each render and on resize.
  function prepareSlides(lib, root) {
    try {
      lib.browser(root).cleanup();
    } catch (err) {
      record(state.errors, 'marp browser: ' + String(err && err.message || err));
    }
    if (!state.marpPolyfills) {
      state.marpPolyfills = new Promise((resolve) => lib.polyfills().then(resolve)).catch(() => []);
    }
    return fitSlides();
  }

  // The polyfill needs the page zoom: WebKit leaves it out of a foreignObject's content.
  function fitSlides() {
    if (!state.slides || !state.marpPolyfills) return Promise.resolve();
    const { root } = state.slides;
    return state.marpPolyfills.then((fixes) => {
      for (const fix of fixes) fix({ target: root, zoom: state.config.zoom });
    });
  }

  function setZoom(zoom) {
    if (Number(zoom) > 0) state.config.zoom = Number(zoom);
    fitSlides();
    return true;
  }

  window.addEventListener('resize', () => { fitSlides(); });

  function showSlides(lib, markdown, extraCSS = '') {
    const marp = marpConverter(lib);
    const x = window.scrollX;
    const y = window.scrollY;
    const { root } = slidesHost();
    let rendered;
    try {
      rendered = marp.render(markdown, { htmlAsArray: true });
    } catch (err) {
      root.innerHTML = '';
      const style = document.createElement('style');
      style.textContent = SLIDE_PAGE_CSS;
      const message = document.createElement('div');
      message.className = 'ss-slides-error';
      message.textContent = 'Marp could not render this note: ' + String(err && err.message || err);
      root.append(style, message);
      return;
    }
    root.innerHTML = '<style>' + withoutRemoteImports(rendered.css) + SLIDE_PAGE_CSS + extraCSS + '</style>' +
      '<div class="marpit">' + rendered.html.join('') + '</div>';
    const lines = slideLines(marp, markdown);
    root.querySelectorAll('div.marpit > svg[data-marpit-svg]').forEach((svg, index) => {
      if (index < lines.length) svg.setAttribute('data-line', String(lines[index]));
      // height: auto does not follow the viewBox here; the deck's size directive sets it (16:9, 4:3…).
      const box = svg.viewBox && svg.viewBox.baseVal;
      if (box && box.width > 0 && box.height > 0) svg.style.aspectRatio = box.width + ' / ' + box.height;
    });
    window.scrollTo(x, y);
    return prepareSlides(lib, root);
  }

  // For export: each slide at its own size (1280×720 by default), no gaps, no shadows.
  const EXPORT_PAGE_CSS = `
    div.marpit { display: block; padding: 0; }
    div.marpit > svg[data-marpit-svg] { display: block; margin: 0; box-shadow: none; border-radius: 0; }`;

  function imagesOf(root) {
    const urls = new Set();
    for (const img of root.querySelectorAll('img')) if (img.src) urls.add(img.src);
    for (const el of root.querySelectorAll('[style*="url("]')) {
      const image = getComputedStyle(el).backgroundImage || '';
      for (const match of image.matchAll(/url\("?([^")]+)"?\)/g)) urls.add(match[1]);
    }
    return [...urls];
  }

  // A page that is not on screen fetches CSS background images only when it paints; load and
  // decode every image first so the PDF has them (loaded is not enough: a large background,
  // such as a cover picture, is still being decoded when the page is drawn, and is left out).
  function loadImages(urls) {
    return Promise.all(urls.map((url) => {
      const image = new Image();
      image.src = url;
      return image.decode().then(() => true, () => {
        record(state.errors, 'image not loaded: ' + url);
        return false;
      });
    }));
  }

  async function slidesForExport(markdown, themes) {
    ++state.generation;
    if (themes) setMarpThemes(themes);
    const lib = await loadMarp();
    if (!lib) throw new Error('The slide renderer could not be loaded.');
    state.config.zoom = 1;
    await showSlides(lib, String(markdown), EXPORT_PAGE_CSS);
    const { root } = state.slides;
    const failure = root.querySelector('.ss-slides-error');
    if (failure) throw new Error(failure.textContent);
    const svgs = Array.from(root.querySelectorAll('div.marpit > svg[data-marpit-svg]'));
    for (const svg of svgs) {
      const box = svg.viewBox && svg.viewBox.baseVal;
      if (box && box.width > 0) svg.style.width = box.width + 'px';
    }
    await loadImages(imagesOf(root));
    if (document.fonts && document.fonts.ready) await document.fonts.ready;
    await fitSlides();
    return svgs.map((svg) => {
      const rect = svg.getBoundingClientRect();
      return [rect.left + window.scrollX, rect.top + window.scrollY, rect.width, rect.height];
    });
  }

  // ---------- Export: backgrounds WebKit's PDF cannot draw ----------
  //
  // WebKit's PDF drops the transparency of CSS gradients: a translucent circle over a divider
  // slide's gradient comes out as an opaque white disc on black. Before the PDF is made, the app
  // draws each such background into an image, in a second page of the same deck:
  // `translucentBackgrounds` marks them and returns their rectangles, `isolateBackground` shows
  // one background alone over black or white (two snapshots give its colours and its
  // transparency); in the PDF's page `useBackgrounds` puts the images in their places.

  const FLATTEN = 'data-ss-flatten';

  // Computed colours are rgb()/rgba() (transparent is rgba(0, 0, 0, 0)), or color(… / a).
  function hasTranslucentGradient(image) {
    if (!image || !image.includes('gradient(')) return false;
    if (/\btransparent\b/.test(image)) return true;
    for (const match of image.matchAll(/rgba\([^)]*,\s*([\d.]+%?)\s*\)/g)) if (parseFloat(match[1]) < (match[1].endsWith('%') ? 100 : 1)) return true;
    for (const match of image.matchAll(/\/\s*([\d.]+%?)\s*\)/g)) if (parseFloat(match[1]) < (match[1].endsWith('%') ? 100 : 1)) return true;
    return false;
  }

  // Whether a transform keeps the element's box its bounding rectangle: none, or a move (marp-core
  // gives sections a translateZ for Safari).
  function keepsItsBox(transform) {
    if (!transform || transform === 'none') return true;
    const values = transform.slice(transform.indexOf('(') + 1).split(',').map(Number);
    const [a, b, c, d] = transform.startsWith('matrix3d') ? [values[0], values[1], values[4], values[5]] : values;
    return Math.abs(a - 1) < 1e-6 && Math.abs(b) < 1e-6 && Math.abs(c) < 1e-6 && Math.abs(d - 1) < 1e-6;
  }

  function translucentBackgrounds() {
    const { root } = state.slides;
    const found = [];
    for (const element of root.querySelectorAll('div.marpit *')) {
      const style = getComputedStyle(element);
      // A turned or scaled element's box is not its bounding rectangle; a text-clipped
      // background is the glyphs.
      if (!keepsItsBox(style.transform) || /text/.test(style.backgroundClip || style.webkitBackgroundClip || '')) continue;
      if (!hasTranslucentGradient(style.backgroundImage)) continue;
      const rect = element.getBoundingClientRect();
      if (rect.width < 1 || rect.height < 1) continue;
      element.setAttribute(FLATTEN, String(found.length));
      found.push([rect.left + window.scrollX, rect.top + window.scrollY, rect.width, rect.height]);
    }
    return found;
  }

  // Only background `index` is drawn (not its text, children, borders' neighbours or shadow),
  // over `color`; nothing around it fades or filters it, since the image is drawn in its place.
  function isolateBackground(index, color) {
    const { root } = state.slides;
    let style = root.getElementById('ss-isolate');
    if (!style) {
      style = document.createElement('style');
      style.id = 'ss-isolate';
      root.appendChild(style);
    }
    const target = '[' + FLATTEN + '="' + Number(index) + '"]';
    style.textContent = '* { visibility: hidden !important; opacity: 1 !important; filter: none !important; mix-blend-mode: normal !important; }'
      + target + ' { visibility: visible !important; color: transparent !important; text-shadow: none !important; box-shadow: none !important; outline: none !important; }'
      + target + '::before, ' + target + '::after, ' + target + '::marker { visibility: hidden !important; }';
    let page = document.getElementById('ss-isolate-page');
    if (!page) {
      page = document.createElement('style');
      page.id = 'ss-isolate-page';
      document.head.appendChild(page);
    }
    const background = color === 'white' ? '#ffffff' : '#000000';
    page.textContent = 'html, body { background: ' + background + ' !important; } body * { background: transparent !important; box-shadow: none !important; }';
  }

  // In the PDF's page (never isolated: hidden images lose their decoded pictures), background i
  // becomes urls[i] (an empty string leaves it), decoded before the pages are drawn.
  async function useBackgrounds(urls) {
    const { root } = state.slides;
    urls.forEach((url, index) => {
      const element = root.querySelector('[' + FLATTEN + '="' + index + '"]');
      if (url && element) element.style.setProperty('background', 'url("' + url + '") 0 0 / 100% 100% no-repeat border-box', 'important');
    });
    await loadImages(urls.filter(Boolean));
    // Decoding those can push others' decoded pictures out: decode every image again.
    await Promise.all(Array.from(root.querySelectorAll('img')).map((img) => img.decode().catch(() => {})));
    await loadImages(imagesOf(root));
  }

  // ---------- Slides as one HTML page ----------

  const CSS_URL = /url\(\s*(?:"([^"\\]*)"|'([^'\\]*)'|([^)'"\s\\]*))\s*\)/g;

  // Local files the deck refers to, each replaced by a placeholder (`prefix` + number + '.') the
  // app swaps for the file's contents; remote, data and in-page references are left alone.
  function fileCollector(prefix) {
    const files = [];
    const byURL = new Map();
    const placeholder = (raw) => {
      const value = String(raw).trim();
      if (!value || value.startsWith('#') || /^[a-z][a-z0-9+.-]*:/i.test(value) && !value.toLowerCase().startsWith(PREVIEW_SCHEME + ':')) return null;
      let url;
      try { url = new URL(value, document.baseURI); } catch (err) { return null; }
      if (url.protocol !== PREVIEW_SCHEME + ':') return null;
      url.hash = '';
      url.search = '';
      if (!byURL.has(url.href)) {
        const name = prefix + byURL.size + '.';
        byURL.set(url.href, name);
        files.push({ placeholder: name, url: url.href, original: value });
      }
      return byURL.get(url.href);
    };
    const inCSS = (css) => String(css).replace(CSS_URL, (match, double, single, bare) => {
      const name = placeholder(double ?? single ?? bare ?? '');
      return name ? 'url("' + name + '")' : match;
    });
    const inSrcset = (value) => String(value).split(',').map((candidate) => {
      const parts = candidate.match(/^(\s*)(\S+)([\s\S]*)$/);
      const name = parts && placeholder(parts[2]);
      return name ? parts[1] + name + parts[3] : candidate;
    }).join(',');
    return { files, placeholder, inCSS, inSrcset };
  }

  // The deck for "Export Slides as HTML…": marp-core's output for a browser page, its runtime
  // script taken out (the app writes it once, after the slides, admitted by hash), local files
  // as placeholders. Nothing is shown or loaded here: the markup is parsed into an inert template.
  async function slidesForHTML(markdown, themes, prefix) {
    if (themes) setMarpThemes(themes);
    const lib = await loadMarp();
    if (!lib) throw new Error('The slide renderer could not be loaded.');
    const marp = newMarp(lib, { source: 'inline' });
    const rendered = marp.render(String(markdown));
    const template = document.createElement('template');
    template.innerHTML = rendered.html;
    const scripts = Array.from(template.content.querySelectorAll('script'));
    const runtime = scripts.length ? scripts[scripts.length - 1].textContent : '';
    for (const script of scripts) script.remove();
    const svgs = template.content.querySelectorAll('div.marpit > svg[data-marpit-svg]');
    if (!svgs.length) throw new Error('The deck has no slides.');
    const collector = fileCollector(String(prefix));
    for (const el of template.content.querySelectorAll('img[src], source[src]')) {
      const name = collector.placeholder(el.getAttribute('src'));
      if (name) el.setAttribute('src', name);
    }
    for (const el of template.content.querySelectorAll('img[srcset], source[srcset]')) {
      el.setAttribute('srcset', collector.inSrcset(el.getAttribute('srcset')));
    }
    for (const el of template.content.querySelectorAll('[style]')) {
      const style = el.getAttribute('style');
      if (style.includes('url(')) el.setAttribute('style', collector.inCSS(style));
    }
    const css = collector.inCSS(withoutRemoteImports(rendered.css));
    return {
      slides: template.innerHTML,
      css,
      runtime,
      files: collector.files,
      count: svgs.length,
    };
  }

  function slides(markdown) {
    const generation = ++state.generation;
    const text = String(markdown);
    state.work = state.work.then(() => loadMarp()).then((lib) => {
      if (generation !== state.generation) return;
      if (!lib) {
        leaveSlides();
        document.body.textContent = 'The slide renderer could not be loaded.';
        return;
      }
      return showSlides(lib, text);
    }).catch((err) => record(state.errors, String(err && err.message || err)));
    return true;
  }

  // ---------- Content ----------

  function update(html) {
    const generation = ++state.generation;
    leaveSlides();
    const body = document.body;
    const x = window.scrollX;
    const y = window.scrollY;

    const previous = Array.from(body.querySelectorAll('pre.mermaid')).map((el) =>
      el.dataset.processed === 'true' || el.classList.contains('mermaid-stale') ? el.innerHTML : null);

    body.innerHTML = String(html);
    renderMath(body);
    const pending = placeDiagrams(body, previous);
    window.scrollTo(x, y);
    renderDiagrams(pending, generation);
    return true;
  }

  function configure(config) {
    state.config = {
      userStyle: !!(config && config.userStyle),
      mermaid: config && config.mermaid ? config.mermaid : null,
      zoom: config && Number(config.zoom) > 0 ? Number(config.zoom) : 1,
    };
    state.mermaidTheme = null;
    return true;
  }

  function rerenderDiagrams() {
    state.mermaidTheme = null;
    const generation = ++state.generation;
    const pending = [];
    for (const el of document.body.querySelectorAll('pre.mermaid')) {
      const source = el.dataset.source || el.textContent;
      el.classList.remove('mermaid-error');
      pending.push({ el, source });
    }
    renderDiagrams(pending, generation);
  }

  // Re-render diagrams if the page's theme class changes (e.g. a future light/dark switch).
  new MutationObserver(() => rerenderDiagrams())
    .observe(document.documentElement, { attributes: true, attributeFilter: ['class'] });

  // ---------- Scrolling ----------

  function lineBlocks() {
    const result = [];
    const scope = state.slides ? state.slides.root : document.body;
    for (const el of scope.querySelectorAll('[data-line]')) {
      const line = parseInt(el.getAttribute('data-line'), 10);
      if (Number.isFinite(line)) result.push({ el, line });
    }
    return result;
  }

  function pageTop(el) {
    return el.getBoundingClientRect().top + window.scrollY;
  }

  function scrollToLine(line) {
    const target = Number(line);
    if (!Number.isFinite(target)) return false;
    let before = null;
    let after = null;
    for (const block of lineBlocks()) {
      if (block.line <= target) {
        // Later elements on the same line are nested deeper (e.g. <li> inside <ul>).
        if (!before || block.line >= before.line) before = block;
      } else if (!after || block.line < after.line) {
        after = block;
      }
    }
    if (!before) { window.scrollTo(window.scrollX, 0); return true; }
    let y = pageTop(before.el);
    if (after && after.line > before.line) {
      const fraction = Math.min(1, (target - before.line) / (after.line - before.line));
      y += (pageTop(after.el) - y) * fraction;
    }
    window.scrollTo(window.scrollX, Math.max(0, y - 8));
    return true;
  }

  function topLine() {
    for (const block of lineBlocks()) {
      if (block.el.getBoundingClientRect().bottom > 1) return block.line;
    }
    return 1;
  }

  // In-page anchors scroll locally instead of navigating.
  document.addEventListener('click', (event) => {
    const link = event.target instanceof Element ? event.target.closest('a[href^="#"]') : null;
    if (!link) return;
    event.preventDefault();
    let id = link.getAttribute('href').slice(1);
    try { id = decodeURIComponent(id); } catch (_) { /* keep raw */ }
    const target = id ? document.getElementById(id) : null;
    if (target) target.scrollIntoView({ block: 'start' });
    else if (!id) window.scrollTo(window.scrollX, 0);
  });

  const api = Object.freeze({
    configure,
    update,
    slides,
    slidesForExport,
    translucentBackgrounds,
    isolateBackground,
    useBackgrounds,
    slidesForHTML,
    setMarpThemes,
    setZoom,
    scrollToLine,
    topLine,
    idle: () => state.work.then(() => true),
    diagnostics: () => ({ errors: state.errors.slice(), violations: state.violations.slice() }),
  });
  Object.defineProperty(window, 'StarSlashPreview', { value: api, writable: false, configurable: false });
})();
