'use strict';

const $ = (selector, root = document) => root.querySelector(selector);
const $$ = (selector, root = document) => [...root.querySelectorAll(selector)];

const bar = $('#topbar');
const nav = $('#nav');
const menu = $('#menu-btn');
const mobile = matchMedia('(max-width:800px)');
function setMenu(open) {
  bar.classList.toggle('open', open);
  menu.setAttribute('aria-expanded', String(open));
  menu.setAttribute('aria-label', open ? '关闭菜单' : '打开菜单');
}
menu.addEventListener('click', () => {
  const open = !bar.classList.contains('open');
  setMenu(open);
  if (open) $('a', nav).focus({ preventScroll: true });
});
bar.addEventListener('keydown', event => {
  if (event.key === 'Escape' && bar.classList.contains('open')) {
    setMenu(false);
    menu.focus();
  }
});
document.addEventListener('click', event => {
  if (bar.classList.contains('open') && !menu.contains(event.target)) setMenu(false);
});
document.addEventListener('focusin', event => {
  if (!bar.contains(event.target)) setMenu(false);
});
mobile.addEventListener('change', () => setMenu(false));

const chapters = $$('#nav a').map(link => ({link, section: $(link.hash)}));
let pending = false;
function trackNav() {
  pending = false;
  const y = window.scrollY;
  const end = y + window.innerHeight >= document.documentElement.scrollHeight - 2;
  let current = null;
  for (const {link, section} of chapters) {
    if (end || section.getBoundingClientRect().top <= 100) current = link;
  }
  bar.classList.toggle('is-scrolled', y > 15);
  for (const {link} of chapters) {
    if (link === current) link.setAttribute('aria-current', 'location');
    else link.removeAttribute('aria-current');
    link.classList.toggle('is-active', link === current);
  }
}
function requestNav() {
  if (!pending) requestAnimationFrame(trackNav);
  pending = true;
}
window.addEventListener('scroll', requestNav, { passive:true });
window.addEventListener('resize', requestNav);
window.addEventListener('pageshow', requestNav);
$$('details').forEach(detail => detail.addEventListener('toggle', requestNav));
if ('IntersectionObserver' in window && !matchMedia('(prefers-reduced-motion: reduce)').matches) {
  const reveal = new IntersectionObserver(entries => {
    for (const entry of entries) {
      if (!entry.isIntersecting) continue;
      entry.target.classList.add('is-visible');
      reveal.unobserve(entry.target);
    }
  }, {rootMargin:'0px 0px 36px'});
  $$('[data-reveal]').forEach(section => reveal.observe(section));
  document.documentElement.classList.add('js-ready');
}

const shots = [
  ['player','播放窗口','播放星夜之境，底部显示播放进度和倍速'],
  ['library','媒体库 · 深色','深色媒体库，显示精选推荐和继续观看'],
  ['light','媒体库 · 浅色','浅色媒体库，显示精选推荐和继续观看'],
  ['detail','影片详情','湖畔来信的简介、评分和相似推荐'],
  ['queue','播放列表','播放金色山谷，侧栏列出了十个本地视频'],
  ['settings','画质设置','外观、硬件解码、HDR 和默认画面增强设置'],
  ['danmaku','字幕与弹幕','播放窗口中的弹幕和弹幕设置面板']
];
const pathFor = key => './assets/' + key + '.webp';
const indexOfShot = key => shots.findIndex(([id]) => id === key);

function connectPicker(group, frame) {
  const buttons = $$('button', group);
  const image = $('img', frame);
  function switchTo(button) {
    const key = button.dataset.shot;
    buttons.forEach(el => el.setAttribute('aria-pressed', String(button === el)));
    frame.href = pathFor(key);
    frame.dataset.shot = key;
    image.alt = shots[indexOfShot(key)][2];
    image.height = key === 'queue' ? 1440 : 1600;
    image.src = frame.href;
  }
  buttons.forEach((button, i) => {
    button.addEventListener('click', () => switchTo(button));
    button.addEventListener('keydown', event => {
      if (!['ArrowLeft','ArrowRight'].includes(event.key)) return;
      event.preventDefault();
      const direction = event.key === 'ArrowLeft' ? -1 : 1;
      const next = buttons[(buttons.length + i + direction) % buttons.length];
      next.focus();
      switchTo(next);
    });
  });
}
connectPicker($('#library-tabs'), $('#library-link'));
connectPicker($('.play-tabs'), $('.play-stage a'));

const dialog = $('#lightbox');
const canvas = $('.canvas');
const picture = $('#large');
let index = 0;
function showShot(i) {
  index = (i + shots.length) % shots.length;
  const [key, name, alt] = shots[index];
  canvas.classList.remove('full');
  picture.src = pathFor(key);
  picture.alt = alt;
  $('#count').textContent = String(index+1).padStart(2,'0') + ' / 0' + shots.length;
  $('#shot-title').textContent = name;
  canvas.scrollTo(0,0);
}
function view(key) {
  if (!dialog.showModal) { location.href = pathFor(key); return; }
  showShot(indexOfShot(key));
  dialog.showModal();
}
$$('a.zoom').forEach(link => link.addEventListener('click', event => {
  if (event.ctrlKey || event.metaKey || event.shiftKey || event.altKey) return;
  event.preventDefault();
  view(link.dataset.shot);
}));
$('.open-shot').addEventListener('click', () => view($('#library-link').dataset.shot));
$('#prev').addEventListener('click', () => showShot(index-1));
$('#next-shot').addEventListener('click', () => showShot(index+1));
$('#close').addEventListener('click', () => dialog.close());
dialog.addEventListener('keydown', event => {
  if (event.key === 'ArrowLeft' || event.key === 'ArrowRight') {
    event.preventDefault();
    showShot(index + (event.key === 'ArrowLeft' ? -1 : 1));
  }
});
canvas.addEventListener('click', event => {
  if (event.target !== picture) { dialog.close(); return; }
  const box = picture.getBoundingClientRect();
  const x = (event.clientX-box.left)/box.width;
  const y = (event.clientY-box.top)/box.height;
  if (canvas.classList.toggle('full')) {
    canvas.scrollLeft = x * picture.clientWidth - canvas.clientWidth/2;
    canvas.scrollTop = y * picture.clientHeight - canvas.clientHeight/2;
  }
});
let start = null;
canvas.addEventListener('touchstart', event => {
  start = event.touches.length === 1 && !canvas.classList.contains('full') ? event.touches[0] : null;
}, { passive:true });
canvas.addEventListener('touchcancel', () => { start = null; });
canvas.addEventListener('touchend', event => {
  if (!start) return;
  const dx = event.changedTouches[0].clientX - start.clientX;
  const dy = event.changedTouches[0].clientY - start.clientY;
  start = null;
  if (Math.abs(dx) > 50 && Math.abs(dx) > Math.abs(dy)*1.5) {
    if (event.cancelable) event.preventDefault();
    showShot(index + (dx < 0 ? 1 : -1));
  }
}, { passive:false });

const copy = $('.copy-btn');
let reset;
copy.addEventListener('click', async () => {
  const digest = $('#digest');
  clearTimeout(reset);
  try {
    await navigator.clipboard.writeText(digest.textContent);
    copy.textContent = '已复制';
  } catch {
    const range = document.createRange();
    range.selectNodeContents(digest);
    const sel = getSelection();
    sel.removeAllRanges();
    sel.addRange(range);
    copy.textContent = '请手动复制';
  }
  reset = setTimeout(()=>{copy.textContent='复制'}, 2200);
});
