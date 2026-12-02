/* StreamBox v3 · Liquid Glass TV prototype
 * - 1920×1080 画布等比缩放
 * - 空间焦点导航（方向键 / Enter / Esc），鼠标悬停同样驱动焦点
 * - GSAP 负责全部过渡；减少动态效果时整体时间轴加速至近乎瞬时
 */
'use strict';

const $ = (s, r = document) => r.querySelector(s);
const $$ = (s, r = document) => [...r.querySelectorAll(s)];
const esc = s => String(s).replace(/[&<>"]/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;' }[c]));

const stage = $('#stage'), view = $('#view'), orn = $('#orn'), ornWrap = $('#ornWrap');
const layerEl = $('#layer'), toastEl = $('#toast'), bdEl = $('#backdrop');

/* ─────────────── 图标 ─────────────── */
const ICONS = {
  play: '<path d="M7 4.6v14.8c0 .8.9 1.3 1.6.9l12-7.4c.6-.4.6-1.4 0-1.8l-12-7.4C7.9 3.3 7 3.8 7 4.6z"/>',
  pause: '<rect x="6" y="4" width="4.2" height="16" rx="1.4"/><rect x="13.8" y="4" width="4.2" height="16" rx="1.4"/>',
  search: '<circle cx="11" cy="11" r="6.5"/><path d="M16 16l4.5 4.5"/>',
  sliders: '<path d="M4 7h9M17 7h3M4 17h3M11 17h9"/><circle cx="15" cy="7" r="2.2"/><circle cx="9" cy="17" r="2.2"/>',
  heart: '<path d="M12 20s-7.5-4.6-7.5-10.2A4.2 4.2 0 0 1 12 7.3a4.2 4.2 0 0 1 7.5 2.5C19.5 15.4 12 20 12 20z"/>',
  check: '<path d="M5 12.5l4.6 4.6L19.2 7.4"/>',
  chevR: '<path d="M9.5 5.5l6.5 6.5-6.5 6.5"/>',
  chevL: '<path d="M14.5 5.5L8 12l6.5 6.5"/>',
  info: '<circle cx="12" cy="12" r="8.6"/><path d="M12 11v5.4M12 7.7v.2"/>',
  list: '<path d="M9 6.5h11M9 12h11M9 17.5h11M4.5 6.5h.01M4.5 12h.01M4.5 17.5h.01"/>',
  speed: '<path d="M4.2 17a8.2 8.2 0 1 1 15.6 0"/><path d="M12 13.4l4.2-4.2"/><circle cx="12" cy="14" r="1.2"/>',
  route: '<path d="M4.5 9.5a11 11 0 0 1 15 0M7.4 12.6a6.6 6.6 0 0 1 9.2 0"/><circle cx="12" cy="16.6" r="1.6"/>',
  hd: '<rect x="3" y="5.5" width="18" height="13" rx="3"/><path d="M7.2 9.5v5M10.2 9.5v5M7.2 12h3M13.4 9.5v5h1.6a2.5 2.5 0 0 0 0-5z"/>',
  cc: '<rect x="3" y="5.5" width="18" height="13" rx="3"/><path d="M7 13h4M13 13h4M7 15.8h6"/>',
  back10: '<path d="M4.4 12.5a7.6 7.6 0 1 0 2.4-6"/><path d="M6.3 3.4v3.5h3.5"/>',
  fwd10: '<path d="M19.6 12.5a7.6 7.6 0 1 1-2.4-6"/><path d="M17.7 3.4v3.5h-3.5"/>',
  tv: '<rect x="3" y="7" width="18" height="12.5" rx="3"/><path d="M8.5 3.5L12 7l3.5-3.5"/>',
  home: '<path d="M4 10.8l8-6.6 8 6.6V19a1 1 0 0 1-1 1h-4.4v-5.6H9.4V20H5a1 1 0 0 1-1-1z"/>',
  grid: '<rect x="4" y="4" width="6.5" height="6.5" rx="1.8"/><rect x="13.5" y="4" width="6.5" height="6.5" rx="1.8"/><rect x="4" y="13.5" width="6.5" height="6.5" rx="1.8"/><rect x="13.5" y="13.5" width="6.5" height="6.5" rx="1.8"/>',
  user: '<circle cx="12" cy="8.4" r="3.8"/><path d="M4.6 20c1.3-3.8 4.2-5.6 7.4-5.6s6.1 1.8 7.4 5.6"/>',
  refresh: '<path d="M19.5 12a7.5 7.5 0 1 1-2.2-5.3"/><path d="M19.5 4.5v4.2h-4.2"/>',
  plus: '<path d="M12 5v14M5 12h14"/>',
  filter: '<path d="M4 6.5h16M7 12h10M10 17.5h4"/>',
  link: '<path d="M10 14a4 4 0 0 0 5.7 0l3-3a4 4 0 0 0-5.7-5.7l-1 1"/><path d="M14 10a4 4 0 0 0-5.7 0l-3 3a4 4 0 0 0 5.7 5.7l1-1"/>',
  playc: '<circle cx="12" cy="12" r="8.6"/><path d="M10.2 8.8v6.4l5-3.2z"/>',
  drop: '<path d="M12 3.5s6.5 7 6.5 11.2a6.5 6.5 0 0 1-13 0C5.5 10.5 12 3.5 12 3.5z"/>',
  del: '<path d="M9 6h10a1.5 1.5 0 0 1 1.5 1.5v9A1.5 1.5 0 0 1 19 18H9l-5.5-6z"/><path d="M12 9.6l4 4.8M16 9.6l-4 4.8"/>',
  star: '<path d="M12 3.8l2.5 5.3 5.7.7-4.2 3.9 1.1 5.6L12 16.5l-5.1 2.8 1.1-5.6-4.2-3.9 5.7-.7z"/>',
  phone: '<rect x="7" y="3" width="10" height="18" rx="2.6"/><path d="M11 17.5h2"/>',
  warn: '<path d="M12 4l9 15.5H3z"/><path d="M12 10v4M12 16.8v.1"/>',
  mic: '<rect x="9" y="3.5" width="6" height="11" rx="3"/><path d="M5.6 11.5a6.4 6.4 0 0 0 12.8 0M12 18v2.6"/>',
  more: '<circle cx="6" cy="12" r="1.3"/><circle cx="12" cy="12" r="1.3"/><circle cx="18" cy="12" r="1.3"/>',
  trash: '<path d="M5 7h14M10 7V5h4v2M7 7l1 12.5h8L17 7"/>',
};
const icon = (n, cls = '') => `<svg class="icon ${cls}" viewBox="0 0 24 24" aria-hidden="true">${ICONS[n]}</svg>`;
const PLAY_DROP = '<svg viewBox="0 0 24 24"><path d="M7 4.5v15l12.5-7.5z"/></svg>';

/* ─────────────── 数据 ─────────────── */
const IMG = {
  mountain: 'assets/hero.jpg', wide: 'assets/hero-wide.jpg', cosmos: 'assets/cosmos.jpg', city: 'assets/city.jpg',
  ocean: 'assets/ocean.jpg', forest: 'assets/forest.jpg', space: 'assets/space.jpg',
};
const T = [
  { id: 'qjqs', title: '寂静群山', py: 'jjqs', poster: 'mountain', pp: '50% 62%', bd: 'wide', bp: '50% 50%', type: '电影', genre: '剧情 / 冒险', year: 2026, region: '中国大陆', score: 8.7, len: 128, eps: 0,
    desc: '一位摄影师重返故乡，在寻找旧日足迹的途中，遇见守护山林的人们。远山沉默，却记得每一次告别与重逢。', dir: '林川', cast: '周野 / 陈静 / 赵一' },
  { id: 'xhlx', title: '星海来信', py: 'xhlx', poster: 'cosmos', pp: '50% 50%', bd: 'cosmos', bp: '50% 40%', type: '剧集', genre: '科幻 / 爱情', year: 2026, region: '中国大陆', score: 8.9, len: 46, eps: 12,
    desc: '深空观测站收到一封寄自四十年前的信。年轻的天文学家必须在信号消失之前，读懂写信人留下的最后坐标。', dir: '许南', cast: '沈遥 / 顾辰 / 白露' },
  { id: 'ycmz', title: '夜城迷踪', py: 'ycmz', poster: 'city', pp: '50% 40%', bd: 'city', bp: '50% 35%', type: '剧集', genre: '悬疑 / 犯罪', year: 2025, region: '中国香港', score: 8.4, len: 44, eps: 24,
    desc: '一场暴雨夜的失踪案，把三个互不相识的人拉进同一座城市的阴影里。每一扇亮着的窗，都可能藏着线索。', dir: '梁启', cast: '何朗 / 苏曼 / 陆衡' },
  { id: 'lsba', title: '蓝色彼岸', py: 'lsba', poster: 'ocean', pp: '50% 50%', bd: 'ocean', bp: '50% 55%', type: '剧集', genre: '剧情 / 家庭', year: 2025, region: '中国台湾', score: 8.2, len: 50, eps: 8,
    desc: '海边小镇的灯塔即将停用。守塔人的女儿回到故乡，想在最后一个夏天，把父亲没讲完的故事讲完。', dir: '吴禾', cast: '林夏 / 陈默' },
  { id: 'ljxw', title: '林间小屋', py: 'ljxw', poster: 'forest', pp: '50% 50%', bd: 'forest', bp: '50% 60%', type: '电影', genre: '治愈 / 家庭', year: 2024, region: '日本', score: 8.0, len: 104, eps: 0,
    desc: '城市里失眠的插画师，租下森林深处一间旧木屋。四季更替之间，她慢慢学会和自己相处。', dir: '森田遥', cast: '小野葵 / 藤井海' },
  { id: 'cfgd', title: '重返轨道', py: 'cfgd', poster: 'space', pp: '38% 50%', bd: 'space', bp: '50% 50%', type: '电影', genre: '科幻 / 冒险', year: 2026, region: '美国', score: 8.5, len: 141, eps: 0,
    desc: '空间站失联后的第七十二小时，唯一留守的工程师决定手动点火，把整座站推回能被地球看见的轨道。', dir: 'Ada Lowe', cast: 'Ray Hart / Mina Cole' },
  { id: 'fqzd', fx: 'sepia(.45) saturate(1.5) hue-rotate(-18deg)', title: '风起之地', py: 'fqzd', poster: 'wide', pp: '68% 50%', bd: 'wide', bp: '20% 50%', type: '纪录', genre: '自然 / 人文', year: 2025, region: '中国大陆', score: 9.1, len: 52, eps: 6,
    desc: '从高原到海岸，跟随六阵季风走完一年。风经过的地方，人们如何种地、迁徙、建造与告别。', dir: '乔岳', cast: '旁白 韩青' },
  { id: 'skhs', fx: 'hue-rotate(55deg) saturate(1.25)', title: '深空回声', py: 'skhs', poster: 'cosmos', pp: '18% 82%', bd: 'cosmos', bp: '20% 80%', type: '纪录', genre: '科学', year: 2026, region: '英国', score: 9.0, len: 48, eps: 5,
    desc: '射电望远镜接收到的每一段噪声，都是宇宙早期留下的回声。五集带你听懂它们。', dir: 'Iris Kemp', cast: '旁白 Leo Marsh' },
  { id: 'cxzx', fx: 'hue-rotate(-28deg) saturate(1.2) brightness(.92)', title: '潮汐之下', py: 'cxzx', poster: 'ocean', pp: '82% 72%', bd: 'ocean', bp: '80% 70%', type: '纪录', genre: '海洋', year: 2024, region: '澳大利亚', score: 8.8, len: 50, eps: 4,
    desc: '月亮每天两次牵动海面。潮水退去的几个小时里，礁石之间藏着另一个完整的世界。', dir: 'Noah Reid', cast: '旁白 Ella Moss' },
  { id: 'bycs', fx: 'hue-rotate(150deg) saturate(1.35)', title: '不夜城市', py: 'bycs', poster: 'city', pp: '82% 72%', bd: 'city', bp: '80% 70%', type: '综艺', genre: '真人秀', year: 2026, region: '中国大陆', score: 7.6, len: 90, eps: 10,
    desc: '六位素人在凌晨的城市里接力完成任务，看见白天看不见的人与工作。', dir: '叶舟', cast: '常驻 阿森 / 小禾 / 周游' },
  { id: 'bjlk', fx: 'hue-rotate(-55deg) saturate(.85) brightness(.95)', title: '北境来客', py: 'bjlk', poster: 'forest', pp: '15% 25%', bd: 'forest', bp: '15% 30%', type: '动漫', genre: '奇幻 / 冒险', year: 2025, region: '日本', score: 8.6, len: 24, eps: 120,
    desc: '迷路的少年跟着一只会说话的雪鹿穿过北境森林，去归还一盏不该被点亮的灯。', dir: '高桥凛', cast: '配音 佐藤光 / 森川铃' },
  { id: 'ydxh', fx: 'hue-rotate(190deg) saturate(1.1)', title: '云端信号', py: 'ydxh', poster: 'space', pp: '78% 40%', bd: 'space', bp: '80% 40%', type: '动漫', genre: '科幻', year: 2026, region: '中国大陆', score: 8.3, len: 22, eps: 13,
    desc: '近地轨道上的维修机器人捡到一段来路不明的信号，它决定独自追查信号的主人。', dir: '程野', cast: '配音 夏言 / 秦川' },
];
const byId = id => T.find(t => t.id === id);
const fxOf = it => it && it.fx ? `filter:${it.fx};` : '';

const SOURCES = [
  { name: '云海影视', short: '云', color: '#4b8dff', st: 'ok', note: '线路稳定', ms: 42 },
  { name: '星河影视', short: '星', color: '#8a6bff', st: 'ok', note: '线路稳定', ms: 88 },
  { name: '远山影视', short: '远', color: '#2fb58a', st: 'check', note: '正在检测列表与播放', ms: 0 },
  { name: '极光影视', short: '极', color: '#ff7a59', st: 'bad', note: '播放地址暂时不可用', ms: 0 },
  { name: '荐片', short: '荐', color: '#e2a93b', st: 'local', note: '本机插件，仅 Android 设备可用', ms: 0 },
];

const CHANNELS = [
  { id: 'c1', no: '01', name: '新闻综合', grp: '资讯', img: 'city', pos: '50% 30%', now: '晚间新闻', next: '城市观察', later: '环球速递', st: '19:00', p: .62 },
  { id: 'c2', no: '02', name: '电影频道', grp: '影视', img: 'space', pos: '60% 50%', now: '重返轨道', next: '林间小屋', later: '夜城迷踪 第 1 集', st: '19:30', p: .34 },
  { id: 'c3', no: '03', name: '自然纪录', grp: '纪录', img: 'forest', pos: '50% 60%', now: '风起之地 第 3 集', next: '潮汐之下', later: '深空回声', st: '19:10', p: .71 },
  { id: 'c4', no: '04', name: '海洋探索', grp: '纪录', img: 'ocean', pos: '50% 50%', now: '潮汐之下 第 2 集', next: '蓝色彼岸', later: '深海档案', st: '19:20', p: .45 },
  { id: 'c5', no: '05', name: '都市剧场', grp: '影视', img: 'city', pos: '80% 70%', now: '夜城迷踪 第 7 集', next: '夜城迷踪 第 8 集', later: '不夜城市', st: '19:35', p: .2 },
  { id: 'c6', no: '06', name: '星空频道', grp: '纪录', img: 'cosmos', pos: '50% 50%', now: '深空回声 第 1 集', next: '星海来信 特辑', later: '天文夜话', st: '19:00', p: .83 },
  { id: 'c7', no: '07', name: '旅行地理', grp: '资讯', img: 'wide', pos: '30% 50%', now: '寂静群山 幕后', next: '高原日记', later: '城市漫步', st: '19:15', p: .52 },
  { id: 'c8', no: '08', name: '少儿动画', grp: '影视', img: 'forest', pos: '15% 25%', now: '北境来客 第 12 集', next: '云端信号', later: '晚安故事', st: '19:40', p: .15 },
];

/* ─────────────── 状态 ─────────────── */
const S = {
  featured: null,
  favs: new Set(['xhlx', 'fqzd', 'ljxw']),
  progress: {
    xhlx: { ep: 6, p: .55, ago: '昨天 22:14' }, qjqs: { ep: 1, p: .32, ago: '今天 20:02' },
    ycmz: { ep: 3, p: .41, ago: '周六' }, lsba: { ep: 2, p: .18, ago: '11 月 26 日' }, ljxw: { ep: 1, p: .78, ago: '11 月 22 日' },
  },
  source: '云海影视',
  srcOn: { '云海影视': true, '星河影视': true, '远山影视': true, '极光影视': false, '荐片': false },
  set: { glass: 'std', refract: true, reduce: false, hw: true, speed: '1.0×', autoNext: true, skip: true },
  q: '', recent: ['XHLX', '纪录', 'CFGD'],
  lib: { cat: '全部', sort: '评分最高' },
  liveCh: 'c2', liveGrp: '全部',
  setSec: 'sources',
};
const reducePref = matchMedia('(prefers-reduced-motion: reduce)').matches;
const isChromium = /Chrome\//.test(navigator.userAgent);
if (reducePref) S.set.reduce = true;

/* ─────────────── 工具 ─────────────── */
const fmt = s => { s = Math.max(0, Math.round(s)); const h = Math.floor(s / 3600), m = Math.floor(s % 3600 / 60), x = s % 60; const p = n => String(n).padStart(2, '0'); return h ? `${h}:${p(m)}:${p(x)}` : `${p(m)}:${p(x)}`; };
const durOf = it => (it.len || 45) * 60;
const progLabel = it => { const pr = S.progress[it.id]; if (!pr) return ''; const left = Math.round(it.len * (1 - pr.p)); return it.eps ? `第 ${pr.ep} 集  剩 ${left} 分钟` : `剩 ${left} 分钟`; };
const metaHtml = it => `<div class="meta"><span class="score">${icon('star', 'fill')}<b>${it.score}</b></span><span>${it.year}</span><span>${it.genre}</span><span>${it.eps ? `全 ${it.eps} 集` : `${it.len} 分钟`}</span><span class="pill">4K</span></div>`;

let SCALE = 1;
function fit() { SCALE = Math.min(innerWidth / 1920, innerHeight / 1080); stage.style.transform = `translate(-50%,-50%) scale(${SCALE})`; }
addEventListener('resize', fit); fit();
function sRect(el) { const r = el.getBoundingClientRect(), s = stage.getBoundingClientRect(); return { x: (r.left - s.left) / SCALE, y: (r.top - s.top) / SCALE, w: r.width / SCALE, h: r.height / SCALE }; }

function applyMotion() {
  stage.classList.toggle('reduce', S.set.reduce);
  gsap.globalTimeline.timeScale(S.set.reduce ? 40 : 1);
}
function applyGlass() {
  stage.dataset.glass = S.set.glass;
  stage.classList.toggle('refract', S.set.refract && isChromium);
}

/* ─────────────── 液态折射位移贴图 ─────────────── */
function buildRefractionMap() {
  const N = 256, c = document.createElement('canvas'); c.width = c.height = N;
  const ctx = c.getContext('2d'), im = ctx.createImageData(N, N), d = im.data;
  const bandX = .16, bandY = .42; // 胶囊形状：横向边缘窄、纵向边缘宽
  for (let y = 0; y < N; y++) for (let x = 0; x < N; x++) {
    const nx = (x + .5) / N * 2 - 1, ny = (y + .5) / N * 2 - 1;
    const ex = 1 - Math.abs(nx), ey = 1 - Math.abs(ny);
    const fx = ex < bandX ? (1 - ex / bandX) ** 2.2 : 0;
    const fy = ey < bandY ? (1 - ey / bandY) ** 2.2 : 0;
    const i = (y * N + x) * 4;
    d[i] = 128 + Math.sign(nx) * fx * 127;
    d[i + 1] = 128 + Math.sign(ny) * fy * 127;
    d[i + 2] = 128; d[i + 3] = 255;
  }
  ctx.putImageData(im, 0, 0);
  const url = c.toDataURL();
  $$('.lg-map').forEach(fe => { fe.setAttribute('href', url); fe.setAttributeNS('http://www.w3.org/1999/xlink', 'xlink:href', url); });
}

/* ─────────────── 背景图层 ─────────────── */
let bdCur = null, bdTimer = 0;
function setBackdrop(src, { pos = '50% 50%', instant = false, fx = '' } = {}) {
  clearTimeout(bdTimer);
  const run = () => {
    if (bdCur && bdCur.dataset.key === src + pos + fx) return;
    const img = new Image();
    img.className = 'bd'; img.src = src; img.dataset.key = src + pos + fx; img.style.objectPosition = pos; img.style.setProperty('--fx', fx || 'saturate(1)'); img.alt = '';
    const old = bdCur; bdCur = img;
    const show = () => {
      if (bdCur !== img) return;
      bdEl.append(img);
      gsap.fromTo(img, { opacity: 0, scale: 1.07 }, {
        opacity: 1, scale: 1, duration: instant ? 0 : 1.1, ease: 'power2.out',
        onComplete: () => { $$('.bd', bdEl).forEach(o => { if (o !== img) { gsap.killTweensOf(o); o.remove(); } }); },
      });
      if (!S.set.reduce) gsap.to(img, { scale: 1.05, xPercent: -1.2, duration: 26, ease: 'sine.inOut', yoyo: true, repeat: -1, delay: 1.2 });
    };
    (img.decode ? img.decode() : Promise.resolve()).then(show, show);
  };
  instant ? run() : (bdTimer = setTimeout(run, 150));
}
const setMode = m => { stage.dataset.bd = m; };

/* ─────────────── 焦点引擎 ─────────────── */
const F = { cur: null, mem: {} };
let pointerMode = false;

function scopeRoot() { return M.open ? M.box : stage; }
function isVisible(el) {
  if (!el.getClientRects().length) return false;
  if (ornWrap.dataset.hidden === '1' && ornWrap.contains(el)) return false;
  if (el.closest('[inert]')) return false;
  const cs = getComputedStyle(el);
  return cs.visibility !== 'hidden';
}
function focusables() {
  const root = scopeRoot();
  return $$('[data-f]', root).filter(el => !(root === stage && layerEl.contains(el)) && isVisible(el));
}
function rectOf(el) { const r = el.getBoundingClientRect(); return { l: r.left / SCALE, t: r.top / SCALE, r: r.right / SCALE, b: r.bottom / SCALE, cx: (r.left + r.width / 2) / SCALE, cy: (r.top + r.height / 2) / SCALE }; }

function focus(el, opt = {}) {
  if (!el) return;
  if (el === F.cur) { if (!opt.pointer) ensureVisible(el, opt.instant); return; }
  const prev = F.cur;
  prev && prev.classList.remove('is-f');
  F.cur = el; el.classList.add('is-f');
  if (el.dataset.g) F.mem[el.dataset.g] = el;
  if (!opt.pointer) ensureVisible(el, opt.instant);
  if (el.classList.contains('card')) cardArrive(el, opt.dir);
  ornSync();
  page && page.onFocus && page.onFocus(el, opt);
  if (el.dataset.dwell && !opt.pointer && !opt.instant) dwell(el);
}

function move(dir) {
  pointerMode = false;
  const cur = F.cur;
  if (!cur || !cur.isConnected || (M.open && !M.box.contains(cur))) { focusDefault(); return; }
  if (!M.open && page && page.onMove && page.onMove(dir, cur)) return;
  const best = pick(dir, cur);
  if (!best) { bump(cur, dir); return; }
  focus(best, { dir });
}

function pick(dir, cur, list) {
  const a = rectOf(cur), horiz = dir === 'left' || dir === 'right';
  let best = null, bestScore = Infinity;
  for (const el of (list || focusables())) {
    if (el === cur) continue;
    const b = rectOf(el);
    let main, cross;
    if (dir === 'right') { if (b.cx <= a.cx + 2 || b.l < a.l + 4) continue; main = b.l - a.r; }
    if (dir === 'left') { if (b.cx >= a.cx - 2 || b.r > a.r - 4) continue; main = a.l - b.r; }
    if (dir === 'down') { if (b.cy <= a.cy + 2 || b.t < a.t + 4) continue; main = b.t - a.b; }
    if (dir === 'up') { if (b.cy >= a.cy - 2 || b.b > a.b - 4) continue; main = a.t - b.b; }
    if (horiz) {
      // 左右只在同一行里走；只有跨进另一个区域（不同分组，如侧栏 → 内容）时才允许上下错开一点
      cross = Math.max(0, Math.max(a.t, b.t) - Math.min(a.b, b.b));
      if (cross > 0 && (cross > 140 || !el.dataset.g || el.dataset.g === cur.dataset.g)) continue;
    } else {
      cross = Math.abs(b.cx - a.cx);
    }
    const score = horiz ? Math.max(0, main) + cross * 5 + Math.abs(b.cy - a.cy) * .2 : Math.max(0, main) * 3 + cross * .5;
    if (score < bestScore) { bestScore = score; best = el; }
  }
  if (best && best.dataset.g && best.dataset.g !== cur.dataset.g) {
    const m = F.mem[best.dataset.g];
    if (m && m.isConnected && isVisible(m)) best = m;
  }
  return best;
}

function nearestX(cur, list) {
  const cx = rectOf(cur).cx;
  return list.reduce((best, el) => (!best || Math.abs(rectOf(el).cx - cx) < Math.abs(rectOf(best).cx - cx) ? el : best), null);
}
function focusDefault() {
  const root = M.open ? M.box : view;
  focus($('[data-init]', root) || $('[data-f]', root), { instant: true });
}

/* 边界回弹：到头时元素向该方向轻推后弹回 */
function bump(el, dir) {
  if (S.set.reduce) return;
  const d = { left: '-14px 0', right: '14px 0', up: '0 -10px', down: '0 10px' }[dir];
  el.animate([{ translate: '0 0' }, { translate: d, offset: .3 }, { translate: '0 0' }], { duration: 420, easing: 'cubic-bezier(.3,1.5,.5,1)' });
}
function press(el) {
  if (S.set.reduce || !el) return;
  el.animate([{ scale: '1' }, { scale: '.93', offset: .35 }, { scale: '1' }], { duration: 320, easing: 'cubic-bezier(.3,1.4,.5,1)' });
}

/* 卡片惯性：沿进入方向倾斜后回弹 */
function cardArrive(el, dir) {
  const m = $('.media', el);
  if (!m || S.set.reduce || !dir) return;
  const a = { right: ['y', -10], left: ['y', 10], down: ['x', 8], up: ['x', -8] }[dir];
  m.animate([
    { rotate: `${a[0]} ${a[1]}deg` }, { rotate: `${a[0]} ${-a[1] * .35}deg`, offset: .45 },
    { rotate: `${a[0]} ${a[1] * .1}deg`, offset: .75 }, { rotate: `${a[0]} 0deg` },
  ], { duration: 950, easing: 'cubic-bezier(.2,.8,.2,1)' });
  const gx = { right: '15%', left: '85%', down: '50%', up: '50%' }[dir], gy = { down: '0%', up: '100%' }[dir] || '10%';
  m.style.setProperty('--gx', gx); m.style.setProperty('--gy', gy);
}

/* 停留切换（标签 / 分段控件） */
let dwellT = 0;
function dwell(el) {
  clearTimeout(dwellT);
  dwellT = setTimeout(() => { if (F.cur === el && !pointerMode) activate(el, true); }, 400);
}

function ensureVisible(el, instant) {
  const track = el.closest('.track');
  if (track) hscroll(track, el, instant);
  const vs = el.closest('[data-vs]');
  if (vs) vscroll(vs, el, instant);
  page && page.ensure && page.ensure(el, instant);
}
function hscroll(track, el, instant) {
  const W = track.parentElement.offsetWidth, pad = +(track.dataset.pad || 120);
  const x = gsap.getProperty(track, 'x') || 0;
  const l = el.offsetLeft, r = l + el.offsetWidth;
  let nx = x;
  if (l + x < pad) nx = pad - l;
  else if (r + x > W - pad) nx = W - pad - r;
  nx = Math.min(0, nx);
  if (nx !== x) gsap.to(track, { x: nx, duration: instant ? 0 : .7, ease: 'expo.out', overwrite: true });
}
function vscroll(box, el, instant) {
  const inner = box.firstElementChild, H = box.clientHeight;
  const y = gsap.getProperty(inner, 'y') || 0;
  const top = relTop(el, inner);
  const bot = top + el.offsetHeight;
  const pt = +(box.dataset.padt || 60), pb = +(box.dataset.padb || 90);
  let ny = y;
  if (top + y < pt) ny = pt - top;
  else if (bot + y > H - pb) ny = H - pb - bot;
  ny = Math.max(Math.min(0, ny), Math.min(0, H - inner.scrollHeight));
  if (Math.abs(ny - y) > .5) gsap.to(inner, { y: ny, duration: instant ? 0 : .7, ease: 'expo.out', overwrite: true });
}
function relTop(el, anc) { let t = 0, n = el; while (n && n !== anc) { t += n.offsetTop; n = n.offsetParent; } return t; }

function activate(el, fromDwell) {
  if (!el) return;
  const a = el.dataset.act;
  if (!a) return;
  if (!fromDwell) press(el);
  const [name, ...args] = a.split(':');
  const fn = (page && page.act && page.act[name]) || ACT[name];
  fn && fn(el, ...args);
}

/* ─────────────── 顶部玻璃水滴（导航） ─────────────── */
const NAV = [{ k: 'home', t: '首页' }, { k: 'library', t: '片库' }, { k: 'live', t: '直播' }, { k: 'mine', t: '我的' }];
const ROUTE_NAME = { home: '首页', library: '片库', live: '直播', mine: '我的', search: '搜索', settings: '设置' };
let ornOpen = false;

function ornBuild() {
  orn.innerHTML = `
    <button class="orn-mini" data-f data-k="nav-mini" aria-label="打开导航"><span class="drop">${PLAY_DROP}</span><span class="mini-t">首页</span></button>
    <div class="orn-full">
      <span class="drop" style="margin:0 10px 0 4px">${PLAY_DROP}</span>
      <div class="tabs"><i class="lens"></i>${NAV.map(n => `<button class="tab" data-f data-g="nav" data-dwell="1" data-k="tab-${n.k}" data-act="tab:${n.k}">${n.t}</button>`).join('')}</div>
      <span class="sep"></span>
      <button class="round glass" data-f data-g="nav" data-dwell="1" data-k="nav-search" data-act="tab:search" aria-label="搜索">${icon('search')}</button>
      <button class="round glass" data-f data-g="nav" data-dwell="1" data-k="nav-settings" data-act="tab:settings" aria-label="设置">${icon('sliders')}</button>
    </div>`;
}
function ornRoute(name) {
  $('.mini-t', orn).textContent = ROUTE_NAME[name] || '';
  $$('.tab', orn).forEach(t => t.classList.toggle('sel', t.dataset.k === 'tab-' + name));
  $$('.orn .round', orn).forEach(r => r.classList.toggle('here', r.dataset.k === 'nav-' + name));
  const sel = $('.tab.sel', orn) || $(`[data-k="nav-${name}"]`, orn);
  if (sel) F.mem.nav = sel;
  if (ornOpen) placeLens($('.tab.is-f', orn) || $('.tab.sel', orn));
}
function ornSync() {
  const inNav = F.cur && orn.contains(F.cur);
  if (inNav && F.cur.classList.contains('orn-mini')) {
    ornSet(true);
    const t = F.mem.nav && F.mem.nav.isConnected ? F.mem.nav : $('.tab.sel', orn);
    setTimeout(() => focus(t, { instant: true, pointer: pointerMode }), 0);
    return;
  }
  ornSet(!!inNav);
  if (inNav && F.cur.classList.contains('tab')) placeLens(F.cur);
  else if (inNav) placeLens($('.tab.sel', orn));
}
function ornSet(open) {
  if (open === ornOpen) return;
  ornOpen = open;
  const w0 = orn.offsetWidth;
  orn.classList.toggle('open', open);
  const w1 = orn.offsetWidth;
  gsap.killTweensOf(orn);
  gsap.fromTo(orn, { width: w0 }, { width: w1, duration: .72, ease: 'elastic.out(1,.78)', clearProps: 'width' });
  gsap.fromTo(orn, { scaleY: 1, scaleX: 1 }, {
    keyframes: [{ scaleY: open ? .84 : 1.08, scaleX: open ? 1.03 : .97, duration: .14, ease: 'power2.out' }, { scaleY: 1, scaleX: 1, duration: .8, ease: 'elastic.out(1.2,.4)' }],
  });
  const items = open ? $$('.orn-full > *', orn) : [$('.orn-mini', orn)];
  gsap.fromTo(items, { opacity: 0, x: open ? -18 : 10, scale: .88 }, { opacity: 1, x: 0, scale: 1, duration: .5, stagger: .03, ease: 'expo.out', delay: .04, clearProps: 'opacity,transform' });
  if (open) placeLens($('.tab.sel', orn), true);
}
function placeLens(target, instant) {
  const lens = $('.tabs .lens', orn);
  if (!lens) return;
  if (!target || !target.classList.contains('tab')) { gsap.to(lens, { opacity: 0, scale: .6, duration: .3 }); return; }
  slideLens(lens, target, instant);
}
/* 液态透镜：位移的同时被拉伸、压扁，再弹回 */
function slideLens(lens, target, instant) {
  const x = target.offsetLeft, w = target.offsetWidth;
  const cx = gsap.getProperty(lens, 'x'), dist = Math.abs(x - cx);
  if (instant || S.set.reduce) { gsap.set(lens, { x, width: w, opacity: 1, scale: 1 }); return; }
  gsap.to(lens, { x, width: w, opacity: 1, duration: .64, ease: 'expo.out', overwrite: 'auto' });
  if (dist > 4) {
    gsap.fromTo(lens, { scaleY: 1, scaleX: 1 }, {
      keyframes: [{ scaleY: .78, scaleX: 1 + Math.min(dist / 500, .3), duration: .16, ease: 'power2.out' }, { scaleY: 1, scaleX: 1, duration: .8, ease: 'elastic.out(1,.42)' }],
    });
  } else gsap.to(lens, { scale: 1, duration: .3 });
}
function navShow(show) {
  const hidden = ornWrap.dataset.hidden === '1';
  if (show === !hidden) return;
  ornWrap.dataset.hidden = show ? '0' : '1';
  gsap.to(orn, show
    ? { y: 0, scale: 1, opacity: 1, duration: .7, ease: 'elastic.out(1,.7)', delay: .15 }
    : { y: -40, scale: .5, opacity: 0, duration: .35, ease: 'power2.in' });
}

/* ─────────────── 浮层：从触发按钮“长”出来 ─────────────── */
const M = { open: false };
function openLayer({ html, kind = 'sheet', from = null, w = 820, onClose = null }) {
  if (M.open) closeLayer(true);
  layerEl.innerHTML = '';
  layerEl.classList.add('on');
  const dim = document.createElement('div'); dim.className = 'dim';
  const box = document.createElement('div'); box.className = `${kind} glass dark`;
  box.innerHTML = `<div class="content">${html}</div>`;
  layerEl.append(dim, box);
  Object.assign(M, { open: true, box, dim, from, prev: F.cur, onClose, kind });
  dim.addEventListener('click', () => closeLayer());
  gsap.to(dim, { opacity: 1, duration: .45, ease: 'power2.out' });
  const content = box.firstElementChild;
  if (kind === 'sheet') {
    box.style.width = w + 'px';
    const bh = box.offsetHeight, tx = (1920 - w) / 2, ty = Math.max(60, (1080 - bh) / 2);
    gsap.set(box, { x: tx, y: ty });
    if (from && !S.set.reduce) {
      const r = sRect(from);
      gsap.from(box, { x: r.x, y: r.y, scaleX: r.w / w, scaleY: r.h / bh, duration: .66, ease: 'expo.out' });
      gsap.from(box, { borderRadius: Math.min(r.h / 2, 40), duration: .66, ease: 'expo.out' });
    } else gsap.from(box, { y: ty + 60, scale: .94, opacity: 0, duration: .55, ease: 'expo.out' });
    gsap.from(content, { opacity: 0, y: 14, duration: .45, delay: .16, ease: 'expo.out' });
  } else {
    gsap.from(box, { x: 640, duration: .7, ease: 'expo.out' });
    gsap.from($$('[data-f], h2', content), { opacity: 0, x: 40, duration: .55, stagger: .03, delay: .1, ease: 'expo.out' });
  }
  const first = $('[data-init]', box) || $('[data-f]', box);
  focus(first, { instant: true });
}
function closeLayer(instant) {
  if (!M.open) return;
  const { box, dim, from, prev, kind, onClose } = M;
  M.open = false;
  const done = () => { box.remove(); dim.remove(); if (!M.open) layerEl.classList.remove('on'); };
  if (instant) done();
  else {
    if (kind === 'sheet' && from && from.isConnected && !S.set.reduce) {
      const r = sRect(from), bw = box.offsetWidth, bh = box.offsetHeight;
      gsap.to(box.firstElementChild, { opacity: 0, duration: .12 });
      gsap.to(box, { x: r.x, y: r.y, scaleX: r.w / bw, scaleY: r.h / bh, opacity: 0, duration: .48, ease: 'expo.inOut' });
    } else if (kind === 'drawer') gsap.to(box, { x: 640, duration: .45, ease: 'expo.in' });
    else gsap.to(box, { opacity: 0, scale: .95, duration: .3 });
    gsap.to(dim, { opacity: 0, duration: .4, delay: .08, onComplete: done });
  }
  if (prev && prev.isConnected) focus(prev, { instant: true }); else focusDefault();
  onClose && onClose();
}

/* ─────────────── Toast：小水滴展开成胶囊 ─────────────── */
let toastTl = null;
function toast(msg, ic = 'check', tone = 'ok') {
  toastTl && toastTl.kill();
  toastEl.innerHTML = `<span class="ti ${tone}">${icon(ic)}</span><span class="tt">${esc(msg)}</span>`;
  const tt = $('.tt', toastEl);
  gsap.set(toastEl, { width: 'auto', opacity: 1 });
  const full = toastEl.offsetWidth;
  toastTl = gsap.timeline()
    .fromTo(toastEl, { width: 76, opacity: 0, y: -30, scale: .4 }, { opacity: 1, y: 0, scale: 1, duration: .45, ease: 'back.out(2.2)' })
    .to(toastEl, { width: full, duration: .6, ease: 'elastic.out(1,.75)' }, '-=.15')
    .fromTo(tt, { opacity: 0, x: -10 }, { opacity: 1, x: 0, duration: .35 }, '-=.5')
    .to(tt, { opacity: 0, duration: .2 }, '+=2.2')
    .to(toastEl, { width: 76, duration: .35, ease: 'power3.in' }, '-=.05')
    .to(toastEl, { opacity: 0, scale: .4, y: -20, duration: .3, ease: 'power2.in' });
}

/* ─────────────── 共享元素：卡片放大成整屏 ─────────────── */
function flyFrom(el, src, pos, then, fx = '') {
  const img = el && $('img', el);
  if (!img || S.set.reduce) { then(false); return; }
  const r = sRect(img);
  const fly = document.createElement('div');
  fly.className = 'fly';
  fly.innerHTML = `<img src="${img.getAttribute('src')}" style="object-position:${img.style.objectPosition};filter:${img.style.filter || 'none'}" alt="">`;
  stage.append(fly);
  gsap.set(fly, { x: r.x, y: r.y, width: r.w, height: r.h, borderRadius: 22 });
  gsap.to(fly, {
    x: 0, y: 0, width: 1920, height: 1080, borderRadius: 0, duration: .78, ease: 'expo.inOut',
    onComplete() {
      setBackdrop(src, { pos, fx, instant: true });
      gsap.to(fly, { opacity: 0, duration: .5, delay: .05, onComplete: () => fly.remove() });
    },
  });
  setTimeout(() => then(true), 380);
}

/* ─────────────── 路由 ─────────────── */
let page = null, route = null;
const stack = [];
const ROOTS = ['home', 'library', 'live', 'mine', 'search', 'settings'];

function go(name, params = {}, opts = {}) {
  if (route && route.name === name && JSON.stringify(route.params) === JSON.stringify(params)) return;
  if (ROOTS.includes(name)) stack.length = 0;
  else if (route && !opts.back) stack.push({ name: route.name, params: route.params, k: F.cur && F.cur.dataset.k });
  render(name, params, opts);
}
/* 返回键层级：关浮层 → 页面自己处理（播放器）→ 一级页面先回到顶部导航 → 回首页 → 再按一次退出 */
function back() {
  if (M.open) { closeLayer(); return; }
  if (page && page.onBack && page.onBack()) return;
  if (route && ROOTS.includes(route.name)) { rootBack(); return; }
  leaveRoute();
}
function leaveRoute() {
  const prev = stack.pop();
  if (prev) { render(prev.name, prev.params, { back: true, k: prev.k }); return; }
  go('home', {}, { back: true });
}
let exitArm = 0;
function rootBack() {
  if (!(F.cur && orn.contains(F.cur))) { toTop(); return; }
  if (route.name !== 'home') { go('home', {}, { back: true, keepNav: true }); return; }
  if (Date.now() - exitArm < 2500) { exitApp(); return; }
  exitArm = Date.now();
  toast('再按一次返回键退出 StreamBox', 'chevL', '');
}
/* 回到页面顶部，焦点落在导航的当前分区上 */
function toTop() {
  const pg = view.lastElementChild;
  $$('[data-vs]', pg).forEach(vs => gsap.to(vs.firstElementChild, { y: 0, duration: .7, ease: 'expo.out', overwrite: true }));
  $$('.track', pg).forEach(t => gsap.to(t, { x: 0, duration: .7, ease: 'expo.out', overwrite: true }));
  $$('[data-g]', pg).forEach(e => { delete F.mem[e.dataset.g]; });
  $$('.opt.sel[data-g], .side-item.sel[data-g], .chip.on[data-g]', pg).forEach(o => { F.mem[o.dataset.g] = o; });
  page.toTop && page.toTop(pg);
  const t = $('.tab.sel', orn) || $(`[data-k="nav-${route.name}"]`, orn);
  F.mem.nav = t;
  focus(t);
}
let exited = false;
function exitApp() {
  exited = true;
  const x = document.createElement('div');
  x.className = 'exit';
  x.innerHTML = `<div class="drop">${PLAY_DROP}</div><p>StreamBox 已退出</p><small>原型在这里模拟回到电视桌面，按任意键重新打开</small>`;
  stage.append(x);
  gsap.fromTo(x, { opacity: 0 }, { opacity: 1, duration: .6, ease: 'power2.out' });
  gsap.from($('.drop', x), { scale: 1.6, opacity: 0, duration: .8, ease: 'expo.out' });
}

function render(name, params, opts = {}) {
  const P = PAGES[name];
  const old = view.lastElementChild; // 之前还在淡出的页面已经 inert，当前页总在最后
  page && page.leave && page.leave();
  if (old) {
    const outs = $$('[data-in]', old);
    gsap.to(outs.length ? outs : old, {
      opacity: 0, y: opts.back ? 24 : -18, duration: .28, ease: 'power2.in', stagger: .015,
      onComplete: () => old.remove(),
    });
    old.inert = true;
    if (opts.cut) [...view.children].forEach(c => { gsap.killTweensOf(c); gsap.killTweensOf($$('[data-in]', c)); c.remove(); });
  }
  const el = document.createElement('section');
  el.className = 'page page-' + name;
  el.innerHTML = P.html(params);
  view.append(el);
  page = P; route = { name, params };
  stage.dataset.page = name;
  setMode(P.bd || 'soft');
  navShow(P.nav !== false);
  ornRoute(name);
  F.cur && F.cur.classList.remove('is-f');
  F.cur = null;
  P.mount && P.mount(el, params, opts);
  // 分段控件：从别处进入时先落在已选项，避免路过时误切换
  $$('.opt.sel[data-g], .side-item.sel[data-g], .chip.on[data-g]', el).forEach(o => { F.mem[o.dataset.g] = o; });
  if (!opts.noEnter) enter(el, opts.morph ? .5 : (old ? .16 : 0));
  const keepNav = opts.keepNav && $(`[data-k="tab-${name}"]`, orn) ? $(`[data-k="tab-${name}"]`, orn) : null;
  const target = keepNav || (opts.k && $(`[data-k="${CSS.escape(opts.k)}"]`, el)) || $('[data-init]', el) || $('[data-f]', el);
  focus(target, { instant: true, pointer: !!keepNav });
}
function enter(el, delay = 0) {
  const ins = $$('[data-in]', el);
  gsap.fromTo(ins, { opacity: 0, y: 34 }, { opacity: 1, y: 0, duration: .85, ease: 'expo.out', stagger: .06, delay, clearProps: 'opacity,transform' });
}

/* ─────────────── 公共动作 ─────────────── */
const ACT = {
  tab(el, k) { go(k, {}, { keepNav: true }); },
  go(el, k) { go(k); },
  detail(el, id) { const it = byId(id); flyFrom(el, IMG[it.bd], it.bp, flew => go('detail', { id }, { morph: flew }), it.fx); },
  play(el, id, ep) { startPlayer(el, id, ep ? +ep : undefined); },
  resume(el, id) { startPlayer(el, id); },
  fav(el, id) { toggleFav(el, id); },
};
function startPlayer(el, id, ep) {
  const it = byId(id);
  const p = S.progress[it.id];
  const e = ep || (p ? p.ep : 1);
  flyFrom(el && el.classList.contains('card') ? el : null, IMG[it.bd], it.bp, () => go('player', { id, ep: e }), it.fx);
}
function toggleFav(el, id) {
  const on = !S.favs.has(id);
  on ? S.favs.add(id) : S.favs.delete(id);
  if (el) {
    el.classList.toggle('faved', on);
    const ic = $('svg', el);
    if (ic) {
      ic.classList.toggle('fill', on);
      if (!S.set.reduce) gsap.fromTo(ic, { scale: on ? .3 : 1.3 }, { scale: 1, duration: .7, ease: 'elastic.out(1.3,.4)' });
    }
    const lbl = $('.lbl', el); if (lbl) lbl.textContent = on ? '已收藏' : '收藏';
  }
  toast(on ? '已加入收藏' : '已从收藏移除', 'heart', on ? 'ok' : '');
}

/* ─────────────── 卡片 ─────────────── */
function card(it, { kind = 'poster', g, k, cap = false, act } = {}) {
  const src = kind === 'wide' ? IMG[it.bd] : IMG[it.poster];
  const pos = kind === 'wide' ? it.bp : it.pp;
  const pr = S.progress[it.id];
  return `<button class="card ${kind}" data-f data-g="${g}" data-k="${k}" data-id="${it.id}" data-act="${act || 'detail:' + it.id}" aria-label="${esc(it.title)}">
    <div class="media"><img src="${src}" style="object-position:${pos};${fxOf(it)}" alt="" decoding="async">${kind === 'poster' ? `<span class="ptitle">${esc(it.title)}<small>${it.type}  ${it.year}</small></span>` : ''}<span class="glare"></span><span class="sheen"></span>
      ${kind === 'wide' && pr ? `<div class="label glass"><span>${progLabel(it)}</span><span class="bar"><i style="width:${pr.p * 100}%"></i></span></div>` : ''}
    </div>${cap ? `<span class="cap">${esc(it.title)}</span>` : ''}</button>`;
}

/* ═══════════════ 页面 ═══════════════ */

/* 首页：焦点在哪部片子，舞台就属于哪部片子 */
const SHELVES = () => [
  { t: '继续观看', sub: `${Object.keys(S.progress).length} 部`, kind: 'wide', items: Object.keys(S.progress).map(byId), act: 'resume' },
  { t: '本周精选', sub: '按评分', items: [...T].sort((a, b) => b.score - a.score).slice(0, 10) },
  { t: '热播剧集', items: T.filter(t => t.type === '剧集' || t.type === '动漫') },
  { t: '纪录与自然', items: T.filter(t => t.type === '纪录') },
  { t: '电影', items: T.filter(t => t.type === '电影') },
];
function featureInner(it) {
  return `<div class="kicker">${icon(it.type === '电影' ? 'playc' : 'list')}<span>${it.type}</span><span>${it.region}</span></div>
    <h1>${esc(it.title)}</h1>${metaHtml(it)}<p class="desc">${esc(it.desc)}</p>`;
}
const home = {
  bd: 'crisp',
  html() {
    const f = S.featured || T[0];
    const shelves = SHELVES();
    return `
      <div class="feature" data-in>
        <div class="swap" id="fSwap">${featureInner(f)}</div>
        <div class="actions">
          <button class="btn primary glass" data-f data-g="hero" data-k="h-play" data-init data-act="playF">${icon('play', 'fill')}<span id="fPlay">${S.progress[f.id] ? '继续播放' : '播放'}</span></button>
          <button class="btn glass" data-f data-g="hero" data-k="h-info" data-act="infoF">${icon('info')}详情</button>
          <button class="round glass ${S.favs.has(f.id) ? 'faved' : ''}" id="fFav" data-f data-g="hero" data-k="h-fav" data-act="favF" aria-label="收藏">${icon('heart', S.favs.has(f.id) ? 'fill' : '')}</button>
        </div>
      </div>
      <div class="shelves" id="shelves">
        ${shelves.map((s, i) => `
          <section class="shelf ${i === 0 ? 'cur' : ''}" data-i="${i}" data-in>
            <h2>${s.t}${s.sub ? `<small>${s.sub}</small>` : ''}</h2>
            <div class="track-clip"><div class="track">${s.items.map(it => card(it, { kind: s.kind || 'poster', g: 'sh' + i, k: `sh${i}-${it.id}`, act: s.act ? `${s.act}:${it.id}` : null })).join('')}</div></div>
          </section>`).join('')}
      </div>`;
  },
  mount(el) {
    $$('.shelf:not([data-i="0"]) .card.poster', el).forEach(c => { c.style.width = '190px'; c.style.height = '285px'; });
    const f = S.featured || T[0];
    S.featured = f;
    setBackdrop(IMG[f.bd], { fx: f.fx, pos: f.bp, instant: !bdCur });
  },
  onFocus(el) {
    const id = el.dataset.id;
    if (id) setFeatured(byId(id));
  },
  onMove(dir, cur) {
    if (dir !== 'up' && dir !== 'down') return false;
    const sh = cur.closest('.shelf');
    const inHero = !!cur.closest('.feature');
    if (!sh && !inHero) return false;
    const pg = view.lastElementChild;
    const n = $$('.shelf', pg).length;
    let i;
    if (inHero) { if (dir === 'up') return false; i = 0; } else i = +sh.dataset.i + (dir === 'down' ? 1 : -1);
    if (i >= n) { bump(cur, dir); return true; }
    if (i === -1) { focus(F.mem.hero && F.mem.hero.isConnected ? F.mem.hero : $('[data-k="h-play"]', pg), { dir }); return true; }
    const m = F.mem['sh' + i];
    focus(m && m.isConnected ? m : nearestX(cur, $$(`.shelf[data-i="${i}"] .card`, pg)), { dir });
    return true;
  },
  ensure(el, instant) {
    const sh = el.closest('.shelf');
    const pageEl = el.closest('.page');
    if (!pageEl || !pageEl.contains($('#shelves', pageEl))) return;
    const wrap = $('#shelves', pageEl);
    const i = sh ? +sh.dataset.i : 0;
    const shelfEl = $(`.shelf[data-i="${i}"]`, wrap);
    gsap.to(wrap, { y: -shelfEl.offsetTop, duration: instant ? 0 : .8, ease: 'expo.out', overwrite: true });
    $$('.shelf', wrap).forEach(s => { s.classList.toggle('past', +s.dataset.i < i); s.classList.toggle('cur', +s.dataset.i === i); });
  },
  toTop(pg) {
    const c = $('.shelf[data-i="0"] .card', pg);
    if (c) home.ensure(c);
    F.mem.hero = $('[data-k="h-play"]', pg);
  },
  act: {
    playF(el) { startPlayer(null, S.featured.id); },
    infoF(el) { go('detail', { id: S.featured.id }); },
    favF(el) { toggleFav(el, S.featured.id); },
  },
};
let featT = 0;
function setFeatured(it, instant) {
  if (!it) return;
  clearTimeout(featT);
  featT = setTimeout(() => {
    if (S.featured === it && $('#fSwap h1') && $('#fSwap h1').textContent === it.title) return;
    S.featured = it;
    setBackdrop(IMG[it.bd], { fx: it.fx, pos: it.bp, instant: true });
    const sw = $('#fSwap');
    if (!sw) return;
    const fav = $('#fFav');
    if (fav) { fav.classList.toggle('faved', S.favs.has(it.id)); $('svg', fav).classList.toggle('fill', S.favs.has(it.id)); }
    const pl = $('#fPlay'); if (pl) pl.textContent = S.progress[it.id] ? '继续播放' : '播放';
    gsap.killTweensOf(sw);
    gsap.to(sw, {
      opacity: 0, y: -12, filter: 'blur(10px)', duration: .16, ease: 'power2.in',
      onComplete() { sw.innerHTML = featureInner(it); gsap.fromTo(sw, { opacity: 0, y: 16, filter: 'blur(10px)' }, { opacity: 1, y: 0, filter: 'blur(0px)', duration: .55, ease: 'expo.out' }); },
    });
  }, instant ? 0 : 110);
}

/* 片库 */
const CATS = ['全部', '电影', '剧集', '纪录', '综艺', '动漫'];
const SORTS = ['评分最高', '最新上线', '片名排序'];
function libItems() {
  let a = S.lib.cat === '全部' ? [...T] : T.filter(t => t.type === S.lib.cat);
  if (S.lib.sort === '评分最高') a.sort((x, y) => y.score - x.score);
  if (S.lib.sort === '最新上线') a.sort((x, y) => y.year - x.year);
  if (S.lib.sort === '片名排序') a.sort((x, y) => x.py.localeCompare(y.py));
  return a;
}
function segHtml(opts, sel, g, act, init = true) {
  return `<div class="seg glass lq"><i class="lens"></i>${opts.map(o => `<button class="opt ${o === sel ? 'sel' : ''}" data-f data-g="${g}" data-dwell="1" data-k="${g}-${o}" data-act="${act}:${o}" ${o === sel && init ? 'data-init' : ''}>${o}</button>`).join('')}</div>`;
}
function segSync(seg, target, instant) {
  const lens = $('.lens', seg);
  const t = target && target.classList.contains('opt') ? target : $('.opt.sel', seg);
  slideLens(lens, t, instant);
}
const library = {
  bd: 'soft',
  html() {
    return `
      <div class="lib-head" data-in>
        <h1>片库</h1>
        ${segHtml(CATS, S.lib.cat, 'cat', 'cat')}
        <button class="round glass lq" data-f data-g="cat" data-k="lib-filter" data-act="filter" aria-label="排序">${icon('filter')}</button>
      </div>
      <div class="lib-sum" id="libSum" data-in></div>
      <div class="vscroll" style="top:270px" data-vs data-padt="40" data-padb="120"><div class="inner"><div class="grid" id="libGrid"></div></div></div>`;
  },
  mount(el) { libFill(el, true); segSync($('.seg', el), null, true); },
  onFocus(el) {
    if (el.classList.contains('opt')) segSync(el.closest('.seg'), el);
    else if (el.closest('.lib-head')) segSync($('.lib-head .seg'), null);
    if (el.dataset.id) { const it = byId(el.dataset.id); setBackdrop(IMG[it.poster], { fx: it.fx, pos: it.pp }); }
  },
  act: {
    cat(el, c) {
      if (S.lib.cat === c) return;
      S.lib.cat = c;
      $$('.seg .opt', view.lastElementChild).forEach(o => o.classList.toggle('sel', o.textContent === c));
      libFill(view.lastElementChild, false, el);
    },
    filter(el) {
      openLayer({
        from: el, w: 720,
        html: `<h2>排序方式</h2><p class="lead">片库里的内容会按所选方式重新排列。</p>
          <div class="opt-list">${SORTS.map(s => `<button class="opt-row ${s === S.lib.sort ? 'sel' : ''}" data-f data-act="sort:${s}" ${s === S.lib.sort ? 'data-init' : ''}><span class="main"><span class="t">${s}</span></span><span class="end"><span class="check">${icon('check')}</span></span></button>`).join('')}</div>`,
      });
    },
  },
};
ACT.sort = (el, s) => { S.lib.sort = s; closeLayer(); if (route.name === 'library') libFill(view.lastElementChild, false); toast(`已按${s}排列`, 'filter', ''); };
function libFill(el, instant, origin) {
  const items = libItems();
  const grid = $('#libGrid', el);
  $('#libSum', el).textContent = `${items.length} 部  ${S.lib.sort}`;
  const inner = grid.parentElement;
  gsap.set(inner, { y: 0 });
  grid.innerHTML = items.map(it => card(it, { g: 'lib', k: 'lib-' + it.id, cap: true })).join('');
  delete F.mem.lib;
  if (!instant) {
    gsap.fromTo($$('.card', grid), { opacity: 0, y: 40, scale: .9 }, { opacity: 1, y: 0, scale: 1, duration: .7, ease: 'expo.out', stagger: { each: .035, grid: 'auto', from: 'start' }, clearProps: 'all' });
  }
}

/* 搜索 */
const KEYS = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789'.split('');
function searchResults() {
  const q = S.q.toLowerCase();
  return T.filter(t => t.py.startsWith(q) || t.py.includes(q) || t.title.includes(S.q));
}
const search = {
  bd: 'soft',
  html() {
    // 左侧 6 列网格键盘（字母 + 数字），任意两个键之间最多 10 步；右侧是结果
    return `
      <div class="s-left" data-in>
        <div class="search-field glass">${icon('search')}<span class="q" id="sq"></span><span class="caret"></span><span class="ph" id="sph">片名首字母，如 XHLX</span></div>
        <div class="kbd glass lq">
          ${KEYS.map((k, i) => `<button class="key" data-f data-g="kbd" data-k="key-${k}" data-act="key:${k}" ${i === 0 ? 'data-init' : ''}>${k}</button>`).join('')}
          <button class="key wide" data-f data-g="kbd" data-k="key-clr" data-act="keyClr">清空</button>
          <button class="key wide" data-f data-g="kbd" data-k="key-del" data-act="keyDel">${icon('del')}删除</button>
        </div>
        <p class="voice-tip">${icon('mic')}按住遥控器上的语音键，直接说片名</p>
      </div>
      <div class="search-body" id="sbody" data-in></div>`;
  },
  mount(el) { searchFill(el, true); },
  onKey(e) {
    if (M.open) return false;
    if (/^[a-z0-9]$/i.test(e.key) && !e.metaKey && !e.ctrlKey) { typeKey(e.key.toUpperCase()); return true; }
    if (e.key === 'Backspace' && S.q) { delKey(); return true; }
    return false;
  },
  onFocus(el) { if (el.dataset.id) { const it = byId(el.dataset.id); setBackdrop(IMG[it.poster], { fx: it.fx, pos: it.pp }); } },
  act: {
    key(el, k) { typeKey(k, el); },
    keyDel() { delKey(); },
    keyClr() { if (!S.q) return; S.q = ''; searchFill(view.lastElementChild); },
    hot(el, q) { S.q = q; searchFill(view.lastElementChild); },
  },
};
function typeKey(k, keyEl) {
  if (S.q.length >= 8) { bump(keyEl || F.cur, 'right'); return; }
  S.q += k;
  const kel = keyEl || $(`[data-k="key-${k}"]`);
  if (kel && !S.set.reduce) {
    // 字母从键盘“跳”进输入框
    const r = sRect(kel), q = sRect($('#sq'));
    const g = document.createElement('div');
    g.textContent = k;
    g.style.cssText = 'position:absolute;z-index:70;font-size:34px;font-weight:700;pointer-events:none;';
    stage.append(g);
    gsap.fromTo(g, { x: r.x + r.w / 2 - 10, y: r.y + 8, scale: 1.2 }, { x: q.x + q.w + 4, y: q.y - 4, scale: 1, duration: .38, ease: 'power3.out', onComplete: () => g.remove() });
  }
  setTimeout(() => searchFill(view.lastElementChild), S.set.reduce ? 0 : 300);
}
function delKey() { S.q = S.q.slice(0, -1); searchFill(view.lastElementChild); }
function searchFill(el, instant) {
  if (!el || !$('#sbody', el)) return;
  $('#sq', el).textContent = S.q;
  $('#sph', el).style.display = S.q ? 'none' : '';
  const body = $('#sbody', el);
  if (!S.q) {
    const hot = [...T].sort((a, b) => b.score - a.score).slice(0, 5);
    body.innerHTML = `<div class="hot">
      <div><h3>大家都在搜</h3><div class="hot-list">${hot.map((t, i) => `<button class="hot-item" data-f data-g="hot" data-k="hot-${t.id}" data-id="${t.id}" data-act="detail:${t.id}"><span class="n">${i + 1}</span>${esc(t.title)}<span class="t">${t.type}</span></button>`).join('')}</div></div>
      <div><h3>最近搜索</h3><div class="recent">${S.recent.map(r => `<button class="chip glass" data-f data-g="recent" data-k="rec-${r}" data-act="hot:${r}">${r}</button>`).join('')}</div></div>
    </div>`;
  } else {
    const res = searchResults();
    body.innerHTML = res.length
      ? `<div class="vscroll" style="top:0" data-vs data-padt="40" data-padb="80"><div class="inner"><div class="grid" style="padding-top:30px">${res.map(it => card(it, { g: 'res', k: 'res-' + it.id, cap: true })).join('')}</div></div></div>`
      : `<div class="empty"><h3>没有找到“${esc(S.q)}”</h3><p>试试片名拼音首字母，比如 XHLX 是《星海来信》。</p></div>`;
  }
  delete F.mem.res;
  if (!instant) gsap.fromTo(body.querySelectorAll('.card, .hot-item, .chip, .empty'), { opacity: 0, y: 24 }, { opacity: 1, y: 0, duration: .55, stagger: .03, ease: 'expo.out', clearProps: 'all' });
}

/* 详情 */
/* 选集：超过 30 集按 30 集一段分页，段落标签停留即切换 */
const RANGE = 30;
const rangesOf = n => Array.from({ length: Math.ceil(n / RANGE) }, (_, i) => [i * RANGE + 1, Math.min(n, (i + 1) * RANGE)]);
function epList(it, rng) {
  if (!it.eps) return [{ n: 1, nm: '正片', du: `${it.len} 分钟` }, { n: 2, nm: '预告片', du: '2 分钟' }, { n: 3, nm: '幕后花絮', du: '14 分钟' }];
  const [a, b] = it.eps > RANGE ? rangesOf(it.eps)[rng] : [1, it.eps];
  return Array.from({ length: b - a + 1 }, (_, k) => ({ n: a + k, nm: `第 ${a + k} 集`, du: `${it.len - 3 + ((a + k - 1) * 7) % 8} 分钟` }));
}
function epsHtml(id, eps, curEp, pr) {
  return eps.map(e => `<button class="ep ${e.n === curEp ? 'cur' : ''}" data-f data-g="eps" data-k="ep-${e.n}" data-act="play:${id}:${e.n}">
    ${e.n === curEp ? '<span class="eq"><i></i><i></i><i></i></span>' : `<span class="no">${String(e.n).padStart(2, '0')}</span>`}
    <span class="nm">${e.nm}</span>
    ${e.n < curEp ? '<span class="prog"><i style="width:100%"></i></span>' : e.n === curEp ? `<span class="prog"><i style="width:${pr.p * 100}%"></i></span>` : ''}
    <span class="du">${e.du}</span></button>`).join('');
}
const detail = {
  bd: 'crisp', nav: false,
  html({ id }) {
    const it = byId(id), pr = S.progress[id], fav = S.favs.has(id);
    const curEp = pr ? pr.ep : 0;
    detail.rng = it.eps > RANGE ? Math.floor((Math.max(curEp, 1) - 1) / RANGE) : 0;
    const sim = T.filter(t => t.id !== id && (t.type === it.type || t.genre.split(' / ').some(g => it.genre.includes(g)))).slice(0, 6);
    return `
      <div class="d-left" data-in>
        <div class="feature" style="position:static;width:auto"><div class="kicker">${icon(it.type === '电影' ? 'playc' : 'list')}<span>${it.type}</span><span>${it.region}</span></div></div>
        <h1 style="margin-top:12px">${esc(it.title)}</h1>
        ${metaHtml(it)}
        <p class="desc">${esc(it.desc)}</p>
        <div class="crew"><b>导演</b>${esc(it.dir)}<br><b>主演</b>${esc(it.cast)}</div>
      </div>
      <div class="d-similar" data-in>
        <h2>相似内容</h2>
        <div class="track-clip"><div class="track">${sim.map(s => card(s, { g: 'sim', k: 'sim-' + s.id })).join('')}</div></div>
      </div>
      <aside class="d-panel glass dark" data-in>
        <button class="btn primary glass" data-f data-g="dp" data-k="d-play" data-init data-act="play:${id}">${icon('play', 'fill')}${pr ? `继续观看<span class="sub">${it.eps ? `第 ${pr.ep} 集  ` : ''}剩 ${Math.round(it.len * (1 - pr.p))} 分钟</span>` : '播放'}</button>
        <div class="row2">
          ${pr ? `<button class="btn glass" data-f data-g="dp" data-k="d-restart" data-act="play:${id}:1">${icon('refresh')}从头播放</button>` : ''}
          <button class="btn glass ${fav ? 'faved' : ''}" data-f data-g="dp" data-k="d-fav" data-act="fav:${id}">${icon('heart', fav ? 'fill' : '')}<span class="lbl">${fav ? '已收藏' : '收藏'}</span></button>
        </div>
        <button class="src-row" data-f data-g="dp" data-k="d-src" data-act="srcSheet:${id}">
          <span class="main"><span class="k">片源</span><br><span class="v" id="srcName">${S.source}</span></span>
          <span class="r" id="srcStat">${srcStat()}</span>
        </button>
        <h3>${it.eps ? '选集' : '视频'}<small>${it.eps ? `共 ${it.eps} 集` : '3 个'}</small></h3>
        ${it.eps > RANGE ? `<div class="ranges">${rangesOf(it.eps).map(([a, b], i) => `<button class="chip glass ${i === detail.rng ? 'on' : ''}" data-f data-g="rng" data-dwell="1" data-k="rng-${i}" data-act="rng:${i}">${a}–${b}</button>`).join('')}</div>` : ''}
        <div class="eps-clip" data-vs data-padt="10" data-padb="110"><div class="eps" id="eps">${epsHtml(id, epList(it, detail.rng), curEp, pr)}</div></div>
      </aside>`;
  },
  mount(el, { id }, opts) {
    const it = byId(id);
    if (!opts.morph) setBackdrop(IMG[it.bd], { fx: it.fx, pos: it.bp });
    if (!opts.morph && !opts.back) return;
    if (opts.morph && !S.set.reduce) {
      gsap.from($('.d-panel', el), { x: 260, scaleX: .7, duration: 1, ease: 'elastic.out(1,.8)', delay: .5 });
    }
  },
  /* 右侧面板里按左：同一行还有按钮就走过去，否则进入左下的相似内容；从相似内容最右端按右回到离开时的位置 */
  onMove(dir, cur) {
    const pg = view.lastElementChild;
    if (dir === 'left' && cur.closest('.d-panel')) {
      if (pick('left', cur, $$('.d-panel [data-f]', pg).filter(isVisible))) return false;
      const first = $('.d-similar .card', pg);
      if (!first) return false;
      detail.from = cur;
      focus(F.mem.sim && F.mem.sim.isConnected ? F.mem.sim : first, { dir });
      return true;
    }
    if ((dir === 'up' || dir === 'down') && cur.closest('.d-similar')) { bump(cur, dir); return true; }
    if (dir === 'right' && cur.closest('.d-similar') && !pick('right', cur, $$('.d-similar .card', pg))) {
      const t = detail.from && detail.from.isConnected ? detail.from : $('[data-k="d-play"]', pg);
      focus(t, { dir });
      return true;
    }
    return false;
  },
  act: {
    rng(el, i) {
      i = +i;
      if (detail.rng === i) return;
      detail.rng = i;
      const pg = view.lastElementChild, id = route.params.id, it = byId(id), pr = S.progress[id];
      $$('.ranges .chip', pg).forEach((c, k) => c.classList.toggle('on', k === i));
      const box = $('#eps', pg);
      gsap.set(box, { y: 0 });
      box.innerHTML = epsHtml(id, epList(it, i), pr ? pr.ep : 0, pr);
      delete F.mem.eps;
      gsap.fromTo($$('.ep', box), { opacity: 0, y: 20 }, { opacity: 1, y: 0, duration: .45, stagger: .02, ease: 'expo.out', clearProps: 'all' });
    },
    srcSheet(el, id) { openSourceSheet(el, () => { const n = $('#srcName'), st = $('#srcStat'); if (n) n.textContent = S.source; if (st) st.innerHTML = srcStat(); }); },
  },
};
function srcStat() {
  const src = SOURCES.find(s => s.name === S.source);
  return `<span class="dot"></span>${src.note}  ${src.ms} ms${icon('chevR')}`;
}
function openSourceSheet(from, after) {
  openLayer({
    from, w: 820,
    html: `<h2>切换片源</h2><p class="lead">同一部内容在多个站点都有时，可以换一个更流畅的线路。</p>
      <div class="opt-list">${SOURCES.filter(s => s.st !== 'local').map(s => {
        const sel = s.name === S.source, dis = s.st === 'bad';
        const stHtml = s.st === 'ok' ? `<span class="dot"></span>${s.note}  ${s.ms} ms` : s.st === 'check' ? `<span class="dot warn pulse"></span><span class="shimmer">${s.note}</span>` : `<span class="dot bad"></span>${s.note}`;
        return `<button class="opt-row ${sel ? 'sel' : ''}" data-f data-act="${dis ? 'srcBad' : 'srcPick'}:${s.name}" ${dis ? 'aria-disabled="true"' : ''} ${sel ? 'data-init' : ''}>
          <span class="src-ic" style="width:52px;height:52px;border-radius:15px;display:grid;place-items:center;font-weight:800;font-size:22px;color:#fff;background:${s.color}">${s.short}</span>
          <span class="main"><span class="t">${s.name}</span><span class="s">${stHtml}</span></span>
          <span class="end"><span class="check">${icon('check')}</span></span></button>`;
      }).join('')}</div>`,
    onClose: after,
  });
}
ACT.srcPick = (el, name) => { const changed = S.source !== name; S.source = name; closeLayer(); if (changed) toast(`已切换到 ${name}`, 'route'); };
ACT.srcBad = (el) => { bump(el, 'right'); toast('这个片源的播放地址暂时不可用', 'warn', ''); };

/* 播放器
 * 遥控器约定（与现有 Android TV 客户端一致）：
 * - 控件隐藏时：左右 = 预览快进/快退（松手后提交），上下 / OK = 只唤出控件，不触发任何按钮
 * - 时间轴上：左右预览，OK 或松手 0.65 秒后提交，上下离开时间轴取消预览
 * - 返回：取消预览 → 取消自动下一集 → 收起控件 → 退出
 * - 播放/暂停键、菜单键、上一集/下一集、快进/快退键、频道加减均可用
 */
const q = sel => $(sel, view.lastElementChild); // 只在当前页里找，避免撞到正在淡出的旧页面
const P = {
  t: 0, dur: 0, playing: true, speed: 1, tick: 0, hideT: 0, ui: true, live: false, quality: '1080P', sub: '中文',
  pv: null, pvT: 0, seekRep: 0, seekDir: 0, bubT: 0,
  state: 'play', stateT: 0, skipOn: false, skipDone: false, nextOn: false, nextOff: false,
};
const srcOf = name => SOURCES.find(s => s.name === name);
const bestSource = () => SOURCES.filter(s => s.st === 'ok').sort((a, b) => a.ms - b.ms)[0];
const player = {
  bd: 'none', nav: false,
  html({ id, ep, ch }) {
    P.live = !!ch;
    const overlays = `
      <div class="pl-mid"><div class="pl-buf glass lq" id="plBuf"><span class="spin"></span><span id="plBufT">正在连接</span></div></div>
      <div class="pl-mid"><div class="pl-panel glass dark" id="plPanel"></div></div>`;
    if (ch) {
      const c = CHANNELS.find(x => x.id === ch);
      P.dur = 3600; P.t = 3600 * c.p; P.ch = ch;
      return `<div class="player" id="player">
        <div class="pl-video"><img src="${IMG[c.img]}" style="object-position:${c.pos}" alt=""></div><div class="pl-shade"></div>
        <div class="pl-top pl-fade"><button class="round glass lq sm" data-f data-k="pl-back" data-act="plBack" aria-label="返回">${icon('chevL')}</button><span class="live-tag glass"><span class="dot pulse"></span>直播</span><span class="ttl">${c.no}  ${c.name}</span><span class="sub">${c.now}</span></div>
        <div class="pl-clock pl-fade" id="plClock"></div>
        <div class="pl-keys pl-fade"><span><kbd>↑↓</kbd>换台</span><span><kbd>← / OK</kbd>频道列表</span></div>
        ${dockHtml(true)}
        <div class="pl-center glass lq lq-strong" id="plCenter"></div>${overlays}
      </div>`;
    }
    const it = byId(id), pr = S.progress[id];
    P.dur = durOf(it);
    P.t = pr && pr.ep === ep ? P.dur * pr.p : 0;
    P.id = id; P.ep = ep;
    const hasNext = it.eps && ep < it.eps;
    return `<div class="player" id="player">
      <div class="pl-video"><img src="${IMG[it.bd]}" style="object-position:${it.bp};${fxOf(it)}" alt=""></div><div class="pl-shade"></div>
      <div class="pl-top pl-fade"><button class="round glass lq sm" data-f data-k="pl-back" data-act="plBack" aria-label="返回">${icon('chevL')}</button><span class="ttl">${esc(it.title)}</span><span class="sub">${it.eps ? `第 ${ep} 集` : ''}</span></div>
      <div class="pl-clock pl-fade" id="plClock"></div>
      ${dockHtml(false, it)}
      <div class="pl-center glass lq lq-strong" id="plCenter"></div>
      <button class="btn glass lq pl-chip" id="plSkip" data-f data-g="plx" data-k="pl-skip" data-act="skipIntro">${icon('fwd10')}跳过片头</button>
      ${hasNext ? `<button class="pl-next glass dark" id="plNext" data-f data-g="plx" data-k="pl-next" data-act="nextEp">
        <span class="thumb"><img src="${IMG[it.bd]}" style="object-position:${it.bp};${fxOf(it)}" alt=""></span>
        <span class="nx"><span class="k">下一集</span><span class="t">第 ${ep + 1} 集</span><span class="c" id="plNextC"></span></span>
        <svg class="ring" viewBox="0 0 44 44"><circle cx="22" cy="22" r="19"/><circle class="arc" id="plNextArc" cx="22" cy="22" r="19"/>${'<path d="M18 15v14l11-7z"/>'}</svg>
      </button>` : ''}
      ${overlays}
    </div>`;
  },
  mount(el) {
    Object.assign(P, { playing: true, ui: true, pv: null, seekRep: 0, state: 'play', skipOn: false, skipDone: false, nextOn: false, nextOff: false });
    paint();
    clearInterval(P.tick);
    P.tick = setInterval(tick, 250);
    clock();
    kickUi();
    if (!S.set.reduce) gsap.from(q('.pl-video img', el), { scale: 1.25, filter: 'blur(20px)', duration: 1.2, ease: 'expo.out' });
    const c = P.live && CHANNELS.find(x => x.id === P.ch);
    buffer(P.live ? `正在切换到 ${c.no} ${c.name}` : `正在连接 ${S.source}`, P.live ? 700 : 1000);
  },
  leave() {
    clearInterval(P.tick); clearTimeout(P.hideT); clearTimeout(P.stateT); clearTimeout(P.pvT);
    if (!P.live && P.id) { const pr = S.progress[P.id] || {}; S.progress[P.id] = { ...pr, ep: P.ep, p: Math.min(.98, P.t / P.dur), ago: '刚刚' }; }
  },
  onKey(e, r) {
    if (M.open || !r || r === 'back') return false;
    if (P.state === 'error' || P.state === 'ended') return false; // 面板里用普通焦点导航
    if (r === 'playpause') { togglePlay(); return true; }
    if (r === 'menu') { player.act.menu(); return true; }
    const onTl = F.cur && F.cur.id === 'tl';
    if (P.live) {
      if (r === 'chUp' || r === 'chDown') { switchCh(r === 'chUp' ? -1 : 1); return true; }
      if (!P.ui) {
        if (r === 'up' || r === 'down') { switchCh(r === 'up' ? -1 : 1); return true; }
        if (r === 'left' || r === 'ok') { player.act.chans(); return true; }
        if (r === 'right') { kickUi(); focus(q('[data-k="pl-ch"]'), { instant: true }); return true; }
        return false;
      }
      kickUi();
      if (onTl && (r === 'left' || r === 'right')) { bump(F.cur, r); return true; }
      return false;
    }
    if (r === 'next' || r === 'prev') { stepEp(r === 'next' ? 1 : -1); return true; }
    if (r === 'ff' || r === 'rw') { previewSeek(r === 'ff' ? 1 : -1, e.repeat); return true; }
    if (!P.ui) {
      if (r === 'ok') {
        if (P.nextOn) playEp(P.ep + 1);
        else if (P.skipOn) skipIntro();
        else kickUi(true);
        return true;
      }
      if (r === 'left' || r === 'right') { previewSeek(r === 'right' ? 1 : -1, e.repeat); return true; }
      if (r === 'up' || r === 'down') { kickUi(true); return true; }
      return false;
    }
    kickUi();
    if (onTl && (r === 'left' || r === 'right')) { previewSeek(r === 'right' ? 1 : -1, e.repeat); return true; }
    if (onTl && r === 'ok' && P.pv != null) { commitSeek(); return true; }
    if (P.pv != null && (r === 'up' || r === 'down')) cancelSeek();
    return false;
  },
  onKeyUp(e, r) {
    if (P.pv != null && (r === 'left' || r === 'right' || r === 'ff' || r === 'rw')) scheduleCommit();
  },
  onBack() {
    if (P.pv != null) { cancelSeek(); return true; }
    if (P.nextOn) { P.nextOff = true; showNext(false); toast('已取消自动播放下一集', 'list', ''); return true; }
    if (P.state === 'error' || P.state === 'ended') return false;
    if (P.ui) { clearTimeout(P.hideT); setUi(false); return true; }
    return false;
  },
  act: {
    plBack() { leaveRoute(); },
    toggle() { togglePlay(); },
    tl() { togglePlay(); },
    rw() { previewSeek(-1, false); scheduleCommit(); },
    ff() { previewSeek(1, false); scheduleCommit(); },
    skipIntro() { skipIntro(); },
    nextEp() { playEp(P.ep + 1); },
    menu() {
      const rows = P.live ? [['chans', '频道', CHANNELS.find(c => c.id === P.ch).name]]
        : [...(byId(P.id).eps ? [['eps', '选集', `第 ${P.ep} 集`]] : []), ['speed', '播放速度', speedLabel()], ['subs', '字幕', P.sub]];
      rows.push(['route', '线路', S.source], ['quality', '画质', P.quality]);
      openLayer({ kind: 'drawer', html: `<h2>播放设置</h2><div class="opt-list">${rows.map(([k, t, v], i) => `<button class="opt-row" data-f ${i === 0 ? 'data-init' : ''} data-act="plMenu:${k}"><span class="main"><span class="t">${t}</span></span><span class="end">${esc(v)}${icon('chevR')}</span></button>`).join('')}</div><p class="drawer-tip">遥控器上的菜单键随时可以打开这里</p>` });
    },
    eps() {
      const it = byId(P.id);
      openLayer({ kind: 'drawer', html: `<h2>选集<small>共 ${it.eps} 集</small></h2><div class="dr-scroll" data-vs data-padt="20" data-padb="60"><div class="opt-list">${Array.from({ length: it.eps }, (_, i) => `<button class="opt-row ${i + 1 === P.ep ? 'sel' : ''}" data-f ${i + 1 === P.ep ? 'data-init' : ''} data-act="plEp:${i + 1}"><span class="main"><span class="t">第 ${i + 1} 集</span><span class="s">${it.len - 3 + (i * 7) % 8} 分钟</span></span><span class="end"><span class="check">${icon('check')}</span></span></button>`).join('')}</div></div>` });
    },
    speed() { drawerPick('播放速度', ['0.75×', '1.0×', '1.25×', '1.5×', '2.0×'], speedLabel(), v => { P.speed = parseFloat(v); q('#plSpeed').textContent = v; toast(`播放速度 ${v}`, 'speed', ''); }); },
    route() {
      openLayer({ kind: 'drawer', html: `<h2>线路</h2><div class="opt-list">${SOURCES.filter(s => s.st !== 'local').map(s => {
        const sel = s.name === S.source;
        const st = s.st === 'ok' ? `<span class="dot"></span>${s.ms} ms` : s.st === 'check' ? '<span class="dot warn"></span>检测中' : '<span class="dot bad"></span>不可用';
        return `<button class="opt-row ${sel ? 'sel' : ''}" data-f ${sel ? 'data-init' : ''} data-act="pickRoute:${s.name}"><span class="main"><span class="t">${s.name}</span><span class="s">${st}</span></span><span class="end"><span class="check">${icon('check')}</span></span></button>`;
      }).join('')}</div>` });
    },
    quality() { drawerPick('画质', ['4K', '1080P', '720P', '自动'], P.quality, v => { P.quality = v; q('#plQ').textContent = v; toast(`画质 ${v}`, 'hd', ''); }); },
    subs() { drawerPick('字幕', ['中文', '中英双语', '关闭'], P.sub, v => { P.sub = v; toast(v === '关闭' ? '字幕已关闭' : `字幕 ${v}`, 'cc', ''); }); },
    chans() {
      kickUi();
      openLayer({ kind: 'drawer', html: `<h2>频道</h2><div class="opt-list">${CHANNELS.map(c => `<button class="opt-row ${c.id === S.liveCh ? 'sel' : ''}" data-f ${c.id === S.liveCh ? 'data-init' : ''} data-act="plCh:${c.id}"><span class="main"><span class="t">${c.no}  ${c.name}</span><span class="s">${c.now}</span></span><span class="end"><span class="check">${icon('check')}</span></span></button>`).join('')}</div>` });
    },
    plRetry() { hidePanel(); buffer(`正在重新连接 ${S.source}`, 1200); },
    plSwitch(el, name) { hidePanel(); setRoute(name); },
    plReplay() { hidePanel(); P.t = 0; P.playing = true; P.skipDone = false; P.nextOff = false; buffer('正在缓冲', 700); },
    plNextEp() { playEp(P.ep + 1); },
    plExit() { leaveRoute(); },
  },
};
ACT.plMenu = (el, k) => player.act[k](el);
ACT.plEp = (el, n) => playEp(+n);
ACT.plCh = (el, id) => { closeLayer(true); S.liveCh = id; render('player', { ch: id }, { cut: true }); };
ACT.pickRoute = (el, name) => {
  $$('.opt-row', M.box).forEach(r => r.classList.toggle('sel', r === el));
  setTimeout(() => { closeLayer(); if (name !== S.source) setRoute(name); }, 160);
};
function setRoute(name) {
  S.source = name;
  const lbl = q('#plRoute'); if (lbl) lbl.textContent = name;
  buffer(`正在切换到 ${name}`, 1100, () => toast(`已切换到 ${name}，进度已保留`, 'route'));
}
function playEp(n) {
  closeLayer(true);
  render('player', { id: P.id, ep: n }, { cut: true });
  toast(`第 ${n} 集`, 'list', '');
}
function stepEp(d) {
  const it = byId(P.id), n = P.ep + d;
  if (!it.eps || n < 1 || n > it.eps) { kickUi(); toast(it.eps ? (d > 0 ? '已经是最后一集' : '已经是第一集') : '这部影片没有其他集', 'list', ''); return; }
  playEp(n);
}
function switchCh(d) {
  const i = CHANNELS.findIndex(c => c.id === S.liveCh);
  const c = CHANNELS[(i + d + CHANNELS.length) % CHANNELS.length];
  S.liveCh = c.id;
  render('player', { ch: c.id }, { cut: true });
}
const speedLabel = () => (Number.isInteger(P.speed) ? P.speed.toFixed(1) : String(P.speed)) + '×';
function drawerPick(title, opts, cur, fn) {
  openLayer({
    kind: 'drawer',
    html: `<h2>${title}</h2><div class="opt-list">${opts.map(o => `<button class="opt-row ${o === cur ? 'sel' : ''}" data-f ${o === cur ? 'data-init' : ''} data-act="pickOpt:${o}"><span class="main"><span class="t">${o}</span></span><span class="end"><span class="check">${icon('check')}</span></span></button>`).join('')}</div>`,
  });
  M.pick = fn;
}
ACT.pickOpt = (el, v) => {
  const fn = M.pick;
  $$('.opt-row', M.box).forEach(r => r.classList.toggle('sel', r === el));
  setTimeout(() => { closeLayer(); fn && fn(v); }, 160);
};
function dockHtml(live, it) {
  return `<div class="pl-dock">
    <div class="bubble glass lq" id="bubble"><div class="thumb"><img src="${live ? '' : IMG[it.bd]}" style="${live ? '' : fxOf(it)}" alt=""></div><div class="bt" id="bt"></div><div class="bd" id="bdelta"></div></div>
    <div class="tl glass lq pl-fade" data-f data-g="pl" data-k="pl-tl" data-init data-act="tl" id="tl">
      <span class="time" id="tCur"></span>
      <div class="rail"><i class="buf" id="tBuf"></i><i class="played" id="tPlayed"></i><i class="pvseg" id="tPv"></i><i class="knob" id="tKnob"></i></div>
      <span class="time end" id="tEnd"></span>
    </div>
    <div class="pl-row">
      <button class="round glass lq pl-fade" data-f data-g="plb" data-k="pl-pp" data-act="toggle" id="pp" aria-label="播放/暂停">${icon('pause', 'fill')}</button>
      ${live ? '' : `<button class="round glass lq pl-fade" data-f data-g="plb" data-k="pl-rw" data-act="rw" aria-label="后退 10 秒">${icon('back10')}</button><button class="round glass lq pl-fade" data-f data-g="plb" data-k="pl-ff" data-act="ff" aria-label="前进 10 秒">${icon('fwd10')}</button>`}
      <span class="grow"></span>
      ${live ? `<button class="btn glass lq pl-fade" data-f data-g="plb" data-k="pl-ch" data-act="chans">${icon('tv')}频道</button>`
        : `${it.eps ? `<button class="btn glass lq pl-fade" data-f data-g="plb" data-k="pl-eps" data-act="eps">${icon('list')}选集</button>` : ''}
           <button class="btn glass lq pl-fade" data-f data-g="plb" data-k="pl-speed" data-act="speed">${icon('speed')}<span id="plSpeed">${speedLabel()}</span></button>
           <button class="btn glass lq pl-fade" data-f data-g="plb" data-k="pl-cc" data-act="subs">${icon('cc')}字幕</button>`}
      <button class="btn glass lq pl-fade" data-f data-g="plb" data-k="pl-route" data-act="route">${icon('route')}<span id="plRoute">${S.source}</span></button>
      <button class="btn glass lq pl-fade" data-f data-g="plb" data-k="pl-q" data-act="quality">${icon('hd')}<span id="plQ">${P.quality}</span></button>
    </div>
  </div>`;
}
function paint() {
  const pl = q('#player'); if (!pl) return;
  const r = P.t / P.dur, v = (P.pv != null ? P.pv : P.t) / P.dur;
  q('#tPlayed').style.width = r * 100 + '%';
  q('#tBuf').style.width = Math.min(1, r + .12) * 100 + '%';
  const pv = q('#tPv');
  pv.style.left = Math.min(r, v) * 100 + '%';
  pv.style.width = Math.abs(v - r) * 100 + '%';
  q('#tKnob').style.left = v * 100 + '%';
  q('#tl').classList.toggle('previewing', P.pv != null);
  q('#tCur').textContent = P.live ? '直播中' : fmt(P.t);
  q('#tEnd').textContent = P.live ? '' : '-' + fmt(P.dur - P.t);
  pl.classList.toggle('paused', !P.playing);
  const pp = q('#pp'); if (pp) pp.innerHTML = icon(P.playing ? 'pause' : 'play', 'fill');
}
function clock() { const c = q('#plClock'); if (c) { const d = new Date(); c.textContent = `${String(d.getHours()).padStart(2, '0')}:${String(d.getMinutes()).padStart(2, '0')}`; } }
function tick() {
  clock();
  if (!P.playing || P.state !== 'play') return;
  P.t = Math.min(P.dur, P.t + .25 * P.speed);
  if (!P.live) cues();
  paint();
}
/* 片头跳过、下一集倒计时、播放结束 */
function cues() {
  const it = byId(P.id);
  const wantSkip = S.set.skip && P.t < 85 && !P.skipDone;
  if (wantSkip !== P.skipOn) showChip(wantSkip);
  const left = P.dur - P.t;
  const wantNext = !!q('#plNext') && S.set.autoNext && !P.nextOff && left <= 15;
  if (wantNext !== P.nextOn) showNext(wantNext);
  if (P.nextOn) {
    q('#plNextC').textContent = `${Math.max(0, Math.ceil(left))} 秒后自动播放`;
    q('#plNextArc').style.strokeDashoffset = 119.4 * (left / 15);
  }
  if (P.t >= P.dur) { if (P.nextOn) playEp(P.ep + 1); else ended(it); }
}
function showChip(on) {
  P.skipOn = on;
  const el = q('#plSkip'); if (!el) return;
  if (on) { el.classList.add('on'); gsap.fromTo(el, { opacity: 0, x: 40 }, { opacity: 1, x: 0, duration: .5, ease: 'expo.out' }); }
  else {
    if (F.cur === el) focus(q('#tl'), { instant: true });
    gsap.to(el, { opacity: 0, x: 40, duration: .3, onComplete: () => el.classList.remove('on') });
  }
}
function showNext(on) {
  P.nextOn = on;
  const el = q('#plNext'); if (!el) return;
  if (on) { el.classList.add('on'); gsap.fromTo(el, { opacity: 0, x: 60, scale: .92 }, { opacity: 1, x: 0, scale: 1, duration: .6, ease: 'expo.out' }); }
  else {
    if (F.cur === el) focus(q('#tl'), { instant: true });
    gsap.to(el, { opacity: 0, x: 60, duration: .3, onComplete: () => el.classList.remove('on') });
  }
}
function skipIntro() {
  P.skipDone = true; showChip(false);
  P.t = 90; paint();
  buffer('正在跳过片头', 500);
}
function ended(it) {
  P.playing = false; P.state = 'ended'; paint();
  const hasNext = it.eps && P.ep < it.eps;
  showPanel(`<span class="pi">${icon('check')}</span><h2>${it.eps ? `第 ${P.ep} 集看完了` : '已看完'}</h2><p>${esc(it.title)}${hasNext ? '  下一集已准备好' : ''}</p>
    <div class="acts">${hasNext ? `<button class="btn primary glass" data-f data-g="plp" data-k="pp-next" data-init data-act="plNextEp">${icon('play', 'fill')}播放第 ${P.ep + 1} 集</button>` : ''}
      <button class="btn glass" data-f data-g="plp" data-k="pp-replay" ${hasNext ? '' : 'data-init'} data-act="plReplay">${icon('refresh')}重新播放</button>
      <button class="btn glass" data-f data-g="plp" data-k="pp-exit" data-act="plExit">${icon('chevL')}返回</button></div>`);
}
/* 缓冲：时间不走，屏幕中央一颗玻璃胶囊；结束后若线路不可用则进入失败面板 */
function buffer(text, ms = 800, onOk) {
  P.state = 'buffer'; clearTimeout(P.stateT);
  const b = q('#plBuf'); if (!b) return;
  q('#plBufT').textContent = text;
  b.classList.add('on');
  gsap.fromTo(b, { opacity: 0, scale: .85 }, { opacity: 1, scale: 1, duration: .4, ease: 'back.out(2)', overwrite: true });
  P.stateT = setTimeout(() => {
    gsap.to(b, { opacity: 0, scale: .9, duration: .25, overwrite: true, onComplete: () => b.classList.remove('on') });
    const src = srcOf(S.source);
    if (!P.live && src && src.st !== 'ok') { fail(src); return; }
    P.state = 'play'; paint();
    if (P.ui) kickUi(); // 控件原本是隐藏的（如跳过片头）就保持隐藏
    onOk && onOk();
  }, ms);
}
function fail(src) {
  P.state = 'error'; paint();
  const best = bestSource();
  showPanel(`<span class="pi bad">${icon('warn')}</span><h2>这条线路暂时放不了</h2>
    <p>${src.name}${src.st === 'check' ? '还在检测中，没有返回可用的播放地址' : '返回的播放地址已失效'}。换一条线路继续看，进度会保留。</p>
    <div class="acts"><button class="btn primary glass" data-f data-g="plp" data-k="pp-switch" data-init data-act="plSwitch:${best.name}">${icon('route')}换到 ${best.name}<span class="sub">${best.ms} ms</span></button>
      <button class="btn glass" data-f data-g="plp" data-k="pp-retry" data-act="plRetry">${icon('refresh')}重试</button>
      <button class="btn glass" data-f data-g="plp" data-k="pp-exit" data-act="plExit">${icon('chevL')}返回</button></div>`);
}
function showPanel(html) {
  const pn = q('#plPanel'); if (!pn) return;
  clearTimeout(P.hideT); setUi(false, true);
  showChip(false); if (P.nextOn) showNext(false);
  $$('.pl-dock, .pl-top', q('#player')).forEach(n => { n.inert = true; });
  pn.innerHTML = html;
  pn.classList.add('on');
  gsap.fromTo(pn, { opacity: 0, scale: .9, y: 30 }, { opacity: 1, scale: 1, y: 0, duration: .6, ease: 'expo.out' });
  gsap.from($$('.pi, h2, p, .btn', pn), { opacity: 0, y: 16, duration: .5, stagger: .05, delay: .12, ease: 'expo.out' });
  focus($('[data-init]', pn), { instant: true });
}
function hidePanel() {
  const pn = q('#plPanel'); if (!pn) return;
  $$('.pl-dock, .pl-top', q('#player')).forEach(n => { n.inert = false; });
  gsap.to(pn, { opacity: 0, scale: .95, duration: .25, onComplete: () => { pn.classList.remove('on'); pn.innerHTML = ''; } });
  P.state = 'play';
  focus(q('#tl'), { instant: true });
}
function togglePlay() {
  P.playing = !P.playing;
  paint(); kickUi();
  const c = q('#plCenter');
  if (!c) return;
  c.innerHTML = icon(P.playing ? 'play' : 'pause', 'fill');
  gsap.fromTo(c, { opacity: 0, scale: .5 }, { opacity: 1, scale: 1, duration: .45, ease: 'back.out(2.4)' });
  gsap.to(c, { opacity: 0, scale: 1.25, duration: .45, delay: .55, ease: 'power2.in' });
}
/* 预览式快进：按住时只移动预览点和气泡，松手（或 OK）才真正跳转；越按越快 10 → 30 → 60 秒 */
function previewSeek(sign, repeat) {
  if (P.live || P.state === 'error' || P.state === 'ended') return;
  if (!repeat || sign !== P.seekDir) P.seekRep = 0;
  P.seekDir = sign;
  const step = P.seekRep < 8 ? 10 : P.seekRep < 20 ? 30 : 60;
  P.seekRep++;
  P.pv = Math.max(0, Math.min(P.dur - 1, (P.pv != null ? P.pv : P.t) + sign * step));
  clearTimeout(P.pvT);
  kickUi(true);
  const tl = q('#tl'); if (F.cur !== tl && !F.cur.closest('.pl-row')) focus(tl, { instant: true });
  paint();
  const b = q('#bubble');
  if (b && tl) {
    const rail = $('.rail', tl), x = rail.offsetLeft + rail.offsetWidth * (P.pv / P.dur);
    const d = P.pv - P.t;
    q('#bt').textContent = fmt(P.pv);
    q('#bdelta').textContent = `${d >= 0 ? '前进' : '后退'} ${fmt(Math.abs(d))}`;
    $('.thumb img', b).style.objectPosition = `${(P.pv / P.dur) * 100}% 50%`;
    clearTimeout(P.bubT);
    if (gsap.getProperty(b, 'opacity') < .1) gsap.fromTo(b, { left: x, opacity: 0, scale: .6, y: 30 }, { opacity: 1, scale: 1, y: 0, duration: .5, ease: 'back.out(1.8)', overwrite: true });
    else gsap.to(b, { left: x, opacity: 1, y: 0, scale: 1, duration: .3, ease: 'expo.out', overwrite: true });
  }
}
function scheduleCommit() { clearTimeout(P.pvT); P.pvT = setTimeout(commitSeek, 650); }
function hideBubble() { const b = q('#bubble'); if (b) gsap.to(b, { opacity: 0, y: 16, scale: .85, duration: .3, overwrite: true }); }
function commitSeek() {
  clearTimeout(P.pvT);
  if (P.pv == null) return;
  const moved = Math.abs(P.pv - P.t) > .5;
  P.t = P.pv; P.pv = null; P.seekRep = 0;
  if (P.dur - P.t > 15) P.nextOff = false;
  hideBubble(); paint();
  if (moved) buffer('正在缓冲', 600);
  kickUi();
}
function cancelSeek() {
  clearTimeout(P.pvT);
  P.pv = null; P.seekRep = 0;
  hideBubble(); paint(); kickUi();
}
function setUi(on, force) {
  const pl = q('#player');
  if (!pl || (P.ui === on && !force)) return;
  if (on && (P.state === 'error' || P.state === 'ended')) return;
  P.ui = on;
  pl.classList.toggle('hide', !on);
  gsap.to($$('.pl-fade', pl), on
    ? { opacity: 1, y: 0, duration: .5, stagger: .015, ease: 'expo.out', overwrite: true }
    : { opacity: 0, y: 24, duration: .6, stagger: .01, ease: 'power2.in', overwrite: true });
}
/* 唤出控件；从隐藏状态唤出时焦点回到时间轴 */
function kickUi(focusTl) {
  clearTimeout(P.hideT);
  if (!q('#player')) return;
  const wasHidden = !P.ui;
  setUi(true);
  if (wasHidden && focusTl && P.state !== 'error' && P.state !== 'ended') focus(q('#tl'), { instant: true });
  P.hideT = setTimeout(() => {
    if (!P.playing || M.open || P.pv != null || P.state !== 'play') { kickUi(); return; }
    setUi(false);
  }, 5000);
}

/* 直播 */
const LIVE_GRPS = ['全部', '影视', '纪录', '资讯'];
function chList() {
  const chs = CHANNELS.filter(c => S.liveGrp === '全部' || c.grp === S.liveGrp);
  if (!chs.find(c => c.id === S.liveCh)) S.liveCh = chs[0].id;
  return chs.map(c => `<button class="ch ${c.id === S.liveCh ? 'on' : ''}" data-f data-g="chs" data-k="ch-${c.id}" data-id="${c.id}" data-act="watch:${c.id}" ${c.id === S.liveCh ? 'data-init' : ''}>
    <span class="num">${c.no}</span>
    <span class="info"><span class="nm">${c.name}</span><span class="pg">${c.now}</span><span class="pp"><i style="width:${c.p * 100}%"></i></span></span>
  </button>`).join('');
}
const live = {
  bd: 'crisp',
  html() {
    return `
      <aside class="lv-rail glass dark" data-in>
        ${segHtml(LIVE_GRPS, S.liveGrp, 'lgrp', 'lgrp', false)}
        <div class="lv-list-clip" data-vs data-padt="10" data-padb="20"><div class="lv-list">${chList()}</div></div>
      </aside>
      <div class="lv-now" data-in id="lvNow"></div>
      <div class="static" id="static"></div>`;
  },
  mount(el) {
    liveCur = null;
    segSync($('.seg', el), null, true);
    liveShow(CHANNELS.find(c => c.id === S.liveCh), true);
  },
  onFocus(el) {
    if (el.classList.contains('opt')) segSync(el.closest('.seg'), el);
    else if (el.closest('.lv-rail')) segSync($('.lv-rail .seg'), null);
    if (el.classList.contains('ch')) liveShow(CHANNELS.find(c => c.id === el.dataset.id));
  },
  act: {
    lgrp(el, g) {
      if (S.liveGrp === g) return;
      S.liveGrp = g;
      const pg = view.lastElementChild;
      $$('.lv-rail .opt', pg).forEach(o => o.classList.toggle('sel', o.textContent === g));
      const list = $('.lv-list', pg);
      list.innerHTML = chList();
      gsap.set(list, { y: 0 });
      delete F.mem.chs;
      gsap.fromTo($$('.ch', list), { opacity: 0, x: -24 }, { opacity: 1, x: 0, duration: .5, stagger: .035, ease: 'expo.out', clearProps: 'all' });
    },
    watch(el, id) { S.liveCh = id; go('player', { ch: id }); },
  },
};
let liveCur = null;
function liveShow(c, instant) {
  if (!c || c === liveCur) return;
  liveCur = c;
  setBackdrop(IMG[c.img], { pos: c.pos, instant: true });
  const st = $('#static');
  if (st && !instant && !S.set.reduce) gsap.fromTo(st, { opacity: .9 }, { opacity: 0, duration: .6, ease: 'power2.out' });
  const box = $('#lvNow');
  if (!box) return;
  const nextT = (h, m) => `${String(h).padStart(2, '0')}:${String(m).padStart(2, '0')}`;
  const [hh, mm] = c.st.split(':').map(Number);
  box.innerHTML = `<span class="tag glass"><span class="dot pulse"></span>${c.no}  ${c.name}</span>
    <h1>${c.now}</h1>
    <div class="chn">${c.st} 开始  已播出 ${Math.round(c.p * 100)}%</div>
    <div class="epg">
      <div class="slot glass now"><span class="tm">正在播出  ${c.st}</span><span class="pn">${c.now}</span><span class="pb"><i style="width:${c.p * 100}%"></i></span></div>
      <div class="slot glass"><span class="tm">${nextT(hh + 1, mm)}</span><span class="pn">${c.next}</span></div>
      <div class="slot glass"><span class="tm">${nextT(hh + 2, mm)}</span><span class="pn">${c.later}</span></div>
    </div>`;
  if (!instant) gsap.fromTo(box.children, { opacity: 0, y: 18 }, { opacity: 1, y: 0, duration: .5, stagger: .04, ease: 'expo.out', overwrite: true });
}

/* 我的 */
const mine = {
  bd: 'soft',
  html() {
    const cont = Object.keys(S.progress).map(byId);
    const favs = [...S.favs].map(byId);
    return `<div class="mine"><div class="vscroll" data-vs data-padt="170" data-padb="80" style="top:0"><div class="inner" style="padding-top:170px">
      <section class="mine-sec" data-in><h2>继续观看<small>${cont.length} 部</small></h2>
        <div class="track-clip"><div class="track">${cont.map(it => card(it, { kind: 'wide', g: 'm-cont', k: 'mc-' + it.id, act: 'resume:' + it.id })).join('')}</div></div></section>
      <section class="mine-sec" data-in><h2>我的收藏<small>${favs.length} 部</small></h2>
        ${favs.length ? `<div class="track-clip"><div class="track">${favs.map(it => card(it, { g: 'm-fav', k: 'mf-' + it.id })).join('')}</div></div>`
          : '<p style="margin:0 120px;font-size:22px;color:var(--text-2)">在详情页点“收藏”，片子会出现在这里。</p>'}</section>
      <section class="mine-sec" data-in><h2>播放记录</h2>
        <div class="hist">${cont.map(it => { const p = S.progress[it.id]; return `<button class="opt-row" data-f data-g="m-hist" data-k="mh-${it.id}" data-id="${it.id}" data-act="detail:${it.id}">
          <img src="${IMG[it.bd]}" style="object-position:${it.bp};${fxOf(it)}" alt="">
          <span class="main"><span class="t">${esc(it.title)}</span><span class="s">${it.eps ? `看到第 ${p.ep} 集  ` : ''}${Math.round(p.p * 100)}%</span></span>
          <span class="end">${p.ago}</span></button>`; }).join('')}</div></section>
    </div></div></div>`;
  },
  mount() { const f = byId(Object.keys(S.progress)[0]); setBackdrop(IMG[f.bd], { fx: f.fx, pos: f.bp }); },
  onFocus(el) { if (el.dataset.id) { const it = byId(el.dataset.id); setBackdrop(IMG[it.bd], { fx: it.fx, pos: it.bp }); } },
};

/* 设置 */
const SET_SECS = [
  { k: 'sources', t: '配置源', ic: 'link', c: '#4b8dff' },
  { k: 'playback', t: '播放', ic: 'playc', c: '#ff7a59' },
  { k: 'look', t: '外观', ic: 'drop', c: '#8a6bff' },
  { k: 'about', t: '关于', ic: 'info', c: '#7d8796' },
];
const sw = on => `<span class="sw ${on ? 'on' : ''}"><span class="k"></span></span>`;
function miniSeg(opts, cur) { return `<span class="mini-seg">${opts.map(o => `<span class="${o === cur ? 'on' : ''}">${o}</span>`).join('')}</span>`; }
const GLASS_NAMES = { clear: '清透', std: '标准', frost: '磨砂' };
function setSection(k) {
  const s = S.set;
  if (k === 'sources') return `<h2>配置源</h2><p class="lead">配置目录决定首页和搜索里能看到哪些站点。</p>
    <div class="group-t">当前配置</div>
    <div class="group">
      <button class="set-row" data-f data-g="set" data-k="s-sync" data-act="syncCfg"><span class="src-ic" style="background:linear-gradient(135deg,#6aa8ff,#7a5cff)">${icon('drop')}</span>
        <span class="main"><span class="t">StreamBox 官方目录</span><span class="s" id="syncS"><span class="dot"></span>已同步  2 分钟前  23 个站点</span></span>
        <span class="end">立即更新${icon('refresh')}</span></button>
      <button class="set-row" data-f data-g="set" data-k="s-add" data-act="addCfg"><span class="src-ic" style="background:rgba(255,255,255,.16)">${icon('plus')}</span>
        <span class="main"><span class="t">添加配置源</span><span class="s">用手机扫码输入地址，不用在电视上打字</span></span><span class="end">${icon('chevR')}</span></button>
    </div>
    <div class="group-t">站点</div>
    <div class="group">${SOURCES.map(x => {
      const stHtml = x.st === 'ok' ? `<span class="dot"></span>${x.note}  ${x.ms} ms` : x.st === 'check' ? `<span class="dot warn pulse"></span><span class="shimmer">${x.note}</span>` : x.st === 'bad' ? `<span class="dot bad"></span>${x.note}` : `<span class="dot warn"></span>${x.note}`;
      return `<button class="set-row" data-f data-g="set" data-k="s-src-${x.short}" data-act="srcToggle:${x.name}"><span class="src-ic" style="background:${x.color}">${x.short}</span>
        <span class="main"><span class="t">${x.name}</span><span class="s">${stHtml}</span></span><span class="end">${sw(S.srcOn[x.name])}</span></button>`;
    }).join('')}</div>`;
  if (k === 'playback') return `<h2>播放</h2><p class="lead">这些设置对所有片源生效。</p>
    <div class="group">
      <button class="set-row" data-f data-g="set" data-k="s-hw" data-act="setT:hw"><span class="main"><span class="t">硬件解码</span><span class="s">更省电；个别片源花屏时可以关掉</span></span><span class="end">${sw(s.hw)}</span></button>
      <button class="set-row" data-f data-g="set" data-k="s-speed" data-act="setC:speed"><span class="main"><span class="t">默认播放速度</span></span><span class="end">${miniSeg(['0.75×', '1.0×', '1.25×', '1.5×', '2.0×'], s.speed)}</span></button>
      <button class="set-row" data-f data-g="set" data-k="s-next" data-act="setT:autoNext"><span class="main"><span class="t">自动播放下一集</span></span><span class="end">${sw(s.autoNext)}</span></button>
      <button class="set-row" data-f data-g="set" data-k="s-skip" data-act="setT:skip"><span class="main"><span class="t">跳过片头片尾</span><span class="s">片源提供时间点时才会生效</span></span><span class="end">${sw(s.skip)}</span></button>
    </div>`;
  if (k === 'look') return `<h2>外观</h2><p class="lead">液态玻璃会折射它下面的画面。</p>
    <div class="group">
      <button class="set-row" data-f data-g="set" data-k="s-glass" data-act="setC:glass"><span class="main"><span class="t">玻璃材质</span><span class="s">清透更通透，磨砂更易读</span></span><span class="end">${miniSeg(['清透', '标准', '磨砂'], GLASS_NAMES[s.glass])}</span></button>
      <button class="set-row" data-f data-g="set" data-k="s-refract" data-act="setT:refract"><span class="main"><span class="t">边缘折射与色散</span><span class="s">${isChromium ? '导航、按钮和播放控件的边缘会弯折背后的画面' : '当前浏览器不支持，已自动使用磨砂效果'}</span></span><span class="end">${sw(s.refract && isChromium)}</span></button>
      <button class="set-row" data-f data-g="set" data-k="s-reduce" data-act="setT:reduce"><span class="main"><span class="t">减少动态效果</span><span class="s">关闭倾斜、回弹和背景缓慢移动</span></span><span class="end">${sw(s.reduce)}</span></button>
    </div>`;
  return `<h2>关于</h2><p class="lead">StreamBox v3 交互原型</p>
    <div class="group"><div class="set-row" data-f data-g="set" data-k="s-about"><dl class="kv">
      <dt>版本</dt><dd>3.0 设计原型</dd><dt>动画</dt><dd>GSAP 3.13</dd><dt>画布</dt><dd>1920 × 1080，按窗口等比缩放</dd><dt>插件</dt><dd>JAR 站点仅在 Android 设备显示</dd></dl></div></div>
    <div class="group-t">遥控器与键盘</div>
    <div class="keys"><span class="keycap"><kbd>方向键</kbd>移动焦点</span><span class="keycap"><kbd>OK</kbd>选择</span><span class="keycap"><kbd>长按 OK / 菜单键</kbd>片子的快捷操作</span><span class="keycap"><kbd>返回</kbd>逐层返回，首页连按两次退出</span><span class="keycap"><kbd>语音键</kbd>搜索片名</span></div>`;
}
const settings = {
  bd: 'soft',
  html() {
    return `<div class="win glass dark" data-in>
      <nav class="win-side"><h1>设置</h1>
        ${SET_SECS.map(x => `<button class="side-item ${x.k === S.setSec ? 'sel' : ''}" data-f data-g="side" data-dwell="1" data-k="side-${x.k}" data-act="sec:${x.k}" ${x.k === S.setSec ? 'data-init' : ''}><span class="ic" style="background:${x.c}">${icon(x.ic)}</span>${x.t}</button>`).join('')}
      </nav>
      <div class="win-main" data-vs data-padt="40" data-padb="60"><div class="inner" id="setMain">${setSection(S.setSec)}</div></div>
    </div>`;
  },
  mount(el) {
    setBackdrop(IMG.wide, { pos: '50% 50%' });
    initSwitches(el);
  },
  /* 返回：内容区 → 侧栏当前分区 → 顶部导航 */
  onBack() {
    if (F.cur && F.cur.closest('.win-main')) { focus($('.side-item.sel', view.lastElementChild)); return true; }
    return false;
  },
  act: {
    sec(el, k) {
      if (S.setSec === k) return;
      S.setSec = k;
      $$('.side-item').forEach(s => s.classList.toggle('sel', s === el));
      const main = $('#setMain');
      delete F.mem.set;
      gsap.to(main, {
        opacity: 0, y: -14, duration: .15, ease: 'power2.in',
        onComplete() { main.innerHTML = setSection(k); gsap.set(main, { y: 0 }); initSwitches(main); gsap.fromTo(main, { opacity: 0, y: 20 }, { opacity: 1, y: 0, duration: .5, ease: 'expo.out' }); },
      });
    },
    setT(el, key) {
      if (key === 'refract' && !isChromium) { bump(el, 'right'); return; }
      S.set[key] = !S.set[key];
      flip($('.sw', el), S.set[key]);
      if (key === 'refract') applyGlass();
      if (key === 'reduce') setTimeout(applyMotion, 450);
    },
    /* 多档选项：OK 打开从这一行长出来的选择浮层（左键要留给“回到侧栏”，所以不用左右改值） */
    setC(el, key) {
      const list = key === 'speed' ? ['0.75×', '1.0×', '1.25×', '1.5×', '2.0×'] : ['clear', 'std', 'frost'];
      const label = v => key === 'glass' ? GLASS_NAMES[v] : v;
      const [title, lead] = key === 'speed' ? ['默认播放速度', '每次开始播放时使用的速度，播放中仍可单独调整。'] : ['玻璃材质', '清透更通透，磨砂在亮画面上更容易看清文字。'];
      openLayer({
        from: el, w: 640,
        html: `<h2>${title}</h2><p class="lead">${lead}</p><div class="opt-list">${list.map(v => `<button class="opt-row ${v === S.set[key] ? 'sel' : ''}" data-f ${v === S.set[key] ? 'data-init' : ''} data-act="setPick:${key}:${v}"><span class="main"><span class="t">${label(v)}</span></span><span class="end"><span class="check">${icon('check')}</span></span></button>`).join('')}</div>`,
      });
    },
    srcToggle(el, name) {
      const x = SOURCES.find(s => s.name === name);
      if (x.st === 'local') { bump(el, 'right'); toast('荐片插件只能在 Android 设备上运行', 'phone', ''); return; }
      S.srcOn[name] = !S.srcOn[name];
      flip($('.sw', el), S.srcOn[name]);
    },
    syncCfg(el) {
      const s = $('#syncS');
      const ic = $('.end svg', el);
      s.innerHTML = '<span class="dot warn pulse"></span><span class="shimmer">正在更新配置目录</span>';
      if (ic && !S.set.reduce) gsap.fromTo(ic, { rotate: 0 }, { rotate: 720, duration: 1.4, ease: 'power2.inOut' });
      setTimeout(() => { s.innerHTML = '<span class="dot"></span>已同步  刚刚  23 个站点'; toast('配置目录已更新'); }, 1500);
    },
    addCfg(el) {
      let seed = 7; const rnd = () => (seed = (seed * 9301 + 49297) % 233280) / 233280;
      const cells = Array.from({ length: 441 }, (_, i) => {
        const x = i % 21, y = Math.floor(i / 21);
        const finder = (a, b) => x >= a && x < a + 7 && y >= b && y < b + 7;
        if (finder(0, 0) || finder(14, 0) || finder(0, 14)) {
          const fx = x < 7 ? x : x - 14, fy = y < 7 ? y : y - 14;
          const ring = fx === 0 || fx === 6 || fy === 0 || fy === 6, core = fx >= 2 && fx <= 4 && fy >= 2 && fy <= 4;
          return ring || core ? '<i></i>' : '<i class="o"></i>';
        }
        return rnd() > .52 ? '<i></i>' : '<i class="o"></i>';
      }).join('');
      openLayer({ from: el, w: 760, html: `<h2>添加配置源</h2><p class="lead">用手机相机扫描二维码，在手机上粘贴配置地址，电视会自动收到。</p><div class="qr">${cells}</div>
        <div class="opt-list"><button class="opt-row" data-f data-init data-act="cfgDone"><span class="main"><span class="t">我已在手机上提交</span><span class="s">没有手机时，也可以在电脑上打开 192.168.1.20:7788</span></span><span class="end">${icon('chevR')}</span></button></div>` });
    },
  },
};
ACT.setPick = (el, key, v) => {
  const row = M.from;
  $$('.opt-row', M.box).forEach(r => r.classList.toggle('sel', r === el));
  S.set[key] = v;
  if (key === 'glass') applyGlass();
  if (key === 'speed') P.speed = parseFloat(v);
  setTimeout(() => {
    closeLayer();
    const label = key === 'glass' ? GLASS_NAMES[v] : v;
    if (!row) return;
    $$('.mini-seg span', row).forEach(s => s.classList.toggle('on', s.textContent === label));
    const on = $('.mini-seg span.on', row);
    if (on && !S.set.reduce) gsap.fromTo(on, { scale: .7 }, { scale: 1, duration: .5, ease: 'elastic.out(1.2,.5)' });
  }, 160);
};
ACT.cfgDone = () => { closeLayer(); toast('已添加配置源，正在检测站点', 'link'); };
function initSwitches(root) { $$('.sw.on .k', root).forEach(k => gsap.set(k, { x: 38 })); }
/* 液态开关：先被拉长，再滑过去，最后回弹成圆 */
function flip(swEl, on) {
  if (!swEl) return;
  const k = $('.k', swEl);
  swEl.classList.toggle('on', on);
  gsap.killTweensOf(k);
  const tl = gsap.timeline({ defaults: { ease: 'power3.out' } });
  if (on) tl.to(k, { width: 54, duration: .14 }).to(k, { x: 22, duration: .2 }).to(k, { x: 38, width: 38, duration: .5, ease: 'elastic.out(1,.5)' });
  else tl.to(k, { x: 22, width: 54, duration: .14 }).to(k, { x: 0, duration: .2 }).to(k, { width: 38, duration: .5, ease: 'elastic.out(1,.5)' });
}

const PAGES = { home, library, live, mine, search, settings, detail, player };

/* ─────────────── 快捷菜单：长按 OK 或菜单键 ─────────────── */
let okHold = null;
const titleOf = el => el && el.dataset.id ? byId(el.dataset.id) : null;
function cardMenu(el) {
  const it = titleOf(el);
  if (!it) return;
  const id = it.id, pr = S.progress[id], fav = S.favs.has(id);
  const rows = [
    ['menuPlay', 'play', pr ? '继续播放' : '播放', pr ? progLabel(it) : ''],
    ['menuInfo', 'info', '查看详情', ''],
    ['menuFav', 'heart', fav ? '取消收藏' : '加入收藏', ''],
    ...(pr ? [['menuDrop', 'trash', '从继续观看中移除', '播放记录会一起删除']] : []),
  ];
  openLayer({
    from: el, w: 640,
    html: `<div class="cm-head"><img src="${IMG[it.poster]}" style="object-position:${it.pp};${fxOf(it)}" alt=""><div><h2>${esc(it.title)}</h2><p class="lead">${it.type}  ${it.year}  ${it.genre}</p></div></div>
      <div class="opt-list">${rows.map(([a, ic, t, s], i) => `<button class="opt-row" data-f ${i === 0 ? 'data-init' : ''} data-act="${a}:${id}"><span class="opt-ic">${icon(ic, ic === 'play' || (ic === 'heart' && fav) ? 'fill' : '')}</span><span class="main"><span class="t">${t}</span>${s ? `<span class="s">${s}</span>` : ''}</span></button>`).join('')}</div>`,
  });
}
ACT.menuPlay = (el, id) => { closeLayer(true); startPlayer(null, id); };
ACT.menuInfo = (el, id) => { closeLayer(true); go('detail', { id }); };
ACT.menuFav = (el, id) => {
  closeLayer();
  toggleFav(null, id);
  const fav = S.favs.has(id), ff = $('#fFav');
  if (ff && S.featured && S.featured.id === id) { ff.classList.toggle('faved', fav); $('svg', ff).classList.toggle('fill', fav); }
};
ACT.menuDrop = (el, id) => { closeLayer(); dropProgress(id); };
/* 从继续观看移除：卡片先缩小淡出，再收起所占的位置；焦点移到相邻项 */
function dropProgress(id) {
  delete S.progress[id];
  const pg = view.lastElementChild;
  const els = $$(`.card[data-act^="resume:"][data-id="${id}"], .opt-row[data-g="m-hist"][data-id="${id}"]`, pg);
  if (els.includes(F.cur)) {
    const c = F.cur, sib = el => { while (el && !el.matches('[data-f]')) el = el.nextElementSibling; return el; };
    let n = sib(c.nextElementSibling);
    if (!n) { n = c.previousElementSibling; while (n && !n.matches('[data-f]')) n = n.previousElementSibling; }
    if (n) focus(n, { instant: true }); else focusDefault();
  }
  els.forEach(e => {
    e.removeAttribute('data-f');
    const wide = e.classList.contains('card');
    gsap.to(e, { opacity: 0, scale: .8, duration: .3, ease: 'power2.in' });
    gsap.to(e, wide ? { width: 0, marginRight: -30, duration: .45, delay: .25, ease: 'expo.inOut', onComplete: () => e.remove() }
      : { height: 0, minHeight: 0, marginTop: -6, duration: .4, delay: .25, ease: 'expo.inOut', onComplete: () => e.remove() });
  });
  const n = Object.keys(S.progress).length;
  $$('.shelf[data-i="0"] h2 small, .mine-sec:first-child h2 small', pg).forEach(s => { s.textContent = `${n} 部`; });
  toast('已从继续观看中移除', 'trash', '');
}

/* ─────────────── 输入 ─────────────── */
/* 遥控器按键 → 动作。浏览器里用键盘模拟：P 播放/暂停，M 菜单，[ ] 上一集/下一集，PageUp/PageDown 换台 */
const REMOTE = {
  ArrowUp: 'up', ArrowDown: 'down', ArrowLeft: 'left', ArrowRight: 'right',
  Enter: 'ok', Select: 'ok', ' ': 'ok',
  Escape: 'back', Backspace: 'back', GoBack: 'back', BrowserBack: 'back',
  MediaPlayPause: 'playpause', MediaPlay: 'playpause', MediaPause: 'playpause',
  ContextMenu: 'menu', ChannelUp: 'chUp', PageUp: 'chUp', ChannelDown: 'chDown', PageDown: 'chDown',
  MediaTrackNext: 'next', MediaTrackPrevious: 'prev', MediaFastForward: 'ff', MediaRewind: 'rw',
};
const PLAYER_KEYS = { ' ': 'playpause', p: 'playpause', m: 'menu', ']': 'next', '[': 'prev' };
function remoteOf(e) {
  if (e.metaKey || e.ctrlKey || e.altKey) return null;
  if (route && route.name === 'player' && PLAYER_KEYS[e.key.toLowerCase()]) return PLAYER_KEYS[e.key.toLowerCase()];
  return REMOTE[e.key] || null;
}
addEventListener('keydown', e => {
  if (exited) { location.reload(); return; }
  if (booting) { finishBoot(); e.preventDefault(); return; }
  const r = remoteOf(e);
  if (!M.open && page && page.onKey && page.onKey(e, r)) { e.preventDefault(); return; }
  if (M.open && route && route.name === 'player') kickUi();
  if (!r) return;
  e.preventDefault();
  if (r === 'up' || r === 'down' || r === 'left' || r === 'right') move(r);
  else if (r === 'ok') {
    // 片子（卡片、榜单、记录）：松手才算点按；按住超过 0.45 秒打开快捷菜单
    if (!M.open && titleOf(F.cur)) {
      if (!e.repeat) okHold = { el: F.cur, t: performance.now(), done: false };
      else if (okHold && !okHold.done && performance.now() - okHold.t > 450) { okHold.done = true; cardMenu(okHold.el); }
      return;
    }
    if (e.repeat && !(F.cur && F.cur.classList.contains('key'))) return; // 按住 OK 不连发（键盘按键除外）
    activate(F.cur);
  }
  else if (r === 'back') back();
  else if (r === 'menu' && !M.open) cardMenu(F.cur);
});
addEventListener('keyup', e => {
  const r = remoteOf(e);
  if (r === 'ok' && okHold) { const h = okHold; okHold = null; if (!h.done && F.cur === h.el) activate(h.el); return; }
  page && page.onKeyUp && page.onKeyUp(e, r);
});
stage.addEventListener('pointerover', e => {
  const el = e.target.closest('[data-f]');
  if (!el || el === F.cur) return;
  if (M.open && !M.box.contains(el)) return;
  pointerMode = true;
  focus(el, { pointer: true });
});
stage.addEventListener('click', e => {
  const el = e.target.closest('[data-f]');
  if (!el) return;
  if (M.open && !M.box.contains(el)) return;
  focus(el, { pointer: true });
  activate(el);
});
stage.addEventListener('pointermove', e => {
  if (route && route.name === 'player') kickUi();
  const g = e.target.closest('.glass');
  if (g) {
    const r = g.getBoundingClientRect();
    g.style.setProperty('--sx', ((e.clientX - r.left) / r.width * 100).toFixed(1) + '%');
    g.style.setProperty('--sy', ((e.clientY - r.top) / r.height * 100 - 30).toFixed(1) + '%');
  }
  const c = e.target.closest('.card.is-f');
  if (c && !S.set.reduce) {
    const m = $('.media', c), r = m.getBoundingClientRect();
    const px = (e.clientX - r.left) / r.width - .5, py = (e.clientY - r.top) / r.height - .5;
    m.style.rotate = `${-py} ${px} 0 ${Math.hypot(px, py) * 16}deg`;
    m.style.setProperty('--gx', (px + .5) * 100 + '%'); m.style.setProperty('--gy', (py + .5) * 100 + '%');
  }
});
stage.addEventListener('pointerout', e => {
  const c = e.target.closest('.card');
  if (c && !c.contains(e.relatedTarget)) { const m = $('.media', c); if (m) m.style.rotate = ''; }
});
stage.addEventListener('wheel', e => {
  const vs = e.target.closest('[data-vs]');
  if (!vs) return;
  const inner = vs.firstElementChild;
  const y = gsap.getProperty(inner, 'y') || 0;
  const ny = Math.max(Math.min(0, y - e.deltaY / SCALE), Math.min(0, vs.clientHeight - inner.scrollHeight));
  gsap.to(inner, { y: ny, duration: .5, ease: 'expo.out', overwrite: true });
}, { passive: true });

/* ─────────────── 启动：水滴凝聚，再落到导航里 ─────────────── */
let booting = true, bootTl = null;
function finishBoot() {
  if (!booting) return;
  booting = false;
  bootTl && bootTl.kill();
  const b = $('#boot');
  const drop = $('.drop', b), target = $('.orn-mini .drop', orn);
  if (!S.set.reduce && target) {
    const r = sRect(target), d = sRect(drop);
    gsap.to($('.word', b), { opacity: 0, duration: .2 });
    gsap.to(drop, { x: (r.x + r.w / 2) - (d.x + d.w / 2), y: (r.y + r.h / 2) - (d.y + d.h / 2), scale: r.w / d.w, duration: .85, ease: 'expo.inOut' });
    gsap.set(target, { opacity: 0 });
    gsap.to(target, { opacity: 1, duration: .1, delay: .8 });
    gsap.to(b, { backgroundColor: 'rgba(3,4,7,0)', duration: .9, ease: 'power2.inOut', onComplete: () => b.remove() });
    gsap.fromTo(orn, { opacity: 0, scale: .6 }, { opacity: 1, scale: 1, duration: .8, delay: .6, ease: 'elastic.out(1,.6)' });
  } else b.remove();
  enter(view.lastElementChild, .45);
  const hint = $('#hint');
  gsap.fromTo(hint, { opacity: 0, y: 20 }, { opacity: 1, y: 0, duration: .6, delay: 1.4, ease: 'expo.out' });
  gsap.to(hint, { opacity: 0, y: 20, duration: .5, delay: 7 });
}
function boot() {
  buildRefractionMap();
  applyGlass(); applyMotion();
  ornBuild();
  render('home', {}, { noEnter: true });
  $$('[data-in]', view).forEach(n => gsap.set(n, { opacity: 0 }));
  if (S.set.reduce) { finishBoot(); return; }
  const b = $('#boot'), drop = $('.drop', b), word = $('.word', b);
  bootTl = gsap.timeline({ onComplete: finishBoot })
    .fromTo(drop, { scale: 0, filter: 'blur(24px)' }, { scale: 1, filter: 'blur(0px)', duration: 1, ease: 'elastic.out(1,.55)' })
    .fromTo(word, { opacity: 0, y: 14 }, { opacity: 1, y: 0, duration: .6, ease: 'expo.out' }, '-=.55')
    .to({}, { duration: .5 });
}
boot();
