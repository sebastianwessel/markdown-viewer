const select = (selector, root = document) => root.querySelector(selector);
const reduced = matchMedia('(prefers-reduced-motion: reduce)');
const menu = select('.menu');
menu.hidden = false;
menu.addEventListener('click', () => {
  menu.setAttribute('aria-expanded', menu.getAttribute('aria-expanded') !== 'true');
});
document.addEventListener('click', event => {
  if (!menu.contains(event.target)) menu.setAttribute('aria-expanded', false);
});
document.addEventListener('keydown', event => {
  if (event.key === 'Escape' && menu.getAttribute('aria-expanded') === 'true') {
    menu.setAttribute('aria-expanded', false);
    menu.focus();
  }
});

const views = {
  reader: ['The Atlas guide with its file tree, code and outline', 'navigate', 'Browse a documentation folder'],
  config: ['Syntax highlighting for Bash commands and .env settings', 'code', 'Highlight and copy code'],
  review: ['Rendered edits linked between the previous and current versions', 'review', 'Compare local edits or branches',
    'Follow the blue band from the old region, us-east, to the new one, eu-west.'],
  mixed: ['Previous Markdown source and the current rendered page', 'review', 'Compare source with rendered Markdown',
    'Read the original Markdown on the left and see how the revised guide looks on the right.'],
  notes: ['The Notes sidebar with a question on the previous version and a change request on the current one', 'compare-notes', 'Comment on either version',
    'The question about us-east stays with the old version. The setup request is on the new one.'],
  handoff: ['Prepare Review showing two selected requests and their quoted passages'],
  check: ['The original request and the new setup link in Check Changes'],
  assistant: ['The Chat sidebar with numbered citations beside matching highlights in the Atlas rollout plan']
};
const asset = name => './assets/' + name + '.webp';

// Every screenshot stays in the page, including guide variants and the current tour scene.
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

function setupPreview() {
  const panel = select('.preview');
  const controls = select('.controls');
  const dark = select('#dark');
  const link = select('.showcase figcaption a');
  let view = controls.querySelector('[data-view][aria-pressed="true"]').dataset.view;
  let request = 0;
  controls.hidden = false;
  controls.addEventListener('click', async event => {
    const button = event.target.closest('button');
    if (!button) return;
    if (button === dark) {
      dark.setAttribute('aria-pressed', dark.getAttribute('aria-pressed') !== 'true');
    } else {
      view = button.dataset.view;
      for (const item of controls.querySelectorAll('[data-view]')) {
        item.setAttribute('aria-pressed', item === button);
      }
    }
    const id = ++request;
    const image = new Image(2320, 1504);
    image.src = asset(view + (dark.getAttribute('aria-pressed') === 'true' ? '-dark' : ''));
    image.alt = views[view][0];
    await image.decode().catch(() => {});
    if (request !== id) return;
    panel.replaceChildren(image);
    panel.setAttribute('aria-label', 'Enlarge screenshot. ' + image.alt);
    select('.showcase figcaption p').textContent = views[view][3];
    link.href = './guide.html#' + views[view][1];
    link.firstChild.nodeValue = views[view][2] + ' ';
    if (!reduced.matches) image.animate([{ opacity: .5, transform: 'scale(1.015)' }, { opacity: 1, transform: 'none' }], 300);
  });
}

// Keep the full sequence readable without animations, JavaScript or a large viewport.
function setupWalkthrough() {
  const workflow = select('.workflow');
  const steps = [...workflow.querySelectorAll('section')].map(section => ({
    story: select('.story', section),
    image: select('.visual', section)
  }));
  const sticky = matchMedia('(min-width: 981px) and (min-height: 680px) and (prefers-reduced-motion: no-preference)');
  let frame, active;
  function follow() {
    frame = null;
    const bounds = workflow.getBoundingClientRect();
    if (active && (bounds.top > innerHeight || bounds.bottom < 0)) return;
    const midpoint = innerHeight / 2;
    let current, nearest = Infinity;
    for (const step of steps) {
      const {top, height} = step.story.getBoundingClientRect();
      const distance = Math.abs(top + height / 2 - midpoint);
      if (distance < nearest) {
        nearest = distance;
        current = step;
      }
    }
    if (active === current) return;
    active = current;
    for (const step of steps) {
      step.image.inert = step !== current;
      if (step === current) step.image.removeAttribute('aria-hidden');
      else step.image.setAttribute('aria-hidden', 'true');
    }
  }
  function queue() {
    if (!frame) frame = requestAnimationFrame(follow);
  }
  function update() {
    workflow.classList.toggle('tracking', sticky.matches);
    if (sticky.matches) {
      follow();
      window.addEventListener('scroll', queue, {passive: true});
      window.addEventListener('resize', queue);
    } else {
      window.removeEventListener('scroll', queue);
      window.removeEventListener('resize', queue);
      cancelAnimationFrame(frame);
      frame = active = null;
      for (const {image} of steps) {
        image.inert = false;
        image.removeAttribute('aria-hidden');
      }
    }
  }
  sticky.addEventListener('change', update);
  update();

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

// The tour pans across full-resolution captures of the same example project.
function setupTour() {
  const scenes = [
    ['reader', 'Open a folder', 'Pick a page in Files. Follow a link or use the outline to jump to a heading.', 'left top', 1.5],
    ['reader', 'Read the example', 'Copy a complete code block, then follow the request through the diagram.', 'center 67%', 1.55],
    ['config-dark', 'Read the configuration', 'Spot Bash variables in color. Click Copy on the .env block to take just the settings.', 'center 69%', 1.56],
    ['review', 'Compare two versions', 'Choose Show Changes. The bands connect each edit to the passage it replaces.', 'center 30%', 1.48],
    ['review-dark', 'Ask about the new task', 'Hover over the green band and click + to comment on the added checklist item.', '55% bottom', 1.85],
    ['mixed-dark', 'Check the Markdown', 'Switch just the previous version to source. Keep the finished page in view on the right.', 'center top', 1.4],
    ['notes', 'Comment on either version', 'Ask about the old region or suggest a link in the new text. Both comments appear in Notes.', 'left 35%', 1.55],
    ['handoff', 'Prepare a review', 'Choose what to share. Private notes and plain highlights stay on your Mac.', 'center top', 1.25],
    ['check', 'Check the result', 'Compare the new link with the original passage, then resolve the request or keep it open.', 'right center', 1.4],
    ['assistant', 'Check the answer in one click', 'Ask Claude Code or Codex what’s left before launch. In version 1.0, each matching citation takes you back to the words in the plan.', 'right center', 1.55]
  ];
  const dialog = select('#tour');
  const watch = select('#watch');
  const picture = select('.stage img');
  select('.stage').addEventListener('click', () => setPlayback(false));
  const [back, toggle, next] = dialog.querySelectorAll('.transport button');
  const duration = 5500;
  let index = 0, pan, timer, playing, ended;
  function setPlayback(active) {
    playing = active;
    toggle.textContent = ended ? '↻' : playing ? 'Ⅱ' : '▶';
    toggle.setAttribute('aria-label', ended ? 'Replay tour' : playing ? 'Pause tour' : 'Play tour');
    for (const animation of [timer, pan]) {
      if (animation) playing ? animation.play() : animation.pause();
    }
  }
  function show(n, autoplay) {
    timer?.cancel();
    pan?.cancel();
    index = n;
    ended = false;
    const [file, title, caption, origin, zoom] = scenes[n];
    picture.src = asset(file);
    picture.alt = views[file.split('-')[0]][0];
    select('.player strong').textContent = title;
    select('.player p').textContent = caption;
    back.disabled = n === 0;
    next.disabled = n === scenes.length - 1;
    picture.style.transformOrigin = origin;
    if (!reduced.matches) {
      pan = picture.animate([
        { transform: 'scale(1)', offset: 0 },
        { transform: 'scale(1)', offset: .1 },
        { transform: 'scale(' + zoom + ')', offset: .82 },
        { transform: 'scale(' + zoom + ')', offset: 1 }
      ], { duration, fill: 'both', easing: 'ease-in-out' });
    } else pan = null;
    timer = select('.progress').animate(
      [n, n + 1].map(i => ({ transform: 'scaleX(' + i / scenes.length + ')' })),
      { duration, fill: 'both' }
    );
    timer.onfinish = event => {
      if (!dialog.open || timer !== event.target) return;
      if (index < scenes.length - 1) show(index + 1, true);
      else {
        ended = true;
        setPlayback(false);
      }
    };
    setPlayback(autoplay);
  }
  watch.hidden = false;
  watch.onclick = () => {
    dialog.showModal();
    show(0, !reduced.matches);
    for (const [file] of scenes) new Image().src = asset(file);
  };
  toggle.onclick = () => ended ? show(0, true) : setPlayback(!playing);
  back.onclick = () => show(index - 1, playing);
  next.onclick = () => show(index + 1, playing);
  select('.close', dialog).onclick = () => dialog.close();
  dialog.addEventListener('click', event => {
    if (event.target === dialog) dialog.close();
  });
  dialog.onkeydown = event => {
    if (event.key === 'ArrowLeft') back.click();
    if (event.key === 'ArrowRight') next.click();
  };
  dialog.onclose = () => { timer.cancel(); pan?.cancel(); };
  reduced.addEventListener('change', () => {
    if (dialog.open) show(index, false);
  });
  document.addEventListener('visibilitychange', () => {
    if (document.hidden && dialog.open) setPlayback(false);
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

function setupGuide() {
  document.querySelectorAll('.terminal').forEach(setupCopy);
  function showLinkedDetails() {
    const target = document.getElementById(location.hash.slice(1));
    if (target instanceof HTMLDetailsElement) target.open = true;
  }
  window.addEventListener('hashchange', showLinkedDetails);
  showLinkedDetails();
  const input = select('.guide-nav input');
  const label = select('.guide-nav p');
  const items = [...document.querySelectorAll('.guide-nav nav a')].map(link => {
    const section = select(link.hash);
    return {link, section, text: (link.textContent + ' ' + section.textContent).toLowerCase()};
  });
  if (input) {
    input.hidden = false;
    label.setAttribute('aria-live', 'polite');
    input.addEventListener('input', filter);
    input.addEventListener('keydown', event => {
      if (event.key !== 'Enter') return;
      const query = input.value.toLowerCase().trim();
      const results = items.filter(item => !item.link.hidden);
      const titleMatch = results.find(item => item.link.textContent.toLowerCase().includes(query));
      (titleMatch ?? results[0])?.link.click();
    });
  }
  function filter() {
    const words = input.value.toLowerCase().trim().split(/\s+/);
    let count = 0;
    for (const {link, text} of items) {
      link.hidden = !words.every(word => word === 'ai' ? /\bai\b/.test(text) : text.includes(word));
      if (!link.hidden) count++;
    }
    label.textContent = !words[0] ? 'On this page' : count ? 'Matching sections' : 'No sections found';
  }
  function markSection() {
    const end = scrollY + innerHeight >= document.documentElement.scrollHeight - 1;
    const current = end ? items.at(-1) : items.filter(item => item.section.getBoundingClientRect().top < 155).pop();
    items.forEach(item => {
      if (item === current) item.link.setAttribute('aria-current','location');
      else item.link.removeAttribute('aria-current');
    });
  }
  window.addEventListener('scroll', markSection, {passive: true});
  markSection();
}

setupScreenshots();
if (select('.guide-nav')) setupGuide();
else if (select('#tour')) {
  setupPreview();
  setupTour();
  setupWalkthrough();
}
