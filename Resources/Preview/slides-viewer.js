// The viewer in a page made by File ▸ Export Slides as HTML… (SlideDeckHTML). Not loaded by the
// preview. Shows one slide at a time, fitted to the window by the slide's own SVG; keys (arrows,
// Page Up/Down — what presentation remotes send — Space, Home, End, F for full screen), swipe, and
// a small bar that appears while the pointer moves. The slide number is the address's #fragment.
(function () {
  'use strict';
  const slides = Array.from(document.querySelectorAll('div.marpit > svg[data-marpit-svg]'));
  if (!slides.length) return;
  let current = -1;

  const bar = document.createElement('nav');
  bar.className = 'ss-bar';
  bar.setAttribute('aria-label', 'Slides');
  const icon = (path) => '<svg viewBox="0 0 24 24" aria-hidden="true"><path d="' + path + '"/></svg>';
  const button = (label, path, action) => {
    const element = document.createElement('button');
    element.type = 'button';
    element.title = label;
    element.setAttribute('aria-label', label);
    element.innerHTML = icon(path);
    element.addEventListener('click', () => { action(); element.blur(); });
    return element;
  };
  const previous = button('Previous slide', 'M15 5 8 12l7 7', () => show(current - 1));
  const next = button('Next slide', 'm9 5 7 7-7 7', () => show(current + 1));
  const counter = document.createElement('span');
  counter.className = 'ss-counter';
  counter.setAttribute('aria-live', 'polite');
  bar.append(previous, counter, next);
  const root = document.documentElement;
  if (root.requestFullscreen) {
    bar.append(button('Full screen (F)', 'M4 9V4h5M15 4h5v5M20 15v5h-5M9 20H4v-5', toggleFullScreen));
  }
  document.body.appendChild(bar);

  function show(index) {
    index = Math.max(0, Math.min(slides.length - 1, index));
    if (index === current) return;
    if (current >= 0) slides[current].classList.remove('ss-current');
    current = index;
    slides[current].classList.add('ss-current');
    counter.textContent = (current + 1) + ' / ' + slides.length;
    previous.disabled = current === 0;
    next.disabled = current === slides.length - 1;
    const hash = '#' + (current + 1);
    if (location.hash !== hash) {
      try { history.replaceState(null, '', hash); } catch (err) { /* a page without history */ }
    }
  }

  function fromHash() {
    const number = parseInt(location.hash.slice(1), 10);
    return Number.isFinite(number) ? number - 1 : 0;
  }

  function toggleFullScreen() {
    if (document.fullscreenElement) document.exitFullscreen();
    else root.requestFullscreen().catch(() => {});
  }

  window.addEventListener('hashchange', () => show(fromHash()));

  document.addEventListener('keydown', (event) => {
    if (event.defaultPrevented || event.metaKey || event.ctrlKey || event.altKey) return;
    const target = event.target;
    if (target && (target.isContentEditable || /^(INPUT|TEXTAREA|SELECT)$/.test(target.tagName))) return;
    // A focused button or link takes Space and Return itself.
    if (target && target.closest && target.closest('a[href], button') && (event.key === ' ' || event.key === 'Enter')) return;
    switch (event.key) {
      case 'ArrowRight': case 'ArrowDown': case 'PageDown': case 'Enter': case 'n': case 'N':
        show(current + 1); break;
      case ' ':
        show(current + (event.shiftKey ? -1 : 1)); break;
      case 'ArrowLeft': case 'ArrowUp': case 'PageUp': case 'Backspace': case 'p': case 'P':
        show(current - 1); break;
      case 'Home': show(0); break;
      case 'End': show(slides.length - 1); break;
      case 'f': case 'F':
        if (!root.requestFullscreen) return;
        toggleFullScreen(); break;
      default: return;
    }
    event.preventDefault();
  });

  let touch = null;
  document.addEventListener('touchstart', (event) => {
    touch = event.touches.length === 1 ? { x: event.touches[0].clientX, y: event.touches[0].clientY } : null;
  }, { passive: true });
  document.addEventListener('touchend', (event) => {
    if (!touch || !event.changedTouches.length) return;
    const dx = event.changedTouches[0].clientX - touch.x, dy = event.changedTouches[0].clientY - touch.y;
    touch = null;
    if (Math.abs(dx) > 40 && Math.abs(dx) > Math.abs(dy)) show(current + (dx < 0 ? 1 : -1));
  }, { passive: true });

  // The bar and the pointer show while the pointer moves, and hide two seconds after.
  let idle = 0;
  const wake = () => {
    document.body.classList.remove('ss-idle');
    clearTimeout(idle);
    idle = setTimeout(() => {
      if (!bar.matches(':hover') && !bar.contains(document.activeElement)) document.body.classList.add('ss-idle');
    }, 2000);
  };
  document.addEventListener('pointermove', wake, { passive: true });
  bar.addEventListener('focusin', wake);

  show(fromHash());
  wake();
})();
