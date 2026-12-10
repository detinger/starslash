// Bundled by Scripts/fetch-preview-assets.sh into Resources/Preview/vendor/marp/marp.min.js and
// loaded by preview.js only for notes with `marp: true`. Exposes as window.StarSlashMarp:
// marp-core's converter; its browser helper (fitted headings, the custom elements WebKit needs);
// and the SVG polyfill (WebKit does not scale a slide's foreignObject), which preview.js applies
// itself after rendering and on resize instead of on every animation frame as marp-core would.
import { Marp } from '@marp-team/marp-core';
import { browser } from '@marp-team/marp-core/browser';
import { polyfills } from '@marp-team/marpit-svg-polyfill';

Object.defineProperty(window, 'StarSlashMarp', {
  value: Object.freeze({ Marp, browser, polyfills }),
  writable: false,
  configurable: false,
});
