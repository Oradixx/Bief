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
quota.hidden = false;
quota.addEventListener('input', updateGauge);
updateGauge();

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
