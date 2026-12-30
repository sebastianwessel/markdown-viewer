const select = (selector, root = document) => root.querySelector(selector);
const reduced = matchMedia('(prefers-reduced-motion: reduce)');
const menu = select('.menu');
const links = select('.links');
menu.hidden = false;
menu.addEventListener('click', event => {
  const opening = menu.getAttribute('aria-expanded') !== 'true';
  menu.setAttribute('aria-expanded', opening);
  if (opening && !event.detail) select('a', links).focus();
});
document.addEventListener('click', event => {
  if (!menu.contains(event.target)) menu.setAttribute('aria-expanded', false);
});
document.addEventListener('focusin', event => {
  if (event.target !== menu && !links.contains(event.target)) menu.setAttribute('aria-expanded', false);
});
document.addEventListener('keydown', event => {
  if (event.key === 'Escape' && menu.getAttribute('aria-expanded') === 'true') {
    menu.setAttribute('aria-expanded', false);
    menu.focus();
  }
});

const views = {
  source: ['Source shows the same 30-second timeout, the page properties and the link to settings.md', 'write', 'Explore the editor',
    'Press ⇧⌘R to switch between Source and Live without losing your edits.'],
  review: ['The seventh Atlas revision adds an instruction to keep the previous index until the next handover.', 'timeline', 'Explore the timeline',
    'Follow a file or select a passage to trace just those lines.'],
  mixed: ['The previous Markdown source beside the current rendered page', 'review', 'Compare source with rendered Markdown',
    'Check the original Markdown against the revised page.'],
  notes: ['Comments on two revisions of a document in the Notes sidebar', 'compare-notes', 'Comment on either version',
    'Each comment stays with the passage you selected.'],
};
const asset = name => './assets/' + name + '.webp';

// Every screenshot stays in the page, including guide variants.
function setupScreenshots() {
  const dialog = document.createElement('dialog');
  if (!dialog.showModal || !select('[data-zoom]')) return;
  dialog.id = 'screenshot';
  dialog.setAttribute('aria-label', 'Screenshot viewer');
  dialog.setAttribute('aria-describedby', 'zoom-help');
  dialog.innerHTML = `
    <div class="zoom-canvas"><img alt="" draggable="false"></div>
    <div class="zoom-bar">
      <button aria-label="Zoom out" title="Zoom out (−)">−</button>
      <output aria-label="Zoom level"></output>
      <button aria-label="Zoom in" title="Zoom in (+)">+</button>
      <button title="Fit to window (0)">Fit</button>
      <button aria-label="Close screenshot" title="Close (Escape)" autofocus>×</button>
    </div>
    <p id="zoom-help">Tap or press + to zoom. Drag or use arrow keys to pan.</p>`;
  document.body.append(dialog);
  const canvas = select('.zoom-canvas', dialog);
  const image = select('img', canvas);
  const readout = select('output', dialog);
  const [out, zoomIn, fit, close] = dialog.querySelectorAll('button');
  const pointers = new Map();
  const limit = 6;
  let trigger, scale = 1, x = 0, y = 0, tap;

  function render() {
    const horizontal = Math.max(0, (image.clientWidth * scale - canvas.clientWidth) / 2);
    const vertical = Math.max(0, (image.clientHeight * scale - canvas.clientHeight) / 2);
    x = Math.max(-horizontal, Math.min(horizontal, x));
    y = Math.max(-vertical, Math.min(vertical, y));
    image.style.transform = `translate(${x}px, ${y}px) scale(${scale})`;
    image.classList.toggle('magnified', scale > 1);
    const percentage = Math.round(scale * 100) + '%';
    if (readout.value !== percentage) readout.value = percentage;
    out.setAttribute('aria-disabled', scale === 1);
    zoomIn.setAttribute('aria-disabled', scale === limit);
  }

  // Keep the point under the pointer or pinch midpoint in place as the scale changes.
  function zoom(target, anchorX = 0, anchorY = 0) {
    const next = Math.max(1, Math.min(limit, target));
    x = anchorX + (x - anchorX) * next / scale;
    y = anchorY + (y - anchorY) * next / scale;
    scale = next;
    render();
  }
  function point(event) {
    const bounds = canvas.getBoundingClientRect();
    return [event.clientX - bounds.left - bounds.width / 2, event.clientY - bounds.top - bounds.height / 2];
  }
  function gesture() {
    const [a, b = a] = pointers.values();
    return [(a[0] + b[0]) / 2, (a[1] + b[1]) / 2, Math.hypot(a[0] - b[0], a[1] - b[1])];
  }
  image.onpointerdown = event => {
    if (event.button !== 0 || pointers.size >= 2) return;
    image.setPointerCapture(event.pointerId);
    pointers.set(event.pointerId, point(event));
    tap = pointers.size === 1 ? point(event) : null;
  };
  image.onpointermove = event => {
    if (!pointers.has(event.pointerId)) return;
    const [px, py, previous] = gesture();
    pointers.set(event.pointerId, point(event));
    const [nx, ny, distance] = gesture();
    if (tap && Math.hypot(nx - tap[0], ny - tap[1]) > 4) tap = null;
    x += nx - px;
    y += ny - py;
    zoom(previous ? scale * distance / previous : scale, nx, ny);
  };
  image.onpointerup = event => {
    if (pointers.delete(event.pointerId) && tap) zoom(scale > 1 ? 1 : 2, ...tap);
  };
  image.onlostpointercapture = event => pointers.delete(event.pointerId);
  canvas.addEventListener('wheel', event => {
    event.preventDefault();
    if (event.ctrlKey || event.deltaMode === WheelEvent.DOM_DELTA_LINE) {
      zoom(scale * Math.exp(-event.deltaY * (event.ctrlKey ? .006 : .08)), ...point(event));
    } else {
      x -= event.deltaX;
      y -= event.deltaY;
      render();
    }
  }, {passive: false});
  out.onclick = () => zoom(scale / 1.5);
  zoomIn.onclick = () => zoom(scale * 1.5);
  fit.onclick = () => zoom(1);
  close.onclick = () => dialog.close();
  dialog.onclick = event => {
    if (event.target === dialog || event.target === canvas) dialog.close();
  };
  dialog.onkeydown = event => {
    if (event.ctrlKey || event.metaKey || event.altKey) return;
    switch (event.key) {
      case '+': case '=': zoomIn.click(); break;
      case '-': out.click(); break;
      case '0': fit.click(); break;
      case 'ArrowLeft': x += 64; break;
      case 'ArrowRight': x -= 64; break;
      case 'ArrowUp': y += 64; break;
      case 'ArrowDown': y -= 64; break;
      default: return;
    }
    event.preventDefault();
    render();
  };
  image.onload = render;
  dialog.onclose = () => {
    pointers.clear();
    window.removeEventListener('resize', render);
    trigger.focus({preventScroll: true});
    // A window resize can move the original figure several sections away.
    const rect = trigger.getBoundingClientRect();
    const top = select('header')?.getBoundingClientRect().bottom ?? 0;
    if (rect.bottom <= top || rect.top >= innerHeight) {
      trigger.scrollIntoView({block: 'center', behavior: 'instant'});
    }
  };
  function enable(button, source) {
    button.disabled = false;
    button.setAttribute('aria-haspopup', 'dialog');
    button.setAttribute('aria-controls', dialog.id);
    if (!button.hasAttribute('aria-label')) {
      const action = source ? button.textContent : 'Enlarge screenshot';
      button.setAttribute('aria-label', action + '. ' + (source || select('img', button)).alt);
    }
    button.addEventListener('click', () => {
      const picture = source || select('img', button);
      image.alt = picture.alt;
      image.src = picture.currentSrc || picture.src;
      trigger = button;
      trigger.focus({preventScroll: true});
      dialog.showModal();
      zoom(1);
      window.addEventListener('resize', render);
    });
  }
  document.querySelectorAll('[data-zoom]').forEach(button => enable(button));
  document.querySelectorAll('details.variant').forEach(details => {
    const button = document.createElement('button');
    button.textContent = select('summary', details).textContent;
    button.className = 'variant';
    enable(button, select('img', details));
    details.replaceWith(button);
  });
}

function setupPreview(section) {
  const panel = select('.window', section);
  const link = select('figcaption a', section);
  const description = select('figcaption p', section);
  const image = select('img', panel);
  const initial = [image.alt, link.hash.slice(1), link.firstChild.nodeValue.trim(), description.textContent];
  const controls = select('.controls', section);
  const dark = select('.appearance', controls);
  const variants = [...controls.querySelectorAll('[data-view]')];
  let view = select('[aria-pressed=true]', controls).dataset.view;
  let darkMode = false;
  let loaded = [view, darkMode];

  function show(next, appearance) {
    if (next === view && appearance === darkMode) return;
    view = next;
    darkMode = appearance;
    dark.setAttribute('aria-pressed', darkMode);
    for (const variant of variants) variant.setAttribute('aria-pressed', variant.dataset.view === view);
    // Reuse the image so the browser can cancel superseded downloads on rapid taps.
    image.src = asset(view + (darkMode ? '-dark' : ''));
  }

  image.addEventListener('load', () => {
    if (image.currentSrc !== image.src) return;
    const changed = view !== loaded[0];
    loaded = [view, darkMode];
    if (!changed) return;
    const [alt, anchor, label, caption] = views[view] ?? initial;
    image.alt = alt;
    panel.setAttribute('aria-label', 'Enlarge screenshot. ' + alt);
    description.textContent = caption;
    link.href = './guide.html#' + anchor;
    link.firstChild.nodeValue = label + ' ';
  });
  image.addEventListener('error', () => { if (image.complete) show(...loaded); });
  controls.hidden = false;
  controls.addEventListener('click', event => {
    const button = event.target.closest('button');
    if (button === dark) show(view, !darkMode);
    else if (button) show(button.dataset.view, darkMode);
  });
  controls.addEventListener('keydown', event => {
    if (event.altKey || event.ctrlKey || event.metaKey || event.shiftKey) return;
    const index = variants.indexOf(event.target);
    if (index < 0 || !['ArrowLeft', 'ArrowRight'].includes(event.key)) return;
    event.preventDefault();
    const step = event.key === 'ArrowLeft' ? -1 : 1;
    const next = variants[(index + step + variants.length) % variants.length];
    next.focus();
    next.click();
  });
}

// Without animation support, each chapter remains fully visible.
function setupReveals() {
  if (!('IntersectionObserver' in window) || !Element.prototype.animate) return;
  const reveal = new IntersectionObserver(entries => {
    for (const {target, isIntersecting} of entries) {
      if (!isIntersecting) continue;
      reveal.unobserve(target);
      if (reduced.matches || target.matches(':focus-within')) continue;
      target.animate([
        {opacity: .25, transform: 'translateY(32px)'},
        {opacity: 1, transform: 'translateY(0)'}
      ], {duration: 740, easing: 'cubic-bezier(.16,.75,.22,1)'});
    }
  }, {rootMargin: '0px 0px -6% 0px'});
  document.querySelectorAll('[data-reveal]').forEach(target => reveal.observe(target));
}

// Keep the direct movie link usable without JavaScript or native dialogs.
function setupTour() {
  const dialog = select('#tour');
  const movie = select('video', dialog);
  const watch = select('#watch');
  if (!dialog.showModal || !movie.canPlayType('video/mp4')) return;
  const error = select('[role="status"]', dialog);
  watch.setAttribute('aria-haspopup', 'dialog');
  watch.setAttribute('aria-controls', dialog.id);
  watch.addEventListener('click', event => {
    if (event.metaKey || event.ctrlKey || event.altKey || event.shiftKey) return;
    event.preventDefault();
    dialog.showModal();
    // Start inside the click gesture. Native controls remain usable if playback is restricted.
    movie.play().catch(() => { if (movie.error) error.hidden = false; });
  });
  const failed = () => { error.hidden = false; };
  movie.addEventListener('error', failed);
  select('source', movie).addEventListener('error', failed);
  select('button', dialog).onclick = () => dialog.close();
  dialog.addEventListener('click', event => {
    if (event.target === dialog) dialog.close();
  });
  dialog.addEventListener('close', () => {
    movie.pause();
    movie.currentTime = 0;
    watch.focus({preventScroll: true});
  });
  document.addEventListener('visibilitychange', () => {
    if (document.hidden && dialog.open) movie.pause();
  });
}

function setupCopy(block) {
  const copy = select('button', block);
  const code = select('code', block);
  const original = copy.textContent;
  let reset;
  copy.hidden = false;
  copy.onclick = async () => {
    try {
      await navigator.clipboard.writeText(code.textContent);
      copy.textContent = 'Copied';
    } catch {
      window.getSelection().selectAllChildren(code);
      copy.textContent = 'Text selected';
    }
    clearTimeout(reset);
    reset = setTimeout(() => { copy.textContent = original; }, 3000);
  };
}

// Keep readable timestamps when JavaScript or native MP4 playback is unavailable.
function setupChapters() {
  const movie = select('#atlas video');
  if (!movie?.canPlayType('video/mp4')) return;
  for (const time of document.querySelectorAll('#tour-transcript time')) {
    const play = document.createElement('button');
    play.type = 'button';
    play.className = 'chapter-time';
    play.textContent = time.textContent;
    play.setAttribute('aria-label', 'Play from ' + time.textContent);
    play.onclick = () => {
      movie.currentTime = Number(time.dateTime.slice(2, -1));
      movie.focus({preventScroll: true});
      movie.scrollIntoView({block: 'center', behavior: 'instant'});
      // The player controls and direct download stay available if playback is blocked.
      movie.play().catch(() => {});
    };
    time.replaceWith(play);
  }
}

function setupGuide() {
  setupChapters();
  function showLinkedDetails() {
    const target = document.getElementById(location.hash.slice(1));
    if (target instanceof HTMLDetailsElement) target.open = true;
  }
  window.addEventListener('hashchange', showLinkedDetails);
  showLinkedDetails();
  const input = select('.guide-nav input');
  const label = select('.guide-nav p');
  const toggle = select('.sections-toggle');
  const setExpanded = value => toggle.setAttribute('aria-expanded', String(value));
  const normalize = value => value.toLowerCase().trim().replace(/\s+/g, ' ');
  const contains = (text, query) => query === 'ai' ? /\bai\b/.test(text) : text.includes(query);
  const items = [...document.querySelectorAll('.guide-nav nav a')].map(link => {
    const section = select(link.hash);
    const title = normalize(link.textContent);
    return {link, section, title, text: title + ' ' + normalize(section.textContent)};
  });
  if (input) {
    toggle.hidden = false;
    toggle.onclick = () => setExpanded(toggle.getAttribute('aria-expanded') !== 'true');
    input.addEventListener('focus', () => { if (input.value) setExpanded(true); });
    input.hidden = false;
    label.setAttribute('aria-live', 'polite');
    input.addEventListener('input', filter);
    input.addEventListener('keydown', event => {
      const query = normalize(input.value);
      if (event.key !== 'Enter' || event.isComposing || !query) return;
      const results = items.filter(item => !item.link.hidden);
      const best = results.find(item => contains(item.title, query))
        ?? results.find(item => contains(item.text, query)) ?? results[0];
      best?.link.click();
    });
    for (const {link, section, title} of items) {
      link.addEventListener('click', event => {
        if (event.metaKey || event.ctrlKey || event.altKey || event.shiftKey) return;
        setExpanded(false);
        const query = normalize(input.value);
        if (!query || contains(title, query)) return;
        const target = [...section.querySelectorAll('h2, h3, summary, p, li, pre, dt, dd, figcaption')]
          .find(node => contains(normalize(node.textContent), query));
        if (!target) return;
        for (let box = target.closest('details'); box; box = box.parentElement.closest('details')) box.open = true;
        // Keep native section navigation and history, then reveal the matching passage.
        requestAnimationFrame(() => target.scrollIntoView({block: 'center'}));
      });
    }
  }
  function filter() {
    setExpanded(true);
    const words = normalize(input.value).split(' ');
    let count = 0;
    for (const {link, text} of items) {
      link.hidden = !words.every(word => contains(text, word));
      if (!link.hidden) count++;
    }
    label.textContent = !words[0] ? 'On this page' : count ? 'Matching sections' : 'No sections found';
  }
  let active;
  function markSection() {
    const end = scrollY + innerHeight >= document.documentElement.scrollHeight - 1;
    const current = end ? items.at(-1) : items.filter(item => item.section.getBoundingClientRect().top < 155).pop();
    if (active === current) return;
    active?.link.removeAttribute('aria-current');
    active = current;
    active?.link.setAttribute('aria-current', 'location');
  }
  window.addEventListener('scroll', markSection, {passive: true});
  markSection();
}

setupScreenshots();
document.querySelectorAll('.terminal').forEach(setupCopy);
if (select('.guide-nav')) setupGuide();
if (select('.landing')) {
  setupPreview(select('#write'));
  setupPreview(select('#compare'));
  setupReveals();
}
if (select('#tour')) setupTour();
