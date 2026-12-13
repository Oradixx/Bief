const menu = document.querySelector('.menu');
const navigation = document.querySelector('#navigation');
menu.hidden = false;
menu.addEventListener('click', () => {
  menu.setAttribute('aria-expanded', menu.getAttribute('aria-expanded') !== 'true');
});
navigation.addEventListener('click', () => menu.setAttribute('aria-expanded', 'false'));
document.addEventListener('keydown', event => {
  if (event.key === 'Escape' && menu.getAttribute('aria-expanded') === 'true') {
    menu.setAttribute('aria-expanded', 'false');
    menu.focus();
  }
});

const meter = document.querySelector('.meter');
const panel = document.querySelector('#panel');
meter.disabled = false;
meter.addEventListener('click', () => {
  panel.hidden = !panel.hidden;
  meter.setAttribute('aria-expanded', !panel.hidden);
});

// Match the five-hour example. The screenshot was taken 140 minutes into the window.
const quota = document.querySelector('#quota');
const used = document.querySelectorAll('.used');
const reading = document.querySelector('.reading');
const water = document.querySelectorAll('.water');
const forecast = document.querySelector('output');

function updateGauge() {
  // The slider always takes precedence over the first fill.
  dial.classList.remove('arriving');
  const value = quota.valueAsNumber;
  const projected = Math.round(value * 300 / 140);
  used.forEach(text => { text.textContent = value + '%'; });
  quota.setAttribute('aria-valuetext', value + ' percent used');
  reading.style.opacity = value === 0 ? 0 : 1;
  reading.style.strokeDasharray = value + ' 100';
  water.forEach(layer => { layer.style.transform = 'translateY(' + (255 - value * 2.3) + 'px)'; });
  if (value === 100) {
    forecast.textContent = 'You’ve reached the limit with 2h 40m left.';
  } else if (projected > 100) {
    const early = 300 - Math.round(140 * 100 / value);
    forecast.textContent = 'At this pace, you’ll run out ' +
      (early >= 60 ? Math.floor(early / 60) + 'h ' : '') + early % 60 + 'm early.';
  } else {
    forecast.textContent = 'At this pace, you’ll use about ' + projected + '% by reset.';
  }
}
const dial = document.querySelector('.dial');
quota.hidden = false;
quota.addEventListener('input', updateGauge);
updateGauge();

// This preview only changes page state. It never contacts a model server.
const modelPreview = document.querySelector('.model-preview');
const modelSwitch = modelPreview.querySelector('button');
const modelStatus = modelPreview.querySelector('[role="status"]');
modelPreview.hidden = false;
modelSwitch.addEventListener('click', () => {
  if (modelSwitch.hasAttribute('aria-disabled')) return;
  const load = modelSwitch.getAttribute('aria-checked') === 'false';
  modelSwitch.setAttribute('aria-disabled', 'true');
  modelStatus.textContent = load ? 'Loading…' : 'Unloading…';
  setTimeout(() => {
    modelSwitch.setAttribute('aria-checked', String(load));
    modelStatus.textContent = load ? 'Loaded' : 'Unloaded';
    modelSwitch.removeAttribute('aria-disabled');
  }, 550);
});

// Simulate the app's row of closed apps without opening anything on the device.
const launchers = document.querySelector('.launcher-demo');
const shortcuts = launchers.querySelectorAll('.launcher-row button');
const complete = launchers.querySelector('.complete');
const message = launchers.querySelector('[role="status"]');
const reset = launchers.querySelector('.replay');
const promptText = message.textContent;
launchers.hidden = false;
shortcuts.forEach(button => {
  button.addEventListener('click', () => {
    const hadFocus = document.activeElement === button;
    button.hidden = true;
    reset.disabled = false;
    const next = launchers.querySelector('.launcher-row button:not([hidden])');
    complete.hidden = !!next;
    message.textContent = 'Demo · ' + button.textContent + ' opened.';
    if (hadFocus) (next || reset).focus({preventScroll: true});
  });
});
reset.addEventListener('click', () => {
  shortcuts.forEach(button => { button.hidden = false; });
  complete.hidden = true;
  message.textContent = promptText;
  shortcuts[0].focus({preventScroll: true});
  reset.disabled = true;
});

// Keep the full page visible if motion or the observer is unavailable.
const motion = window.matchMedia('(prefers-reduced-motion: no-preference)');
if (motion.matches && 'IntersectionObserver' in window) {
  const entrances = new IntersectionObserver(entries => {
    for (const entry of entries) {
      if (!entry.isIntersecting) continue;
      entrances.unobserve(entry.target);
      if (motion.matches) entry.target.classList.add('arriving');
    }
  });
  document.querySelectorAll('.breakdown ul, .dial, .setup, .launcher-demo, .signature, .topics').forEach(element => {
    entrances.observe(element);
  });
}

// Follow the same waterline that is drawn on the page, including its slope.
const crossing = document.querySelector('.crossing svg');
const swell = crossing.querySelector('#swell');
const boat = crossing.querySelector('.skiff');
const waveLength = swell.getTotalLength();
let inView = false;
let frame = 0;
function sail() {
  frame = 0;
  const box = crossing.getBoundingClientRect();
  const progress = (innerHeight - box.top) / (innerHeight + box.height);
  const travel = Math.min(1, innerWidth / box.width);
  const distance = waveLength * (.5 + (progress - .5) * .78 * travel);
  const point = swell.getPointAtLength(distance);
  const ahead = swell.getPointAtLength(distance + 1);
  const angle = Math.atan2(ahead.y - point.y, ahead.x - point.x) * 180 / Math.PI;
  boat.setAttribute('transform', 'translate(' + point.x + ' ' + point.y + ') rotate(' + angle + ')');
}
function scheduleSail() {
  if (!frame) frame = requestAnimationFrame(sail);
}
function syncBoat() {
  const active = motion.matches && inView;
  for (const event of ['scroll', 'resize']) {
    if (active) window.addEventListener(event, scheduleSail, {passive: true});
    else window.removeEventListener(event, scheduleSail);
  }
  if (active) scheduleSail();
  else {
    cancelAnimationFrame(frame);
    frame = 0;
    if (!motion.matches) boat.setAttribute('transform', 'translate(720 122)');
  }
}
if ('IntersectionObserver' in window) {
  new IntersectionObserver(([entry]) => {
    inView = entry.isIntersecting;
    syncBoat();
  }).observe(crossing);
  motion.addEventListener('change', syncBoat);
}

const copy = document.querySelector('.copy');
const commands = document.querySelector('pre code');
const feedback = document.querySelector('.shell [role="status"]');
let clearMessage;
copy.hidden = false;
copy.addEventListener('click', async () => {
  clearTimeout(clearMessage);
  try {
    await navigator.clipboard.writeText(commands.textContent);
    feedback.textContent = 'Commands copied.';
    clearMessage = setTimeout(() => { feedback.textContent = ''; }, 3000);
  } catch {
    const range = document.createRange();
    range.selectNodeContents(commands);
    const selection = window.getSelection();
    selection.removeAllRanges();
    selection.addRange(range);
    feedback.textContent = 'Commands selected. Use your device’s Copy action.';
  }
});
