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
  check: ['The original request and the new setup link in Check Changes']
};
const asset = name => './assets/' + name + '.webp';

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
    panel.href = image.src;
    panel.replaceChildren(image);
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
    ['check', 'Check the result', 'Compare the new link with the original passage, then resolve the request or keep it open.', 'right center', 1.4]
  ];
  const dialog = select('#tour');
  const watch = select('#watch');
  const picture = select('.stage img');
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
  select('.close').onclick = () => dialog.close();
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
  const input = select('.guide-nav input');
  const label = select('.guide-nav p');
  const items = [...document.querySelectorAll('.guide-nav nav a')].map(link => {
    const section = select(link.hash);
    return {link, section, text: section.textContent.toLowerCase()};
  });
  input.hidden = false;
  label.setAttribute('aria-live', 'polite');
  function filter() {
    const words = input.value.toLowerCase().trim().split(/\s+/);
    let count = 0;
    for (const {link, text} of items) {
      link.hidden = !words.every(word => text.includes(word));
      if (!link.hidden) count++;
    }
    label.textContent = !words[0] ? 'On this page' : count ? 'Matching sections' : 'No sections found';
  }
  input.addEventListener('input', filter);
  input.addEventListener('keydown', event => {
    if (event.key === 'Enter') items.find(item => !item.link.hidden)?.link.click();
  });
  function markSection() {
    const current = items.filter(item => item.section.getBoundingClientRect().top < 155).pop();
    items.forEach(item => {
      if (item === current) item.link.setAttribute('aria-current','location');
      else item.link.removeAttribute('aria-current');
    });
  }
  window.addEventListener('scroll', markSection, {passive: true});
  markSection();
}

if (select('.guide-nav')) setupGuide();
else {
  setupPreview();
  setupTour();
  setupWalkthrough();
}
