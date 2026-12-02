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
  kb: '<rect x="2.5" y="6" width="19" height="12" rx="2.6"/><path d="M6.5 10h.01M10 10h.01M14 10h.01M17.5 10h.01M8 14h8"/>',
  bell: '<path d="M6.5 16.5V11a5.5 5.5 0 0 1 11 0v5.5l1.5 1.5H5z"/><path d="M10 20.2a2.2 2.2 0 0 0 4 0"/>',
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
/* 真实数据压力测试：地址后面加 ?long，把《星海来信》换成很长的片名、简介和演职员，检查版面会不会被撑破 */
if (/[?&]long\b/.test(location.search)) Object.assign(byId('xhlx'), {
  title: '星海来信：寄往第七颗行星的最后一封信',
  desc: '深空观测站在一封寄错的信里，发现了一段来自第七颗行星的坐标。年轻的通讯员带着半份星图出发，穿过三条废弃航道、两座失联的中继站，一路收集被遗忘的回信。她渐渐明白，这些信并不是寄给某个人的，而是寄给所有还在等待回音的人。十二集里，每一集都是一封信，也是一段关于离开、等待与重逢的旅程。',
  dir: '林知远 / Margaret Holloway-Ainsworth / 佐佐木健太郎',
  cast: '沈星河 / 顾清辞 / Alexander Montgomery-Whitfield / 欧阳慕白 / 司徒静怡 / 宇文朔',
});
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
  set: { glass: 'std', fx: 'auto', reduce: false, hw: true, speed: '1.0×', autoNext: true, skip: true, chUp: 'prev' }, // chUp：直播上键换到上一台（台号减小）还是下一台
  q: '', kw: '', res: null, recent: ['星海来信', '寂静群山', '潮汐之下'], // q：键盘输入的首字母；kw：真正去站点搜的中文片名
  lib: { cat: '全部', sort: '评分最高' },
  liveCh: 'c2', liveGrp: '全部', resv: new Set(), // resv：预约的节目（频道 id:第几档）
  setSec: 'sources',
};
const reducePref = matchMedia('(prefers-reduced-motion: reduce)').matches;
const isChromium = /Chrome\//.test(navigator.userAgent);
if (reducePref) S.set.reduce = true;

/* 界面效果分档：越往后越省 GPU。电视上最贵的是实时模糊和折射，所以分档主要砍这两样。
   full  完整：所有玻璃实时模糊；导航、按钮和播放控件的边缘有折射和色散；背景缓慢推拉；卡片扫光用混合模式。
   mid   均衡：保留实时模糊；去掉折射色散、背景推拉和混合模式；视频上的控件和浮层下的遮罩不再模糊。
   lite  流畅：不做任何实时模糊。背景图换了才模糊一次存成图，直接叠在背景上的玻璃取这张图对应的一块；
              叠在卡片、视频、浮层或其他玻璃上的，改用更实的深色填充；阴影变小且不做动画。
   auto  自动：电视和盒子用流畅，手机和平板用均衡，电脑用完整（正式客户端按真机测速结果再细分）。
   地址后加 ?fx=lite / mid / full 可以直接用指定档位打开。 */
const FX_NAMES = { auto: '自动', full: '完整', mid: '均衡', lite: '流畅' };
const FX_DESC = {
  full: '实时模糊，边缘折射和色散，背景缓慢移动',
  mid: '保留实时模糊，去掉折射、色散和背景移动',
  lite: '不做实时模糊，换页和滚动最稳',
};
function autoFx() {
  const ua = navigator.userAgent;
  if (/Android TV|GoogleTV|BRAVIA|SmartTV|SMART-TV|Tizen|Web0S|HbbTV|CrKey|AFT[A-Z]|MiTV|MIBOX/i.test(ua) || (navigator.deviceMemory && navigator.deviceMemory <= 2)) return 'lite';
  if (/Android|iPhone|iPad|Mobile/i.test(ua)) return 'mid';
  return 'full';
}
const fxNow = () => S.set.fx === 'auto' ? autoFx() : S.set.fx;
const fxQ = new URLSearchParams(location.search).get('fx');
if (FX_NAMES[fxQ]) S.set.fx = fxQ;
const fxSub = () => S.set.fx === 'auto' ? `按设备自动选择，当前为“${FX_NAMES[autoFx()]}”` : FX_DESC[S.set.fx];
/* 只有完整档才对文字和画面做模糊过渡（动画化的模糊半径很贵） */
const blurTo = v => fxNow() === 'full' ? { filter: `blur(${v}px)` } : {};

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
  const fx = fxNow();
  stage.dataset.glass = S.set.glass;
  stage.dataset.fx = fx;
  stage.classList.toggle('refract', fx === 'full' && isChromium);
  if (bdCur) kenBurns(bdCur);
  BDB.key = '';
  bdbBuild();
  bdbKick();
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
        opacity: 1, scale: 1, duration: instant ? 0 : .6, ease: 'power2.out',
        onComplete: () => { $$('.bd', bdEl).forEach(o => { if (o !== img) { gsap.killTweensOf(o); o.remove(); } }); },
      });
      kenBurns(img);
      bdbBuild();
    };
    (img.decode ? img.decode() : Promise.resolve()).then(show, show);
  };
  instant ? run() : (bdTimer = setTimeout(run, 150));
}
const setMode = m => { stage.dataset.bd = m; bdbBuild(); };
/* 背景缓慢推拉：只在完整档。它让整屏每帧都在变，叠在上面的实时模糊也就每帧都要重算 */
let bdPan = null;
function kenBurns(img) {
  const want = !S.set.reduce && fxNow() === 'full';
  const same = bdPan && bdPan.targets()[0] === img;
  if (want && same) return;
  if (bdPan) {
    bdPan.kill(); bdPan = null;
    if (same) gsap.to(img, { scale: 1, xPercent: 0, duration: .4, ease: 'power2.out' });
  }
  if (want) bdPan = gsap.to(img, { scale: 1.05, xPercent: -1.2, duration: 26, ease: 'sine.inOut', yoyo: true, repeat: -1, delay: 1.2 });
}

/* ─────────────── 流畅档：预模糊背景 ───────────────
   不做实时模糊。背景图（连同上面的遮罩渐变）缩到 1/4 模糊一次存成一张图，背景或模式变了才重算；
   直接叠在背景上的玻璃把这张图里自己身后的那一块铺在底下，看起来和实时模糊几乎一样。
   原型里靠按键后短时间逐帧对齐位置；正式客户端里玻璃组件绘制时本来就知道自己的位置，没有这笔开销。 */
const BDB = { key: '', raf: 0, until: 0 };
const bdbEligible = el => !el.parentElement.closest('.glass, .card, .player, .layer, .toast-wrap') && !el.classList.contains('hint');
function bdbBuild() {
  if (fxNow() !== 'lite') return;
  const img = bdCur && bdCur.complete && bdCur.naturalWidth ? bdCur : null, mode = stage.dataset.bd;
  const key = `${img ? img.dataset.key : ''}|${mode}|${S.set.glass}`;
  if (key === BDB.key) return;
  BDB.key = key;
  const W = 480, H = 270, c = document.createElement('canvas'); c.width = W; c.height = H;
  const ctx = c.getContext('2d');
  ctx.fillStyle = '#05070b'; ctx.fillRect(0, 0, W, H);
  if (img && mode !== 'none') {
    const cs = getComputedStyle(stage);
    const gBlur = parseFloat(cs.getPropertyValue('--g-blur')) || 24, gSat = cs.getPropertyValue('--g-sat').trim() || '175%';
    const modeF = { soft: 'blur(14px) saturate(1.5) brightness(.55)', dim: 'blur(2.5px) saturate(1.2) brightness(.42)' }[mode] || '';
    // 和 .bd 一样：铺满 inset:-2% 的框，object-fit: cover + object-position
    const bx = -.02 * W, by = -.02 * H, bw = 1.04 * W, bh = 1.04 * H;
    const k = Math.max(bw / img.naturalWidth, bh / img.naturalHeight), dw = img.naturalWidth * k, dh = img.naturalHeight * k;
    const [px, py] = (img.style.objectPosition || '50% 50%').split(' ').map(v => parseFloat(v) / 100);
    ctx.filter = `${img.style.getPropertyValue('--fx') || ''} ${modeF} blur(${gBlur / 4}px) saturate(${gSat}) brightness(1.04)`;
    ctx.drawImage(img, bx + (bw - dw) * px, by + (bh - dh) * py, dw, dh);
    ctx.filter = 'none';
    // 遮罩渐变（.scrim-l / -b / -t）也画进去，否则玻璃会比旁边亮一截
    const a = { soft: [.55, .55, 1] }[mode] || [1, 1, 1];
    const scrim = (x0, y0, x1, y1, stops, al) => {
      const g = ctx.createLinearGradient(x0, y0, x1, y1);
      stops.forEach(([o, v]) => g.addColorStop(o, `rgba(3,5,9,${v})`));
      ctx.globalAlpha = al; ctx.fillStyle = g; ctx.fillRect(0, 0, W, H);
    };
    scrim(0, 0, W, 0, [[0, .78], [.34, .42], [.62, 0]], a[0]);
    scrim(0, H, 0, 0, [[0, .86], [.34, .4], [.58, 0]], a[1]);
    scrim(0, 0, 0, H, [[0, .5], [.18, 0]], a[2]);
    ctx.globalAlpha = 1;
  }
  let url = '';
  try { url = c.toDataURL('image/jpeg', .86); } catch (e) { /* file:// 打开时画布被污染，退回纯色 */ }
  stage.style.setProperty('--bdb', url ? `url(${url})` : 'none');
  bdbKick();
}
function bdbSync() {
  const lite = fxNow() === 'lite';
  $$('.glass', stage).forEach(el => {
    const on = lite && bdbEligible(el);
    if (el.classList.contains('bdc') !== on) el.classList.toggle('bdc', on);
    if (!on) return;
    const r = sRect(el);
    el.style.setProperty('--bdx', -r.x.toFixed(1) + 'px'); el.style.setProperty('--bdy', -r.y.toFixed(1) + 'px');
  });
}
function bdbKick(ms = 800) {
  if (fxNow() !== 'lite') { if (stage.querySelector('.glass.bdc')) bdbSync(); return; }
  BDB.until = Math.max(BDB.until, performance.now() + ms);
  if (BDB.raf) return;
  const step = () => { bdbSync(); BDB.raf = performance.now() < BDB.until ? requestAnimationFrame(step) : 0; };
  BDB.raf = requestAnimationFrame(step);
}
addEventListener('resize', () => bdbKick());

/* 片名适配：先在一行里缩小字号（不小于 min）；还放不下就改成两行、字号减半，
   两行的总高度和原来一行差不多，下面的按钮和内容行不会被挤开。超过两行显示省略号。 */
function fitTitle(h, min) {
  if (!h) return;
  h.classList.add('fit');
  h.classList.remove('two');
  h.style.fontSize = '';
  const max = parseFloat(getComputedStyle(h).fontSize), w = h.clientWidth;
  if (!w || h.scrollWidth <= w + 1) return;
  const s = Math.floor(max * w / h.scrollWidth);
  if (s >= min) { h.style.fontSize = s + 'px'; return; }
  h.classList.add('two');
  h.style.fontSize = Math.round(max * .5) + 'px';
}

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
  // 输入框（中文输入）拿到焦点时同时获得真实的键盘焦点；离开时交还给焦点引擎
  if (el.tagName === 'INPUT') el.focus({ preventScroll: true });
  else if (document.activeElement && document.activeElement.tagName === 'INPUT') document.activeElement.blur();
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

/* 在滚动列表里移动时先在同一个列表里找，到列表尽头才离开。
   连按方向键时列表的滚动动画还没走完，当前项可能一半压在上面的控件下面，不这样焦点会被那个控件抢走。 */
function pick(dir, cur, list) {
  const vs = !list && cur.closest('[data-vs]');
  if (vs) {
    const own = pickFrom(dir, cur, focusables().filter(el => vs.contains(el)));
    if (own) return own;
  }
  return pickFrom(dir, cur, list);
}
function pickFrom(dir, cur, list) {
  const a = rectOf(cur), horiz = dir === 'left' || dir === 'right';
  let best = null, bestScore = Infinity;
  for (const el of (list || focusables())) {
    if (el === cur) continue;
    // 滚动列表里被裁到可视区外的项，只有焦点已经在同一个列表里时才能走过去（列表会跟着滚）；
    // 否则它们虽然看不见，却叠在别的控件上，会被方向键“隔空”选中
    const vs = el.closest('[data-vs]');
    if (vs && !vs.contains(cur)) {
      const v = vs.getBoundingClientRect(), e = el.getBoundingClientRect(), cy = e.top + e.height / 2;
      if (cy < v.top || cy > v.bottom) continue;
    }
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
  const root = M.open ? M.box : view.lastElementChild || view; // 只在当前页里找，旧页面可能还在淡出
  focus($('[data-init]', root) || $('[data-f]', root), { instant: true });
}

/* 边界回弹：到头时元素向该方向轻推后弹回 */
function bump(el, dir) {
  if (S.set.reduce) return;
  const d = { left: '-14px 0', right: '14px 0', up: '0 -10px', down: '0 10px' }[dir];
  el.animate([{ translate: '0 0' }, { translate: d, offset: .3 }, { translate: '0 0' }], { duration: 260, easing: 'cubic-bezier(.3,1.5,.5,1)' });
}
function press(el) {
  if (S.set.reduce || !el) return;
  el.animate([{ scale: '1' }, { scale: '.93', offset: .35 }, { scale: '1' }], { duration: 180, easing: 'cubic-bezier(.3,1.4,.5,1)' });
}

/* 卡片惯性：沿进入方向倾斜后回弹 */
function cardArrive(el, dir) {
  const m = $('.media', el);
  if (!m || S.set.reduce || !dir) return;
  const a = { right: ['y', -10], left: ['y', 10], down: ['x', 8], up: ['x', -8] }[dir];
  m.animate([
    { rotate: `${a[0]} ${a[1]}deg` }, { rotate: `${a[0]} ${-a[1] * .35}deg`, offset: .45 },
    { rotate: `${a[0]} ${a[1] * .1}deg`, offset: .75 }, { rotate: `${a[0]} 0deg` },
  ], { duration: 420, easing: 'cubic-bezier(.2,.8,.2,1)' });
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
  if (nx !== x) gsap.to(track, { x: nx, duration: instant ? 0 : .4, ease: 'expo.out', overwrite: true });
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
  if (Math.abs(ny - y) > .5) gsap.to(inner, { y: ny, duration: instant ? 0 : .4, ease: 'expo.out', overwrite: true });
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
  gsap.fromTo(orn, { width: w0 }, { width: w1, duration: .34, ease: 'expo.out', clearProps: 'width' });
  gsap.fromTo(orn, { scaleY: 1, scaleX: 1 }, {
    keyframes: [{ scaleY: open ? .84 : 1.08, scaleX: open ? 1.03 : .97, duration: .08, ease: 'power2.out' }, { scaleY: 1, scaleX: 1, duration: .26, ease: 'back.out(2)' }],
  });
  const items = open ? $$('.orn-full > *', orn) : [$('.orn-mini', orn)];
  gsap.fromTo(items, { opacity: 0, x: open ? -18 : 10, scale: .88 }, { opacity: 1, x: 0, scale: 1, duration: .26, stagger: .015, ease: 'expo.out', delay: .02, clearProps: 'opacity,transform' });
  if (open) placeLens($('.tab.sel', orn), true);
}
function placeLens(target, instant) {
  const lens = $('.tabs .lens', orn);
  if (!lens) return;
  if (!target || !target.classList.contains('tab')) { gsap.to(lens, { opacity: 0, scale: .6, duration: .18 }); return; }
  slideLens(lens, target, instant);
}
/* 液态透镜：位移的同时被拉伸、压扁，再弹回 */
function slideLens(lens, target, instant) {
  const x = target.offsetLeft, w = target.offsetWidth;
  const cx = gsap.getProperty(lens, 'x'), dist = Math.abs(x - cx);
  if (instant || S.set.reduce) { gsap.set(lens, { x, width: w, opacity: 1, scale: 1 }); return; }
  gsap.to(lens, { x, width: w, opacity: 1, duration: .22, ease: 'expo.out', overwrite: 'auto' });
  if (dist > 4) {
    gsap.fromTo(lens, { scaleY: 1, scaleX: 1 }, {
      keyframes: [{ scaleY: .78, scaleX: 1 + Math.min(dist / 500, .3), duration: .07, ease: 'power2.out' }, { scaleY: 1, scaleX: 1, duration: .22, ease: 'back.out(2.2)' }],
    });
  } else gsap.to(lens, { scale: 1, duration: .18 });
}
function navShow(show) {
  stage.dataset.nav = show ? '1' : '0'; // 有导航的页面，Toast 挪到右上角，不和导航抢位置
  const hidden = ornWrap.dataset.hidden === '1';
  if (show === !hidden) return;
  ornWrap.dataset.hidden = show ? '0' : '1';
  bdbKick(600);
  gsap.to(orn, show
    ? { y: 0, scale: 1, opacity: 1, duration: .34, ease: 'back.out(1.6)', delay: .05 }
    : { y: -40, scale: .5, opacity: 0, duration: .22, ease: 'power2.in' });
}

/* ─────────────── 浮层：从触发按钮“长”出来 ─────────────── */
/* 浮层是一个栈：从菜单里打开的二级菜单（如 播放设置 → 字幕）叠在上面，返回键只退一层；
   选中某一项则整栈关闭。M 总是指向栈顶，M.stack 里是被盖住的上级。 */
const M = { open: false, stack: [] };
let layerSub = false; // 置为 true 时，下一次 openLayer 作为当前浮层的二级菜单打开
function openLayer({ html, kind = 'sheet', from = null, w = 820, onClose = null }) {
  const sub = layerSub && M.open;
  layerSub = false;
  let dim;
  if (sub) {
    // 上级浮层留在原处但隐藏、不可聚焦，返回时原样恢复（含焦点位置）
    const parent = { box: M.box, from: M.from, prev: M.prev, onClose: M.onClose, kind: M.kind, pick: M.pick, focus: F.cur };
    M.stack.push(parent);
    parent.box.inert = true;
    gsap.to(parent.box, { opacity: 0, duration: .18, ease: 'power2.in', overwrite: true });
    dim = M.dim;
  } else {
    if (M.open) closeLayer(true);
    layerEl.innerHTML = '';
    layerEl.classList.add('on');
    dim = document.createElement('div'); dim.className = 'dim';
    layerEl.append(dim);
    dim.addEventListener('click', () => closeLayer());
    gsap.to(dim, { opacity: 1, duration: .28, ease: 'power2.out' });
  }
  const box = document.createElement('div'); box.className = `${kind} glass dark`;
  box.innerHTML = `<div class="content">${html}</div>`;
  layerEl.append(box);
  Object.assign(M, { open: true, box, dim, from, prev: F.cur, onClose, kind, pick: null });
  const content = box.firstElementChild;
  if (kind === 'sheet') {
    box.style.width = w + 'px';
    const bh = box.offsetHeight, tx = (1920 - w) / 2, ty = Math.max(60, (1080 - bh) / 2);
    gsap.set(box, { x: tx, y: ty });
    if (from && from.isConnected && !sub && !S.set.reduce) {
      const r = sRect(from);
      gsap.from(box, { x: r.x, y: r.y, scaleX: r.w / w, scaleY: r.h / bh, duration: .38, ease: 'expo.out' });
      gsap.from(box, { borderRadius: Math.min(r.h / 2, 40), duration: .38, ease: 'expo.out' });
    } else gsap.from(box, { y: ty + 60, scale: .94, opacity: 0, duration: .34, ease: 'expo.out' });
    gsap.from(content, { opacity: 0, y: 14, duration: .26, delay: .08, ease: 'expo.out' });
  } else {
    gsap.from(box, { x: 640, duration: .36, ease: 'expo.out' });
    gsap.from($$('[data-f], h2', content), { opacity: 0, x: 40, duration: .26, stagger: .012, delay: .04, ease: 'expo.out' });
  }
  const first = $('[data-init]', box) || $('[data-f]', box);
  focus(first, { instant: true });
}
/* 返回键：有上级浮层就退回上级（焦点回到打开二级菜单的那一行），否则关闭 */
function popLayer() {
  if (!M.open) return;
  if (!M.stack.length) { closeLayer(); return; }
  const child = M.box, kind = M.kind, onClose = M.onClose;
  const parent = M.stack.pop();
  const gone = () => child.remove();
  if (kind === 'drawer') gsap.to(child, { x: 640, duration: .26, ease: 'expo.in', onComplete: gone });
  else gsap.to(child, { opacity: 0, scale: .95, duration: .18, onComplete: gone });
  Object.assign(M, { box: parent.box, from: parent.from, prev: parent.prev, onClose: parent.onClose, kind: parent.kind, pick: parent.pick });
  parent.box.inert = false;
  gsap.to(parent.box, { opacity: 1, duration: .26, delay: .06, ease: 'expo.out', overwrite: true });
  const t = parent.focus && parent.focus.isConnected ? parent.focus : $('[data-init]', parent.box) || $('[data-f]', parent.box);
  focus(t, { instant: true });
  onClose && onClose();
}
function closeLayer(instant) {
  if (!M.open) return;
  const parents = M.stack.splice(0);
  const { box, dim, kind } = M;
  // 整栈关闭时，焦点和收回动画都回到最初打开浮层的那个元素
  const prev = (parents[0] || M).prev, from = parents.length ? null : M.from;
  const onClose = () => [M.onClose, ...parents.map(p => p.onClose).reverse()].forEach(fn => fn && fn());
  M.open = false;
  parents.forEach(p => p.box.remove());
  const done = () => { box.remove(); dim.remove(); if (!M.open) layerEl.classList.remove('on'); };
  if (instant) done();
  else {
    if (kind === 'sheet' && from && from.isConnected && !S.set.reduce) {
      const r = sRect(from), bw = box.offsetWidth, bh = box.offsetHeight;
      gsap.to(box.firstElementChild, { opacity: 0, duration: .12 });
      gsap.to(box, { x: r.x, y: r.y, scaleX: r.w / bw, scaleY: r.h / bh, opacity: 0, duration: .3, ease: 'expo.inOut' });
    } else if (kind === 'drawer') gsap.to(box, { x: 640, duration: .26, ease: 'expo.in' });
    else gsap.to(box, { opacity: 0, scale: .95, duration: .2 });
    gsap.to(dim, { opacity: 0, duration: .26, delay: .04, onComplete: done });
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
    .fromTo(toastEl, { width: 76, opacity: 0, y: -30, scale: .4 }, { opacity: 1, y: 0, scale: 1, duration: .28, ease: 'back.out(2.2)' })
    .to(toastEl, { width: full, duration: .3, ease: 'expo.out' }, '-=.1')
    .fromTo(tt, { opacity: 0, x: -10 }, { opacity: 1, x: 0, duration: .2 }, '-=.25')
    .to(tt, { opacity: 0, duration: .2 }, '+=2.2')
    .to(toastEl, { width: 76, duration: .22, ease: 'power3.in' }, '-=.05')
    .to(toastEl, { opacity: 0, scale: .4, y: -20, duration: .2, ease: 'power2.in' });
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
    x: 0, y: 0, width: 1920, height: 1080, borderRadius: 0, duration: .42, ease: 'expo.inOut',
    onComplete() {
      setBackdrop(src, { pos, fx, instant: true });
      gsap.to(fly, { opacity: 0, duration: .25, onComplete: () => fly.remove() });
    },
  });
  // 卡片放大期间旧页面还在屏幕上，按键会落到它上面，所以整个放大过程不响应按键
  lockKeys(420);
  setTimeout(() => then(true), 210);
}
/* 转场锁：锁住期间的按键直接丢掉（不排队），免得转场结束后焦点连跳好几格 */
let lockUntil = 0;
const lockKeys = ms => { lockUntil = Math.max(lockUntil, performance.now() + ms); };
const keysLocked = () => performance.now() < lockUntil;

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
  if (M.open) { popLayer(); return; }
  if (NUM.buf) { chNumDone(true); return; } // 正在输入台号：返回键先取消输入
  if (page && page.onBack && page.onBack()) return;
  if (route && ROOTS.includes(route.name)) { rootBack(); return; }
  leaveRoute();
}
function leaveRoute() {
  const prev = stack.pop();
  // 在播放器里换过台再返回，频道列表的焦点落在最后看的那个台，而不是进来时的那个
  if (prev && prev.name === 'live' && route && route.name === 'player' && route.params.ch) prev.k = 'ch-' + S.liveCh;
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
  $$('[data-vs]', pg).forEach(vs => gsap.to(vs.firstElementChild, { y: 0, duration: .4, ease: 'expo.out', overwrite: true }));
  $$('.track', pg).forEach(t => gsap.to(t, { x: 0, duration: .4, ease: 'expo.out', overwrite: true }));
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
  if (NUM.buf && (!route || route.name !== name)) chNumDone(true); // 换到别的页面时丢掉没输完的台号
  if (old) {
    const outs = $$('[data-in]', old);
    gsap.to(outs.length ? outs : old, {
      opacity: 0, y: opts.back ? 24 : -18, duration: .2, ease: 'power2.in', stagger: .01,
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
  if (!opts.noEnter) enter(el, opts.morph ? .2 : (old ? .08 : 0));
  // 在导航上停留切换分区时焦点留在导航上（四个标签和搜索 / 设置图标一样），按下键才进入页面
  const keepNav = opts.keepNav ? $(`[data-k="tab-${name}"], [data-k="nav-${name}"]`, orn) : null;
  const target = keepNav || (opts.k && $(`[data-k="${CSS.escape(opts.k)}"]`, el)) || $('[data-init]', el) || $('[data-f]', el);
  focus(target, { instant: true, pointer: !!keepNav });
  bdbKick(1000);
}
function enter(el, delay = 0) {
  const ins = $$('[data-in]', el);
  gsap.fromTo(ins, { opacity: 0, y: 24 }, { opacity: 1, y: 0, duration: .4, ease: 'expo.out', stagger: .03, delay, clearProps: 'opacity,transform' });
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
      if (!S.set.reduce) gsap.fromTo(ic, { scale: on ? .3 : 1.3 }, { scale: 1, duration: .3, ease: 'back.out(2.4)' });
    }
    const lbl = $('.lbl', el); if (lbl) lbl.textContent = on ? '已收藏' : '收藏';
  }
  toast(on ? '已加入收藏' : '已从收藏移除', 'heart', on ? 'ok' : '');
}

/* ─────────────── 卡片 ─────────────── */
function card(it, { kind = 'poster', g, k, cap = false, act, badge = null } = {}) {
  const src = kind === 'wide' ? IMG[it.bd] : IMG[it.poster];
  const pos = kind === 'wide' ? it.bp : it.pp;
  const pr = S.progress[it.id];
  return `<button class="card ${kind}" data-f data-g="${g}" data-k="${k}" data-id="${it.id}" data-act="${act || 'detail:' + it.id}" aria-label="${esc(it.title)}">
    <div class="media"><img src="${src}" style="object-position:${pos};${fxOf(it)}" alt="" decoding="async">${kind === 'poster' ? `<span class="ptitle"><span class="pt">${esc(it.title)}</span><small>${it.type}  ${it.year}</small></span>` : ''}<span class="glare"></span><span class="sheen"></span>
      ${kind === 'wide' && pr ? `<div class="label glass"><span>${progLabel(it)}</span><span class="bar"><i style="width:${pr.p * 100}%"></i></span></div>` : ''}${badge != null ? `<span class="badge glass dark">${esc(badge)}</span>` : ''}
    </div>${cap ? `<span class="cap">${esc(it.title)}</span>` : ''}</button>`;
}

/* ═══════════════ 页面 ═══════════════ */

/* 首页：焦点在哪部片子，舞台就属于哪部片子 */
// 空行不渲染（新用户没有观看记录时就没有“继续观看”）
const SHELVES = () => [
  { key: 'cont', t: '继续观看', sub: `${Object.keys(S.progress).length} 部`, kind: 'wide', items: Object.keys(S.progress).map(byId), act: 'resume' },
  { t: '本周精选', sub: '按评分', items: [...T].sort((a, b) => b.score - a.score).slice(0, 10) },
  { t: '热播剧集', items: T.filter(t => t.type === '剧集' || t.type === '动漫') },
  { t: '纪录与自然', items: T.filter(t => t.type === '纪录') },
  { t: '电影', items: T.filter(t => t.type === '电影') },
].filter(s => s.items.length);
// 当前还有卡片的内容行（移除继续观看的最后一部后，这一行会被跳过）
const liveShelves = pg => $$('.shelf', pg).filter(s => $('.card[data-f]', s));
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
          <div class="peek-hint" aria-hidden="true">${peekHintHtml(false)}</div>
        </div>
      </div>
      <div class="shelves" id="shelves">
        ${shelves.map((s, i) => `
          <section class="shelf ${i === 0 ? 'cur' : ''}" data-i="${i}" ${s.key ? `data-key="${s.key}"` : ''} data-in>
            <h2>${s.t}${s.sub ? `<small>${s.sub}</small>` : ''}</h2>
            <div class="track-clip"><div class="track">${s.items.map(it => card(it, { kind: s.kind || 'poster', g: 'sh' + i, k: `sh${i}-${it.id}`, act: s.act ? `${s.act}:${it.id}` : null })).join('')}</div></div>
          </section>`).join('')}
      </div>`;
  },
  mount(el) {
    $$('.shelf:not([data-i="0"]) .card.poster', el).forEach(c => { c.style.width = '190px'; c.style.height = '285px'; });
    const f = S.featured || T[0];
    S.featured = f;
    fitTitle($('#fSwap h1', el), 76);
    setBackdrop(IMG[f.bd], { fx: f.fx, pos: f.bp, instant: !bdCur });
  },
  onFocus(el) {
    const id = el.dataset.id;
    if (id) setFeatured(byId(id));
    const sh = el.closest('.shelf');
    if (sh) peekHint(sh.dataset.key === 'cont');
    heroBrowse(!!sh);
  },
  onMove(dir, cur) {
    if (dir !== 'up' && dir !== 'down') return false;
    const sh = cur.closest('.shelf');
    const inHero = !!cur.closest('.feature');
    if (!sh && !inHero) return false;
    if (inHero && dir === 'up') return false;
    const pg = view.lastElementChild;
    const rows = liveShelves(pg);
    const i = inHero ? 0 : rows.indexOf(sh) + (dir === 'down' ? 1 : -1);
    if (i >= rows.length) { bump(cur, dir); return true; }
    if (i < 0) { heroBrowse(false); focus(F.mem.hero && F.mem.hero.isConnected ? F.mem.hero : $('[data-k="h-play"]', pg), { dir }); return true; }
    const row = rows[i], m = F.mem['sh' + row.dataset.i];
    const t = m && m.isConnected && m.matches('[data-f]') && row.contains(m) ? m : nearestX(cur, $$('.card[data-f]', row));
    t ? focus(t, { dir }) : bump(cur, dir);
    return true;
  },
  ensure(el, instant) {
    const pageEl = el.closest('.page');
    const wrap = pageEl && $('#shelves', pageEl);
    if (!wrap) return;
    const all = $$('.shelf', wrap);
    const target = el.closest('.shelf') || liveShelves(wrap)[0];
    if (!target) return;
    const ti = all.indexOf(target);
    gsap.to(wrap, { y: -target.offsetTop, duration: instant ? 0 : .45, ease: 'expo.out', overwrite: true });
    all.forEach((s, k) => { s.classList.toggle('past', k < ti); s.classList.toggle('cur', k === ti); });
  },
  // 鼠标滚轮 / 触控板：上下一次翻一整排，和方向键一样；左右（或按住 Shift 滚）在一排里连续滚
  onWheel(e) {
    if (keysLocked()) return;
    const k = e.deltaMode === 1 ? 33 : e.deltaMode === 2 ? 800 : 1;
    let dx = e.deltaX * k, dy = e.deltaY * k;
    if (e.shiftKey && !dx) { dx = dy; dy = 0; }
    const pg = view.lastElementChild;
    if (Math.abs(dx) > Math.abs(dy)) homeHWheel(e, pg, dx);
    else wheelStep(dy, dir => homeWheelRow(dir, e, pg));
  },
  // 菜单键：顶部按钮作用于当前展示的片子，打开它的快捷菜单
  menu(el) { if (!el || !el.closest('.feature')) return false; cardMenu(el, S.featured); return true; },
  toTop(pg) {
    const c = $('.shelf .card[data-f]', pg);
    if (c) home.ensure(c);
    F.mem.hero = $('[data-k="h-play"]', pg);
  },
  act: {
    playF(el) { startPlayer(null, S.featured.id); },
    infoF(el) { go('detail', { id: S.featured.id }); },
    favF(el) { toggleFav(el, S.featured.id); },
  },
};
/* 滚轮翻排：滚一下翻一排，不做连续滚动（首页的行始终对齐在同一个位置）。
   - 先攒够一点距离再翻，碰一下触控板不会误翻；
   - 翻完锁 0.3 秒，这一排的动画大半已经走完；
   - 触控板松手后的惯性会连着发很多次越来越小的事件，同一次滑动里只有手指又加了力（数值变大），
     或是一格一格的鼠标滚轮（每次数值都不小），才继续翻下一排；停顿 0.16 秒以上算新的一次。 */
const WH = { acc: 0, t: 0, prev: 0, lock: 0, went: false };
function wheelStep(dy, fn) {
  const now = performance.now(), a = Math.abs(dy);
  if (now - WH.t > 160) { WH.acc = 0; WH.went = false; WH.prev = 0; }
  const push = (a > WH.prev * 1.3 && a > 12) || (a >= 40 && a >= WH.prev);
  WH.t = now; WH.prev = a;
  if (!a || now < WH.lock || (WH.went && !push)) return;
  if (Math.sign(dy) !== Math.sign(WH.acc)) WH.acc = 0;
  WH.acc += dy;
  if (Math.abs(WH.acc) < (WH.went ? 30 : 8)) return;
  WH.acc = 0; WH.went = true; WH.lock = now + 300;
  fn(dy > 0 ? 'down' : 'up');
}
/* 首页滚轮翻到上一排 / 下一排。焦点跟着鼠标：落在新一排里横向离鼠标最近的那张，之后换方向键也从这张开始 */
function homeWheelRow(dir, e, pg) {
  const f = $('.feature', pg);
  if (!f) return;
  pointerMode = true;
  const rows = liveShelves(pg);
  const ci = f.classList.contains('browsing') ? rows.indexOf($('.shelf.cur', pg)) : -1;
  if (ci === -1 && dir === 'up') return; // 已经在顶部
  const i = ci + (dir === 'down' ? 1 : -1);
  if (i >= rows.length) { F.cur && bump(F.cur, dir); return; }
  if (i < 0) {
    heroBrowse(false);
    const h = F.mem.hero && F.mem.hero.isConnected ? F.mem.hero : $('[data-k="h-play"]', pg);
    focus(h, { pointer: true }); home.ensure(h);
    return;
  }
  const px = e.clientX / SCALE;
  const t = $$('.card[data-f]', rows[i]).reduce((b, el) => (!b || Math.abs(rectOf(el).cx - px) < Math.abs(rectOf(b).cx - px) ? el : b), null);
  if (!t) return;
  focus(t, { pointer: true, dir }); home.ensure(t);
}
/* 一排里横向滚动：滚鼠标所在的那一排（鼠标不在任何一排上时滚当前排），到头就停。
   停下后焦点落到鼠标下的那张卡片；鼠标不在这排上、而焦点被滚出了屏幕，就落到离鼠标最近的那张 */
function homeHWheel(e, pg, dx) {
  const sh = e.target.closest('.shelf:not(.past)') || $('.shelf.cur', pg);
  const track = sh && $('.track', sh), last = track && track.lastElementChild;
  if (!last) return;
  const W = track.parentElement.offsetWidth, pad = +(track.dataset.pad || 120);
  const min = Math.min(0, W - pad - (last.offsetLeft + last.offsetWidth));
  // 连续的滚动事件在上一次的目标位置上接着加（上一次的动画还没走完、也没被方向键的滚动顶掉时）
  const live = track._wt && gsap.getTweensOf(track).includes(track._wt);
  const from = live ? track._wx : (gsap.getProperty(track, 'x') || 0);
  const nx = Math.max(min, Math.min(0, from - dx / SCALE));
  track._wx = nx;
  const cx = e.clientX, cy = e.clientY;
  track._wt = gsap.to(track, {
    x: nx, duration: .35, ease: 'power3.out', overwrite: true,
    onComplete() {
      const hit = document.elementFromPoint(cx, cy);
      const c = hit && hit.closest('.card[data-f]');
      if (c && track.contains(c)) { pointerMode = true; focus(c, { pointer: true }); return; }
      if (!F.cur || !track.contains(F.cur)) return;
      const s = stage.getBoundingClientRect(), r = F.cur.getBoundingClientRect();
      if (r.left >= s.left && r.right <= s.right) return;
      const x = cx / SCALE;
      const vis = $$('.card[data-f]', track).filter(el => { const q = el.getBoundingClientRect(); return q.left >= s.left && q.right <= s.right; });
      const n = vis.reduce((b, el) => (!b || Math.abs(rectOf(el).cx - x) < Math.abs(rectOf(b).cx - x) ? el : b), null);
      if (n) { pointerMode = true; focus(n, { pointer: true }); }
    },
  });
}
/* 焦点在内容行时，顶部只做预览：按钮收起（不可聚焦），换成操作提示；回到第一行再按上时按钮弹回。
   动画只加在按钮本身上，不碰外层容器的透明度，避免玻璃的背景模糊失效。 */
function heroBrowse(on) {
  const f = $('.feature', view.lastElementChild);
  if (!f || on === f.classList.contains('browsing')) return;
  f.classList.toggle('browsing', on);
  const btns = $$('.actions > [data-f]', f), hint = $('.peek-hint', f);
  gsap.killTweensOf(btns); gsap.killTweensOf(hint);
  if (on) {
    gsap.to(btns, { opacity: 0, y: 14, scale: .9, duration: .16, stagger: .02, ease: 'power2.in', onComplete: () => { if (f.classList.contains('browsing')) gsap.set(btns, { visibility: 'hidden' }); } });
    gsap.fromTo(hint, { opacity: 0, y: 12 }, { opacity: 1, y: 0, duration: .26, delay: .08, ease: 'expo.out' });
  } else {
    gsap.set(btns, { visibility: 'visible' });
    gsap.fromTo(btns, { opacity: 0, y: 14, scale: .9 }, { opacity: 1, y: 0, scale: 1, duration: .28, stagger: .02, ease: 'back.out(1.6)', clearProps: 'opacity,transform,visibility' });
    gsap.to(hint, { opacity: 0, y: -8, duration: .14 });
  }
}
/* OK 键规则：带进度的条目（继续观看、播放记录）OK = 从上次的位置续播；其他片子 OK = 进详情。
   顶部提示跟着焦点所在的行变，让用户按之前就知道 OK 会做什么。 */
function peekHintHtml(resume) {
  const pp = `<kbd>${icon('play', 'fill')}${icon('pause', 'fill')}</kbd>`;
  return resume
    ? `<span><kbd>OK</kbd>继续播放</span><span><kbd>长按 OK</kbd>查看详情等更多操作</span>`
    : `<span><kbd>OK</kbd>查看详情</span><span>${pp}直接播放</span><span><kbd>长按 OK</kbd>更多操作</span>`;
}
function peekHint(resume) {
  const h = $('.feature .peek-hint', view.lastElementChild);
  if (!h || h.dataset.resume === String(resume)) return;
  h.dataset.resume = String(resume);
  h.innerHTML = peekHintHtml(resume);
  if (h.closest('.browsing') && !S.set.reduce) gsap.fromTo(h.children, { opacity: 0, y: 8 }, { opacity: 1, y: 0, duration: .22, stagger: .02, ease: 'expo.out' });
}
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
      opacity: 0, y: -12, ...blurTo(10), duration: .1, ease: 'power2.in',
      onComplete() { sw.innerHTML = featureInner(it); fitTitle($('h1', sw), 76); gsap.fromTo(sw, { opacity: 0, y: 16, ...blurTo(10) }, { opacity: 1, y: 0, ...blurTo(0), duration: .28, ease: 'expo.out' }); bdbKick(); },
    });
  }, instant ? 0 : 110);
}

/* 片库 */
const CATS = ['全部', '电影', '剧集', '纪录', '综艺', '动漫', '体育'];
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
  leave() { libLoad++; }, // 离开时作废还没回来的加载
  onFocus(el) {
    if (el.classList.contains('opt')) segSync(el.closest('.seg'), el);
    else if (el.closest('.lib-head')) segSync($('.lib-head .seg'), null);
    if (el.dataset.id) { const it = byId(el.dataset.id); setBackdrop(IMG[it.poster], { fx: it.fx, pos: it.pp }); }
  },
  // 菜单键：打开排序
  menu() { library.act.filter($('[data-k="lib-filter"]', view.lastElementChild)); return true; },
  // 从分类标签按下进入空 / 失败页时，落在第一个按钮（重试、查看全部），而不是离得最近的那个
  onMove(dir, cur) {
    const st = dir === 'down' && cur.closest('.lib-head') && $('.list-state', view.lastElementChild);
    if (!st) return false;
    focus($('[data-init]', st), { dir });
    return true;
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
ACT.libRetry = () => libFill(view.lastElementChild, false);
// 换线路：在片源浮层里换了站点就重新加载；没换（直接返回）就留在失败页
ACT.libRoute = el => {
  const was = S.source;
  openSourceSheet(el, () => { if (S.source !== was && route.name === 'library') libFill(view.lastElementChild, false); });
};
/* 列表的三种状态：
   加载中：没加载过的分类先显示骨架卡片（返回到片库时用缓存，焦点能直接回到原来的卡片）；
   空：分类里没有片子（“体育”），或者一个在线站点都没启用；
   失败：站点超时（原型里“动漫”第一次加载必定失败，重试就好），可以重试或换线路。 */
const libLoaded = new Set();
const LIB_FAIL = { '动漫': 1 };
let libLoad = 0;
const libSites = () => SOURCES.filter(s => s.st !== 'local' && S.srcOn[s.name]);
function libStateHtml(ic, title, text, btns) {
  return `<div class="list-state"><span class="ic">${icon(ic)}</span><h3>${title}</h3><p>${text}</p>
    <div class="acts">${btns.map(([k, t, a], i) => `<button class="btn glass" data-f data-g="libx" data-k="${k}" data-act="${a}" ${i === 0 ? 'data-init' : ''}>${t}</button>`).join('')}</div></div>`;
}
function libFill(el, instant, origin) {
  const grid = $('#libGrid', el), sum = $('#libSum', el);
  if (!grid) return;
  const cat = S.lib.cat, token = ++libLoad;
  // 焦点在要被替换的内容上（比如“重试”按钮）时，先交还给分类标签，避免焦点丢失
  if (F.cur && grid.contains(F.cur)) focus($('.seg .opt.sel', el), { instant: true });
  gsap.set(grid.parentElement, { y: 0 });
  delete F.mem.lib; delete F.mem.libx;
  if (!libSites().length) {
    sum.textContent = '没有可用的站点';
    grid.innerHTML = libStateHtml('link', '还没有启用任何站点', '片库的内容来自配置源里的站点。启用至少一个站点后，这里就会有内容。', [['lib-goset', '去设置启用站点', 'go:settings']]);
    return;
  }
  if (!libLoaded.has(cat)) {
    sum.innerHTML = '<span class="shimmer">正在加载</span>';
    grid.innerHTML = Array.from({ length: 14 }, () => '<div class="card poster skel" aria-hidden="true"><div class="media"></div></div>').join('');
    setTimeout(() => {
      if (token !== libLoad || !grid.isConnected) return;
      if (LIB_FAIL[cat]) {
        LIB_FAIL[cat]--;
        sum.textContent = '加载失败';
        grid.innerHTML = libStateHtml('warn', '没能加载“' + cat + '”', `${S.source}  连接超时（已自动重试 2 次）。可以再试一次，或者换一条线路。`, [['lib-retry', '重试', 'libRetry'], ['lib-route', '换线路', 'libRoute']]);
        if (!S.set.reduce) gsap.from($('.list-state', grid), { opacity: 0, y: 20, duration: .3, ease: 'expo.out' });
        return;
      }
      libLoaded.add(cat);
      libFill(el, false, origin);
    }, 700);
    return;
  }
  const items = libItems();
  if (!items.length) {
    sum.textContent = `0 部`;
    grid.innerHTML = libStateHtml('grid', '这个分类暂时没有内容', `启用的 ${libSites().length} 个站点里都没有“${cat}”。可以看看全部片子，或者去设置里启用更多站点。`, [['lib-all', '查看全部', 'cat:全部'], ['lib-goset', '管理站点', 'go:settings']]);
    return;
  }
  sum.textContent = `${items.length} 部  ${S.lib.sort}`;
  grid.innerHTML = items.map(it => card(it, { g: 'lib', k: 'lib-' + it.id, cap: true })).join('');
  if (!instant) {
    gsap.fromTo($$('.card', grid), { opacity: 0, y: 40, scale: .9 }, { opacity: 1, y: 0, scale: 1, duration: .35, ease: 'expo.out', stagger: { each: .015, grid: 'auto', from: 'start' }, clearProps: 'all' });
  }
}

/* 搜索
 * 片源（CMS）只认中文片名，所以遥控器键盘输入的首字母只用来在本地“联想”片名：
 * 联想来源是看过的、热搜里的和已经加载过的片单（真实客户端在本机给这些片名算拼音首字母）。
 * 选中联想词后，才用中文片名去所有启用的站点搜索；联想不到时用“中文输入”（系统输入法）或“手机输入”（扫码）。
 */
const KEYS = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789'.split('');
const hotList = () => [...T].sort((a, b) => b.score - a.score).slice(0, 5);
function sugList(q) {
  const Q = q.toLowerCase();
  return T.filter(t => t.py.includes(Q))
    .sort((a, b) => (b.py.startsWith(Q) - a.py.startsWith(Q)) || (!!S.progress[b.id] - !!S.progress[a.id]) || b.score - a.score)
    .slice(0, 6);
}
const sugSrc = t => (S.progress[t.id] ? '看过' : hotList().includes(t) ? '热搜' : '片单');
const pyMark = (py, q) => { const U = py.toUpperCase(), i = U.indexOf(q); return i < 0 ? U : `${U.slice(0, i)}<b>${U.slice(i, i + q.length)}</b>${U.slice(i + q.length)}`; };
const search = {
  bd: 'soft',
  html() {
    // 左侧 6 列网格键盘（字母 + 数字），任意两个键之间最多 10 步；右侧是联想 / 结果
    return `
      <div class="s-left" data-in>
        <div class="search-field glass">${icon('search')}<span class="q" id="sq"></span><span class="caret"></span><span class="ph" id="sph">输入片名首字母，如 XHLX</span></div>
        <div class="kbd glass lq">
          ${KEYS.map((k, i) => `<button class="key" data-f data-g="kbd" data-k="key-${k}" data-act="key:${k}" ${i === 0 ? 'data-init' : ''}>${k}</button>`).join('')}
          <button class="key wide" data-f data-g="kbd" data-k="key-clr" data-act="keyClr">清空</button>
          <button class="key wide" data-f data-g="kbd" data-k="key-del" data-act="keyDel">${icon('del')}删除</button>
          <button class="key wide" data-f data-g="kbd" data-k="key-ime" data-act="ime">${icon('kb')}中文输入</button>
          <button class="key wide" data-f data-g="kbd" data-k="key-phone" data-act="phone">${icon('phone')}手机输入</button>
        </div>
        <p class="voice-tip">${icon('mic')}按住遥控器上的语音键，直接说片名</p>
      </div>
      <div class="search-body" id="sbody" data-in></div>`;
  },
  mount(el) {
    if (S.kw && (!S.res || S.res.kw !== S.kw)) startSiteSearch(S.kw);
    searchFill(el, true);
  },
  onKey(e) {
    if (M.open) return false;
    if (/^[a-z0-9]$/i.test(e.key) && !e.metaKey && !e.ctrlKey) { typeKey(e.key.toUpperCase()); return true; }
    if (e.key === 'Backspace' && (S.q || S.kw)) { delKey(); return true; }
    return false;
  },
  onFocus(el) { if (el.dataset.id) { const it = byId(el.dataset.id); setBackdrop(IMG[it.poster], { fx: it.fx, pos: it.pp }); } },
  /* 从键盘最右列按右：进联想时落在最匹配的第一条，进结果时落在第一张卡片（不按行对齐，也就没有死角）；
     关键词按下进入结果 */
  onMove(dir, cur) {
    const pg = view.lastElementChild, mem = g => (F.mem[g] && F.mem[g].isConnected ? F.mem[g] : null);
    // 从导航下来先进键盘；键盘第一行按上回到导航（不斜跳到右边的热搜）
    if (dir === 'down' && orn.contains(cur)) { focus(mem('kbd') || $('[data-k="key-A"]', pg), { dir }); return true; }
    if (dir === 'up' && cur.closest('.kbd') && !pick('up', cur, $$('.kbd [data-f]', pg))) { focus($('.orn-mini', orn), { dir }); return true; }
    if (dir === 'down' && cur.dataset.k === 'kw') {
      const c = mem('res') || $('#sGrid .card', pg);
      c ? focus(c, { dir }) : bump(cur, dir);
      return true;
    }
    if (dir === 'up' && cur.closest('#sGrid') && !pick('up', cur, $$('#sGrid .card', pg))) {
      focus($('[data-k="kw"]', pg), { dir });
      return true;
    }
    // 右侧（热搜、联想、结果）上下移动到头时，不斜着掉进左边的键盘：键盘只从左键进入
    if ((dir === 'up' || dir === 'down') && pg.contains(cur) && !cur.closest('.kbd')) {
      const g = pick(dir, cur);
      if (!g || !g.closest('.kbd')) return false;
      const t = pick(dir, cur, $$('[data-f]', pg).filter(el => !el.closest('.kbd') && isVisible(el)));
      if (t) focus(t, { dir }); else if (dir === 'up') focus($('.orn-mini', orn), { dir }); else bump(cur, dir);
      return true;
    }
    if (dir === 'right' && cur.closest('.kbd') && !pick('right', cur, $$('.kbd [data-f]', pg))) {
      const t = S.kw ? mem('res') || $('#sGrid .card', pg) || $('[data-k="kw"]', pg)
        : S.q ? mem('sug') || $('.hot-item.sug, .sug-empty .btn', pg)
        : pick('right', cur) ? null : mem('hot') || $('.hot-item', pg); // 空闲时先按行对齐，键盘下面几行对不上时落到热搜
      if (t) { focus(t, { dir }); return true; }
    }
    return false;
  },
  act: {
    key(el, k) { typeKey(k, el); },
    keyDel() { delKey(); },
    keyClr() { if (!S.q && !S.kw) return; S.q = ''; S.kw = ''; searchFill(view.lastElementChild); },
    hot(el, kw) { runSearch(kw); },
    pick(el, id) { runSearch(byId(id).title); },
    kwClear() { S.kw = ''; searchFill(view.lastElementChild, false, 'kbd'); },
    ime(el) { imeSheet(el); },
    phone(el) { phoneSheet(el); },
  },
};
function typeKey(k, keyEl) {
  if (S.kw) { S.kw = ''; S.q = ''; } // 看结果时再按字母：开始新的一次输入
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
// 删除：看结果时先退回到联想（保留刚才的首字母），再逐个删字母
function delKey() { if (S.kw) S.kw = ''; else S.q = S.q.slice(0, -1); searchFill(view.lastElementChild); }

/* 用中文片名搜索所有启用的站点：结果按站点陆续返回、按片子合并，慢的或失败的站点单独标出 */
let searchRun = 0;
const siteHas = (s, t) => s.name === '云海影视' || (t.id.charCodeAt(0) + t.id.charCodeAt(2)) % 3 !== 0;
function startSiteSearch(kw) {
  const run = ++searchRun;
  const sites = SOURCES.filter(s => s.st !== 'local' && S.srcOn[s.name]);
  S.res = { kw, sites: sites.map(s => ({ name: s.name, st: 'wait', n: 0, note: '' })), items: [] };
  sites.forEach((s, i) => {
    const delay = s.st === 'ok' ? 380 + s.ms * 6 : s.st === 'check' ? 2200 : 700;
    setTimeout(() => {
      if (run !== searchRun) return;
      const rec = S.res.sites[i];
      if (s.st !== 'ok') { rec.st = 'bad'; rec.note = s.st === 'check' ? '超时' : '失败'; }
      else {
        const hits = T.filter(t => (t.title.includes(kw) || kw.includes(t.title)) && siteHas(s, t));
        rec.st = 'ok'; rec.n = hits.length;
        hits.forEach(t => {
          const it = S.res.items.find(x => x.id === t.id);
          it ? it.sites.push(s.name) : S.res.items.push({ id: t.id, sites: [s.name] });
        });
      }
      if (route.name === 'search' && S.kw === kw) resultsPaint(view.lastElementChild);
    }, delay);
  });
}
function runSearch(kw) {
  kw = String(kw).trim();
  if (!kw) return;
  S.kw = kw;
  S.recent = [kw, ...S.recent.filter(r => r !== kw)].slice(0, 6);
  startSiteSearch(kw);
  // 焦点落在结果区顶部的关键词上，按下键进入结果
  searchFill(view.lastElementChild, false, '[data-k="kw"]');
}
function idleHtml() {
  return `<div class="hot">
    <div><h3>大家都在搜</h3><div class="hot-list">${hotList().map((t, i) => `<button class="hot-item" data-f data-g="hot" data-k="hot-${t.id}" data-id="${t.id}" data-act="detail:${t.id}"><span class="n">${i + 1}</span><span class="tt">${esc(t.title)}</span><span class="t">${t.type}</span></button>`).join('')}</div></div>
    <div><h3>最近搜索</h3><div class="recent">${S.recent.map(r => `<button class="chip glass" data-f data-g="recent" data-k="rec-${esc(r)}" data-act="hot:${esc(r)}">${esc(r)}</button>`).join('')}</div></div>
  </div>`;
}
function suggestHtml() {
  const list = sugList(S.q);
  if (!list.length) return `<div class="empty sug-empty"><h3>没有联想到“${esc(S.q)}”</h3>
    <p>联想只覆盖看过的、热搜里的和已经加载过的片名。可以用中文输入或手机输入完整片名，再去所有站点搜索。</p>
    <div class="acts"><button class="btn glass" data-f data-g="sugx" data-k="sx-ime" data-act="ime">${icon('kb')}中文输入</button><button class="btn glass" data-f data-g="sugx" data-k="sx-phone" data-act="phone">${icon('phone')}手机输入</button></div></div>`;
  return `<div class="hot"><div>
    <h3>联想<small>选中后按片名搜索所有站点</small></h3>
    <div class="hot-list">${list.map(t => `<button class="hot-item sug" data-f data-g="sug" data-k="sug-${t.id}" data-id="${t.id}" data-act="pick:${t.id}"><span class="n">${icon('search')}</span><span class="tt">${esc(t.title)}</span><span class="t"><span class="py">${pyMark(t.py, S.q)}</span>${sugSrc(t)}</span></button>`).join('')}</div>
    <p class="sug-tip">没有想找的？用键盘下方的“中文输入”或“手机输入”</p>
  </div></div>`;
}
function resultsHtml() {
  return `<div class="res-head">
      <button class="chip glass kw" data-f data-g="kw" data-k="kw" data-act="kwClear" aria-label="清除关键词">${icon('search')}${esc(S.kw)}<span class="x">${icon('plus')}</span></button>
      <div class="sites" id="sSites"></div>
    </div>
    <div class="vscroll res-scroll" data-vs data-padt="30" data-padb="80"><div class="inner"><div class="grid" id="sGrid"></div></div></div>
    <div class="empty" id="sEmpty" style="display:none"></div>`;
}
/* 只追加新结果、更新站点数，不重建已有卡片，焦点不会因为结果陆续到达而丢失 */
function resultsPaint(el, initial) {
  const R = S.res, grid = el && $('#sGrid', el);
  if (!R || !grid || R.kw !== S.kw) return;
  const total = R.sites.length, done = R.sites.filter(s => s.st !== 'wait').length;
  $('#sSites', el).innerHTML = `<span class="lead">${done < total ? `正在搜索 ${done}/${total} 个站点` : `${total} 个站点已搜完`}</span>`
    + R.sites.map(s => `<span class="site"><span class="dot ${s.st === 'wait' ? 'warn pulse' : s.st === 'bad' ? 'bad' : ''}"></span>${s.name}${s.st === 'ok' ? `<b>${s.n}</b>` : s.st === 'bad' ? `<i>${s.note}</i>` : ''}</span>`).join('');
  R.items.forEach(r => {
    let c = $(`.card[data-id="${r.id}"]`, grid);
    if (!c) {
      grid.insertAdjacentHTML('beforeend', card(byId(r.id), { g: 'res', k: 'res-' + r.id, badge: '' }));
      c = grid.lastElementChild;
      if (!initial && !S.set.reduce) gsap.from(c, { opacity: 0, y: 30, scale: .9, duration: .3, ease: 'expo.out', clearProps: 'opacity,transform' });
    }
    $('.badge', c).textContent = `${r.sites.length} 个站点`;
  });
  const empty = $('#sEmpty', el), none = done === total && !R.items.length;
  empty.style.display = none ? '' : 'none';
  if (none) empty.innerHTML = `<h3>没有找到“${esc(R.kw)}”</h3><p>${total ? '站点里没有这个片名。换个叫法，或者用手机输入完整片名。' : '没有启用的站点，可以在设置 › 配置源里打开。'}</p>`;
}
function searchFill(el, instant, focusTo) {
  if (!el || !$('#sbody', el)) return;
  const sq = $('#sq', el);
  sq.textContent = S.kw || S.q;
  sq.classList.toggle('kw', !!S.kw);
  $('#sph', el).style.display = S.q || S.kw ? 'none' : '';
  const body = $('#sbody', el);
  body.innerHTML = S.kw ? resultsHtml() : S.q ? suggestHtml() : idleHtml();
  delete F.mem.res; delete F.mem.sug;
  if (S.kw) resultsPaint(el, true);
  if (!instant) gsap.fromTo(body.querySelectorAll('.card, .hot-item, .chip, .empty, .res-head'), { opacity: 0, y: 24 }, { opacity: 1, y: 0, duration: .3, stagger: .015, ease: 'expo.out', clearProps: 'all' });
  // 重绘会带走原来的焦点：按调用方的意思落位，否则落到新内容的第一项
  const kbd = () => (F.mem.kbd && F.mem.kbd.isConnected ? F.mem.kbd : $('[data-k="key-A"]', el));
  if (focusTo) focus(focusTo === 'kbd' ? kbd() : $(focusTo, el), { instant: true });
  else if (F.cur && !F.cur.isConnected && !M.open) focus($('[data-f]', body) || kbd(), { instant: true });
}

/* 输入法兜底：电视上调起系统输入法；原型里用电脑键盘直接输入中文 */
function imeSheet(from) {
  openLayer({
    from, w: 800,
    html: `<h2>中文输入</h2><p class="lead">电视上会弹出系统输入法。原型里直接用电脑键盘输入中文，按 Enter 搜索。</p>
      <input class="ime-in" id="imeIn" data-f data-init data-act="imeGo" placeholder="输入完整片名" autocomplete="off" spellcheck="false">
      <div class="opt-list" style="margin-top:18px"><button class="opt-row" data-f data-act="imeGo"><span class="opt-ic">${icon('search')}</span><span class="main"><span class="t">搜索所有站点</span></span></button></div>`,
  });
}
ACT.imeGo = () => {
  const inp = M.open && $('#imeIn', M.box);
  const v = inp ? inp.value.trim() : '';
  if (!v) { inp && bump(inp, 'right'); toast('先输入片名', 'kb', ''); return; }
  closeLayer(true);
  runSearch(v);
};
/* 手机输入：扫码后在手机网页里输入片名，电视自动开始搜索 */
function phoneSheet(from) {
  openLayer({
    from, w: 760,
    html: `<h2>手机输入</h2><p class="lead">用手机相机扫码，在手机网页里输入片名，电视会马上开始搜索。</p><div class="qr">${qrCells(11)}</div>
      <div class="opt-list"><button class="opt-row" data-f data-init data-act="phoneDemo"><span class="main"><span class="t">模拟手机提交“夜城迷踪”</span><span class="s">原型里用这一行代替真实的手机提交</span></span><span class="end">${icon('chevR')}</span></button></div>`,
  });
}
ACT.phoneDemo = () => { closeLayer(true); runSearch('夜城迷踪'); };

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
        <div class="crew"><div><b>导演</b>${esc(it.dir)}</div><div><b>主演</b>${esc(it.cast)}</div></div>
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
    fitTitle($('.d-left h1', el), 80);
    // 选集列表先滚到正在看的那一集，从上面按下进入选集时直接落在它上面，而不是第 1 集
    const ep = $('.ep.cur', el);
    if (ep) { F.mem.eps = ep; vscroll(ep.closest('[data-vs]'), ep, true); } else delete F.mem.eps;
    if (!opts.morph && !opts.back) return;
    if (opts.morph && !S.set.reduce) {
      gsap.from($('.d-panel', el), { x: 120, opacity: 0, duration: .4, ease: 'expo.out', delay: .1 });
    }
  },
  // 菜单键：这部片子的快捷菜单（和在海报上长按 OK 一样）
  menu(el) { cardMenu(el, byId(route.params.id)); return true; },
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
      const cur = $('.ep.cur', box);
      if (cur) F.mem.eps = cur; else delete F.mem.eps;
      gsap.fromTo($$('.ep', box), { opacity: 0, y: 20 }, { opacity: 1, y: 0, duration: .25, stagger: .01, ease: 'expo.out', clearProps: 'all' });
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
        ${liveInfoHtml(c)}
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
    const surf = P.surf; P.surf = false; // 连续换台：信息条直接出现，不重复入场动画
    // 直播进入或换台时不唤出控件，只显示频道信息条，上下键始终用来换台
    Object.assign(P, { playing: true, ui: !P.live, pv: null, seekRep: 0, state: 'play', skipOn: false, skipDone: false, nextOn: false, nextOff: false });
    if (P.live) { q('#player').classList.add('hide'); gsap.set($$('.pl-fade', el), { opacity: 0, y: 24 }); }
    paint();
    clearInterval(P.tick);
    P.tick = setInterval(tick, 250);
    clock();
    if (P.live) liveInfo(true, surf); else kickUi();
    if (!S.set.reduce && !surf) gsap.from(q('.pl-video img', el), { scale: 1.25, ...blurTo(20), duration: 1.2, ease: 'expo.out' });
    const c = P.live && CHANNELS.find(x => x.id === P.ch);
    buffer(P.live ? `正在切换到 ${c.no} ${c.name}` : `正在连接 ${S.source}`, P.live ? 700 : 1000);
  },
  leave() {
    clearInterval(P.tick); clearTimeout(P.hideT); clearTimeout(P.stateT); clearTimeout(P.pvT); clearTimeout(P.infoT);
    if (!P.live && P.id) { const pr = S.progress[P.id] || {}; S.progress[P.id] = { ...pr, ep: P.ep, p: Math.min(.98, P.t / P.dur), ago: '刚刚' }; }
  },
  onKey(e, r) {
    if (M.open || !r || r === 'back') return false;
    if (P.state === 'error' || P.state === 'ended') return false; // 面板里用普通焦点导航
    if (r === 'playpause') { togglePlay(); return true; }
    if (r === 'menu') { player.act.menu(); return true; }
    const onTl = F.cur && F.cur.id === 'tl';
    if (P.live) {
      // 上下键和频道键无论控件是否显示都只用来换台；控件条只有一行按钮，左右在按钮之间移动
      // 方向由“设置 › 播放 › 上键换台”决定，默认和现在的客户端一致：上键 / 频道 + 换到台号更小的上一个台
      if (r === 'up' || r === 'down' || r === 'chUp' || r === 'chDown') { switchCh((r === 'up' || r === 'chUp' ? -1 : 1) * (S.set.chUp === 'next' ? -1 : 1)); return true; }
      // 数字键直接换到对应台号；输入中按 OK 立即换
      if (r === 'num') { chNum(e.key, c => { if (c.id === S.liveCh) { liveInfo(true); return; } S.liveCh = c.id; P.surf = true; render('player', { ch: c.id }, { cut: true }); }); return true; }
      if (r === 'ok' && NUM.buf) { chNumDone(); return true; }
      if (!P.ui) {
        if (r === 'left' || r === 'ok') { player.act.chans(); return true; }
        if (r === 'right') { kickUi(); focus(q('[data-k="pl-ch"]'), { instant: true }); return true; }
        return false;
      }
      kickUi();
      return false;
    }
    if (r === 'next' || r === 'prev') { stepEp(r === 'next' ? 1 : -1); return true; }
    if (r === 'ff' || r === 'rw') { previewSeek(r === 'ff' ? 1 : -1, e.repeat); return true; }
    // “跳过片头 / 下一集”卡片出现时，只要焦点在时间轴或卡片上（或控件隐藏），OK 就执行卡片；
    // 只有用户主动移到下面某个按钮时，OK 才作用于那个按钮
    const onCue = F.cur && (F.cur.id === 'plSkip' || F.cur.id === 'plNext');
    if (r === 'ok' && (P.skipOn || P.nextOn) && P.pv == null && (onTl || onCue || !P.ui)) { runCue(); return true; }
    if (!P.ui) {
      if (r === 'ok') { kickUi(true); return true; }
      if (r === 'left' || r === 'right') { previewSeek(r === 'right' ? 1 : -1, e.repeat); return true; }
      if (r === 'up' || r === 'down') { kickUi(true); return true; }
      return false;
    }
    kickUi();
    if ((onTl || onCue) && (r === 'left' || r === 'right')) { previewSeek(r === 'right' ? 1 : -1, e.repeat); return true; }
    if (onCue && r === 'down') { focus(q('#tl'), { instant: true }); return true; }
    if (onTl && r === 'ok' && P.pv != null) { commitSeek(); return true; }
    if (P.pv != null && (r === 'up' || r === 'down')) cancelSeek();
    // 时间轴往上只到“跳过片头 / 下一集”卡片，再往上到头回弹；
    // 左上角的返回按钮留给鼠标和触屏，遥控器直接按返回键，避免按上键误入角落
    if (r === 'up' && (onTl || onCue)) {
      const cue = onTl ? (P.skipOn ? q('#plSkip') : P.nextOn ? q('#plNext') : null) : null;
      cue ? focus(cue, { dir: 'up' }) : bump(F.cur, 'up');
      return true;
    }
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
// 从“播放设置”进入的子菜单叠在它上面：返回键回到播放设置，选中某项则全部关闭
ACT.plMenu = (el, k) => { layerSub = true; player.act[k](el); layerSub = false; };
ACT.plEp = (el, n) => playEp(+n);
ACT.plCh = (el, id) => { closeLayer(true); S.liveCh = id; P.surf = true; render('player', { ch: id }, { cut: true }); };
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
  P.surf = true;
  render('player', { ch: c.id }, { cut: true });
}
/* 直播频道信息条：进入和换台时出现几秒，不可聚焦；按键提示只在这里出现，因为这时这些键一定生效 */
function liveInfoHtml(c) {
  const [hh, mm] = c.st.split(':').map(Number);
  const t2 = `${String(hh + 1).padStart(2, '0')}:${String(mm).padStart(2, '0')}`;
  return `<div class="pl-info glass dark" id="plInfo">
    <span class="no">${c.no}</span>
    <div class="mid">
      <div class="nm"><span class="dot pulse"></span>${c.name}<span class="grp">${c.grp}</span></div>
      <div class="prog"><span class="tm">${c.st}</span><span class="pn">${c.now}</span><span class="pb"><i style="width:${c.p * 100}%"></i></span></div>
      <div class="prog nx"><span class="tm">${t2}</span><span class="pn">${c.next}</span></div>
    </div>
    <div class="keys"><span><kbd>↑↓</kbd>换台</span><span><kbd>0–9</kbd>台号</span><span><kbd>← / OK</kbd>频道列表</span><span><kbd>→</kbd>控制栏</span></div>
  </div>`;
}
function liveInfo(on, instant) {
  const el = q('#plInfo'); if (!el) return;
  clearTimeout(P.infoT);
  if (on) {
    el.classList.add('on');
    if (instant || S.set.reduce) gsap.set(el, { opacity: 1, y: 0 });
    else gsap.fromTo(el, { opacity: 0, y: 30 }, { opacity: 1, y: 0, duration: .45, ease: 'expo.out', overwrite: true });
    P.infoT = setTimeout(() => liveInfo(false), 4500);
  } else if (el.classList.contains('on')) {
    gsap.to(el, { opacity: 0, y: 20, duration: .3, overwrite: true, onComplete: () => el.classList.remove('on') });
  }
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
    <div class="tl glass lq pl-fade" ${live ? '' : 'data-f data-g="pl" data-k="pl-tl" data-init data-act="tl"'} id="tl">
      <span class="time" id="tCur"></span>
      <div class="rail"><i class="buf" id="tBuf"></i><i class="played" id="tPlayed"></i><i class="pvseg" id="tPv"></i><i class="knob" id="tKnob"></i></div>
      <span class="time end" id="tEnd"></span>
    </div>
    <div class="pl-row">
      <button class="round glass lq pl-fade" data-f data-g="plb" data-k="pl-pp" data-act="toggle" id="pp" aria-label="播放/暂停">${icon('pause', 'fill')}</button>
      ${live ? '' : `<button class="round glass lq pl-fade" data-f data-g="plb" data-k="pl-rw" data-act="rw" aria-label="后退 10 秒">${icon('back10')}</button><button class="round glass lq pl-fade" data-f data-g="plb" data-k="pl-ff" data-act="ff" aria-label="前进 10 秒">${icon('fwd10')}</button>`}
      <span class="grow"></span>
      ${live ? `<button class="btn glass lq pl-fade" data-f data-g="plb" data-k="pl-ch" data-init data-act="chans">${icon('tv')}频道</button>`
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
/* 卡片出现时接过焦点（焦点在时间轴或控件隐藏时），让人一眼看出 OK 会做什么；正在预览快进或开着浮层时不抢 */
function cueTakeFocus(el) {
  if (M.open || P.pv != null || P.state !== 'play') return;
  if (!P.ui || F.cur === q('#tl')) focus(el, { instant: true });
}
function runCue() { if (P.nextOn) playEp(P.ep + 1); else if (P.skipOn) skipIntro(); }
function showChip(on) {
  P.skipOn = on;
  const el = q('#plSkip'); if (!el) return;
  if (on) { el.classList.add('on'); gsap.fromTo(el, { opacity: 0, x: 40 }, { opacity: 1, x: 0, duration: .5, ease: 'expo.out' }); cueTakeFocus(el); }
  else {
    if (F.cur === el) focus(q('#tl'), { instant: true });
    gsap.to(el, { opacity: 0, x: 40, duration: .3, onComplete: () => el.classList.remove('on') });
  }
}
function showNext(on) {
  P.nextOn = on;
  const el = q('#plNext'); if (!el) return;
  if (on) { el.classList.add('on'); gsap.fromTo(el, { opacity: 0, x: 60, scale: .92 }, { opacity: 1, x: 0, scale: 1, duration: .6, ease: 'expo.out' }); cueTakeFocus(el); }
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
  if (on && P.live) liveInfo(false);
  pl.classList.toggle('hide', !on);
  gsap.to($$('.pl-fade', pl), on
    ? { opacity: 1, y: 0, duration: .5, stagger: .015, ease: 'expo.out', overwrite: true }
    : { opacity: 0, y: 24, duration: .6, stagger: .01, ease: 'power2.in', overwrite: true });
}
/* 唤出控件；从隐藏状态唤出时焦点回到时间轴（直播没有可拖动的时间轴，回到“频道”按钮） */
const ctlHome = () => (P.live ? q('[data-k="pl-ch"]') : q('#tl'));
function kickUi(focusTl) {
  clearTimeout(P.hideT);
  if (!q('#player')) return;
  const wasHidden = !P.ui;
  setUi(true);
  if (wasHidden && focusTl && P.state !== 'error' && P.state !== 'ended') focus(ctlHome(), { instant: true });
  P.hideT = setTimeout(() => {
    if (!P.playing || M.open || P.pv != null || P.state !== 'play') { kickUi(); return; }
    setUi(false);
  }, 5000);
}

/* 直播 */
const LIVE_GRPS = ['全部', '影视', '纪录', '资讯'];
function chList() {
  // 只切分组不换台：正在看的频道不在这一组时，焦点默认落在组里第一个
  const chs = CHANNELS.filter(c => S.liveGrp === '全部' || c.grp === S.liveGrp);
  const init = (chs.find(c => c.id === S.liveCh) || chs[0]).id;
  return chs.map(c => `<button class="ch ${c.id === S.liveCh ? 'on' : ''}" data-f data-g="chs" data-k="ch-${c.id}" data-id="${c.id}" data-act="watch:${c.id}" ${c.id === init ? 'data-init' : ''}>
    <span class="num">${c.no}</span>
    <span class="info"><span class="nm">${c.name}</span><span class="pg">${c.now}</span><span class="pp"><i style="width:${c.p * 100}%"></i></span></span>
  </button>`).join('');
}
const live = {
  bd: 'crisp',
  html() {
    // 从播放器回来时，正在看的频道必须在列表里（换台可能换到了别的分组）
    const cur = CHANNELS.find(c => c.id === S.liveCh);
    if (cur && S.liveGrp !== '全部' && cur.grp !== S.liveGrp) S.liveGrp = '全部';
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
    // 预览稍等再切：连按方向键快速翻频道时不会每一格都换背景、闪雪花
    clearTimeout(liveT);
    if (el.classList.contains('ch')) {
      const c = CHANNELS.find(x => x.id === el.dataset.id);
      if (c !== liveCur) liveT = setTimeout(() => liveShow(c), 280);
    }
    if (el.classList.contains('slot')) epgPeek(el);
  },
  leave() { clearTimeout(liveT); },
  /* 节目单：在频道上按右进入（先把预览切到这个台），左右在几档节目间移动，从第一档按左或按返回回到频道 */
  onMove(dir, cur) {
    const pg = view.lastElementChild;
    if (dir === 'right' && cur.classList.contains('ch')) {
      clearTimeout(liveT);
      liveShow(CHANNELS.find(x => x.id === cur.dataset.id), true);
      focus($('#lvNow .slot', pg), { dir });
      return true;
    }
    if (!cur.closest('.epg')) return false;
    if (dir === 'up' || dir === 'down') { bump(cur, dir); return true; }
    if (dir === 'left' && !cur.previousElementSibling) { live.toList(); return true; }
    return false;
  },
  onBack() {
    if (F.cur && F.cur.closest('.epg')) { live.toList(); return true; }
    return false;
  },
  toList() {
    const pg = view.lastElementChild;
    const ch = (liveCur && $(`.ch[data-id="${liveCur.id}"]`, pg)) || F.mem.chs || $('.ch[data-init]', pg);
    focus(ch, { dir: 'left' });
    const s0 = $('#lvNow .slot', pg); if (s0) epgPeek(s0); // 大标题换回正在播出的节目
  },
  // 数字键：直接按台号跳到那个频道（列表里只移动焦点和预览，按 OK 再全屏）
  onKey(e, r) {
    if (r === 'ok' && NUM.buf) { chNumDone(); return true; }
    if (r !== 'num') return false;
    chNum(e.key, c => {
      const pg = view.lastElementChild;
      if (S.liveGrp !== '全部' && c.grp !== S.liveGrp) live.act.lgrp(null, '全部');
      clearTimeout(liveT);
      liveShow(c);
      focus($(`.ch[data-id="${c.id}"]`, pg));
    });
    return true;
  },
  // 菜单键：频道的快捷菜单
  menu(el) {
    if (!el || !el.classList.contains('ch')) return false;
    const c = CHANNELS.find(x => x.id === el.dataset.id);
    openLayer({
      from: el, w: 640,
      html: `<h2>${c.no}  ${c.name}</h2><p class="lead">正在播出：${esc(c.now)}</p>
        <div class="opt-list">
          <button class="opt-row" data-f data-init data-act="watch:${c.id}"><span class="opt-ic">${icon('play', 'fill')}</span><span class="main"><span class="t">全屏观看</span></span></button>
          <button class="opt-row" data-f data-act="epgOpen:${c.id}"><span class="opt-ic">${icon('list')}</span><span class="main"><span class="t">查看节目单</span><span class="s">可以预约后面的节目</span></span></button>
        </div><p class="drawer-tip">也可以直接按遥控器上的数字键，换到对应台号</p>`,
    });
    return true;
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
      gsap.fromTo($$('.ch', list), { opacity: 0, x: -24 }, { opacity: 1, x: 0, duration: .26, stagger: .015, ease: 'expo.out', clearProps: 'all' });
    },
    watch(el, id) { closeLayer(true); S.liveCh = id; go('player', { ch: id }); },
    epgOpen(el, id) {
      closeLayer(true);
      clearTimeout(liveT);
      liveShow(CHANNELS.find(x => x.id === id), true);
      focus($('#lvNow .slot', view.lastElementChild));
    },
    // 预约：开播前提醒（真实客户端用系统通知或应用内弹窗）
    resv(el, id, i) {
      const key = `${id}:${i}`, c = CHANNELS.find(x => x.id === id), p = epgOf(c)[+i];
      const on = !S.resv.has(key);
      on ? S.resv.add(key) : S.resv.delete(key);
      el.classList.toggle('rv', on);
      $('.okh', el).textContent = on ? 'OK 取消预约' : 'OK 预约';
      toast(on ? `已预约《${p.pn}》，${p.tm} 开播前 1 分钟提醒` : `已取消预约《${p.pn}》`, 'bell', on ? 'ok' : '');
    },
  },
};
/* 数字键换台：按下的数字显示在右上角，1.5 秒内可以再按一位；按满两位稍停后、或按 OK，立即换台 */
const NUM = { buf: '', t: 0, fn: null, route: '' };
function chNum(d, fn) {
  if (NUM.route && NUM.route !== route.name) chNumDone(true);
  NUM.buf = (NUM.buf + d).slice(-2); NUM.fn = fn; NUM.route = route.name;
  let el = $('#chNum', stage);
  if (!el) {
    el = document.createElement('div'); el.id = 'chNum'; el.className = 'ch-num glass dark';
    stage.append(el);
    if (!S.set.reduce) gsap.fromTo(el, { opacity: 0, scale: .9 }, { opacity: 1, scale: 1, duration: .18, ease: 'expo.out' });
  }
  const c = CHANNELS.find(x => x.no === NUM.buf.padStart(2, '0'));
  el.innerHTML = `<span class="d">${NUM.buf.padEnd(2, '–')}</span><span class="nm">${c ? c.name : NUM.buf.length < 2 ? '再按一位，或按 OK' : '没有这个台'}</span>`;
  clearTimeout(NUM.t);
  NUM.t = setTimeout(() => chNumDone(), NUM.buf.length >= 2 ? 450 : 1500);
}
function chNumDone(cancel) {
  clearTimeout(NUM.t);
  const no = NUM.buf.padStart(2, '0'), fn = NUM.fn, same = NUM.route === (route && route.name);
  const had = !!NUM.buf;
  NUM.buf = ''; NUM.fn = null; NUM.route = '';
  const el = $('#chNum', stage);
  if (el) gsap.to(el, { opacity: 0, duration: .16, onComplete: () => el.remove() });
  if (cancel || !had || !same) return;
  const c = CHANNELS.find(x => x.no === no);
  if (!c) { toast(`没有 ${no} 频道`, 'tv', ''); return; }
  fn && fn(c);
}
let liveCur = null, liveT = 0;
/* 节目单：正在播出 + 后面两档。真实客户端从 EPG 接口取完整的一天，这里只做三档示意 */
function epgOf(c) {
  const t = h => { const [hh, mm] = c.st.split(':').map(Number); return `${String(hh + h).padStart(2, '0')}:${String(mm).padStart(2, '0')}`; };
  return [
    { tm: c.st, pn: c.now, info: `${c.st} 开始  已播出 ${Math.round(c.p * 100)}%` },
    { tm: t(1), pn: c.next, info: `${t(1)} 开始  还有 ${Math.round(60 * (1 - c.p))} 分钟` },
    { tm: t(2), pn: c.later, info: `${t(2)} 开始  还有 ${Math.round(60 * (2 - c.p))} 分钟` },
  ];
}
/* 焦点在节目单上时，大标题换成那一档节目，看清楚再决定预约 */
function epgPeek(slot) {
  const box = $('#lvNow'), i = +slot.dataset.k.split('-')[1];
  if (!box || !liveCur) return;
  const p = epgOf(liveCur)[i], h = $('h1', box), info = $('.chn', box);
  if (h.textContent === p.pn) return;
  h.textContent = p.pn; info.textContent = p.info;
  fitTitle(h, 60);
  if (!S.set.reduce) gsap.fromTo([h, info], { opacity: 0, y: 10 }, { opacity: 1, y: 0, duration: .22, stagger: .03, ease: 'expo.out', overwrite: true });
}
function liveShow(c, instant) {
  if (!c || c === liveCur) return;
  liveCur = c;
  setBackdrop(IMG[c.img], { pos: c.pos, instant: true });
  const st = $('#static');
  if (st && !instant && !S.set.reduce) gsap.fromTo(st, { opacity: .9 }, { opacity: 0, duration: .6, ease: 'power2.out' });
  const box = $('#lvNow');
  if (!box) return;
  const progs = epgOf(c);
  box.innerHTML = `<span class="tag glass"><span class="dot pulse"></span>${c.no}  ${c.name}</span>
    <h1>${esc(c.now)}</h1>
    <div class="chn">${progs[0].info}</div>
    <div class="epg">${progs.map((p, i) => {
      const rv = S.resv.has(`${c.id}:${i}`);
      return `<button class="slot glass ${i === 0 ? 'now' : ''} ${rv ? 'rv' : ''}" data-f data-g="epg" data-k="epg-${i}" data-act="${i === 0 ? `watch:${c.id}` : `resv:${c.id}:${i}`}">
        <span class="tm">${i === 0 ? `正在播出  ${p.tm}` : p.tm}<em class="okh">${i === 0 ? 'OK 全屏观看' : rv ? 'OK 取消预约' : 'OK 预约'}</em><span class="bell">${icon('bell')}</span></span>
        <span class="pn">${esc(p.pn)}</span>${i === 0 ? `<span class="pb"><i style="width:${c.p * 100}%"></i></span>` : ''}</button>`;
    }).join('')}</div>`;
  fitTitle($('h1', box), 60);
  if (!instant) gsap.fromTo(box.children, { opacity: 0, y: 18 }, { opacity: 1, y: 0, duration: .3, stagger: .03, ease: 'expo.out', overwrite: true });
}

/* 我的 */
const MINE_EMPTY = {
  cont: '<p class="mine-empty">看到一半的片子会出现在这里，下次从这里接着看。</p>',
  fav: '<p class="mine-empty">在详情页点“收藏”，片子会出现在这里。</p>',
  hist: '<p class="mine-empty">还没有播放记录。</p>',
};
const mine = {
  bd: 'soft',
  html() {
    const cont = Object.keys(S.progress).map(byId);
    const favs = [...S.favs].map(byId);
    return `<div class="mine"><div class="vscroll" data-vs data-padt="170" data-padb="80" style="top:0"><div class="inner" style="padding-top:170px">
      <section class="mine-sec" data-key="cont" data-in><h2>继续观看<small>${cont.length} 部</small></h2>
        ${cont.length ? `<div class="track-clip"><div class="track">${cont.map(it => card(it, { kind: 'wide', g: 'm-cont', k: 'mc-' + it.id, act: 'resume:' + it.id })).join('')}</div></div>` : MINE_EMPTY.cont}</section>
      <section class="mine-sec" data-in><h2>我的收藏<small>${favs.length} 部</small></h2>
        ${favs.length ? `<div class="track-clip"><div class="track">${favs.map(it => card(it, { g: 'm-fav', k: 'mf-' + it.id })).join('')}</div></div>` : MINE_EMPTY.fav}</section>
      <section class="mine-sec" data-key="hist" data-in><h2>播放记录</h2>
        ${cont.length ? `<div class="hist">${cont.map(it => { const p = S.progress[it.id]; return `<button class="opt-row" data-f data-g="m-hist" data-k="mh-${it.id}" data-id="${it.id}" data-act="resume:${it.id}">
          <img src="${IMG[it.bd]}" style="object-position:${it.bp};${fxOf(it)}" alt="">
          <span class="main"><span class="t">${esc(it.title)}</span><span class="s">${it.eps ? `看到第 ${p.ep} 集  ` : ''}${Math.round(p.p * 100)}%</span></span>
          <span class="end">${p.ago}</span></button>`; }).join('')}</div>` : MINE_EMPTY.hist}</section>
    </div></div></div>`;
  },
  mount() { const f = byId(Object.keys(S.progress)[0]) || byId([...S.favs][0]) || T[0]; setBackdrop(IMG[f.bd], { fx: f.fx, pos: f.bp }); },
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
const CHUP_NAMES = { prev: '上一台', next: '下一台' };
/* 多档设置：选项、显示名、浮层标题和说明 */
const SET_CHOICES = {
  speed: { list: ['0.75×', '1.0×', '1.25×', '1.5×', '2.0×'], label: v => v, title: '默认播放速度', lead: '每次开始播放时使用的速度，播放中仍可单独调整。' },
  fx: { list: ['auto', 'full', 'mid', 'lite'], label: v => FX_NAMES[v], desc: v => v === 'auto' ? `这台设备会用“${FX_NAMES[autoFx()]}”` : FX_DESC[v], title: '界面效果', lead: '“自动”让电视和盒子用流畅、手机用均衡、电脑用完整。电视的显卡比手机弱很多，“流畅”看起来差别不大，换页和滚动更稳。' },
  glass: { list: ['clear', 'std', 'frost'], label: v => GLASS_NAMES[v], title: '玻璃材质', lead: '清透更通透，磨砂在亮画面上更容易看清文字。' },
  chUp: { list: ['prev', 'next'], label: v => CHUP_NAMES[v], title: '上键换台方向', lead: '直播时按上键（或频道 + 键）换到哪个台。默认是上一台（台号减小），和现在的客户端一致；下键和频道 − 键总是反方向。' },
};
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
    </div>
    <div class="group-t">直播</div>
    <div class="group">
      <button class="set-row" data-f data-g="set" data-k="s-chup" data-act="setC:chUp"><span class="main"><span class="t">上键换台</span><span class="s">也作用于频道 + 键；数字键随时可以直接换台</span></span><span class="end">${miniSeg(['上一台', '下一台'], CHUP_NAMES[s.chUp])}</span></button>
    </div>`;
  if (k === 'look') return `<h2>外观</h2><p class="lead">液态玻璃会透出它下面的画面。效果越完整，越吃显卡性能。</p>
    <div class="group">
      <button class="set-row" data-f data-g="set" data-k="s-glass" data-act="setC:glass"><span class="main"><span class="t">玻璃材质</span><span class="s">清透更通透，磨砂更易读</span></span><span class="end">${miniSeg(['清透', '标准', '磨砂'], GLASS_NAMES[s.glass])}</span></button>
      <button class="set-row" data-f data-g="set" data-k="s-fx" data-act="setC:fx"><span class="main"><span class="t">界面效果</span><span class="s" id="fxS">${fxSub()}</span></span><span class="end">${miniSeg(['自动', '完整', '均衡', '流畅'], FX_NAMES[s.fx])}</span></button>
      <button class="set-row" data-f data-g="set" data-k="s-reduce" data-act="setT:reduce"><span class="main"><span class="t">减少动态效果</span><span class="s">关闭倾斜、回弹和背景缓慢移动</span></span><span class="end">${sw(s.reduce)}</span></button>
    </div>`;
  return `<h2>关于</h2><p class="lead">StreamBox v3 交互原型</p>
    <div class="group"><div class="set-row" data-f data-g="set" data-k="s-about"><dl class="kv">
      <dt>版本</dt><dd>3.0 设计原型</dd><dt>动画</dt><dd>GSAP 3.13</dd><dt>画布</dt><dd>1920 × 1080，按窗口等比缩放</dd><dt>插件</dt><dd>JAR 站点仅在 Android 设备显示</dd></dl></div></div>
    <div class="group-t">遥控器与键盘</div>
    <div class="keys"><span class="keycap"><kbd>方向键</kbd>移动焦点</span><span class="keycap"><kbd>OK</kbd>选择</span><span class="keycap"><kbd>长按 OK / 菜单键</kbd>片子的快捷操作</span><span class="keycap"><kbd>返回</kbd>逐层返回，首页连按两次退出</span><span class="keycap"><kbd>菜单键</kbd>当前页面的更多操作</span><span class="keycap"><kbd>数字键</kbd>直播时直接换到对应台号</span><span class="keycap"><kbd>语音键</kbd>搜索片名</span></div>`;
}
/* 示意二维码（固定种子的伪随机点阵 + 三个定位角），添加配置源和手机输入共用 */
function qrCells(seed) {
  const rnd = () => (seed = (seed * 9301 + 49297) % 233280) / 233280;
  return Array.from({ length: 441 }, (_, i) => {
    const x = i % 21, y = Math.floor(i / 21);
    const finder = (a, b) => x >= a && x < a + 7 && y >= b && y < b + 7;
    if (finder(0, 0) || finder(14, 0) || finder(0, 14)) {
      const fx = x < 7 ? x : x - 14, fy = y < 7 ? y : y - 14;
      const ring = fx === 0 || fx === 6 || fy === 0 || fy === 6, core = fx >= 2 && fx <= 4 && fy >= 2 && fy <= 4;
      return ring || core ? '<i></i>' : '<i class="o"></i>';
    }
    return rnd() > .52 ? '<i></i>' : '<i class="o"></i>';
  }).join('');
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
  // 从导航下来先进侧栏的当前分区
  onMove(dir, cur) {
    if (dir !== 'down' || !orn.contains(cur)) return false;
    focus($('.side-item.sel', view.lastElementChild), { dir });
    return true;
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
        opacity: 0, y: -14, duration: .1, ease: 'power2.in',
        onComplete() { main.innerHTML = setSection(k); gsap.set(main, { y: 0 }); initSwitches(main); gsap.fromTo(main, { opacity: 0, y: 20 }, { opacity: 1, y: 0, duration: .25, ease: 'expo.out' }); },
      });
    },
    setT(el, key) {
      S.set[key] = !S.set[key];
      flip($('.sw', el), S.set[key]);
      if (key === 'reduce') setTimeout(applyMotion, 450);
    },
    /* 多档选项：OK 打开从这一行长出来的选择浮层（左键要留给“回到侧栏”，所以不用左右改值） */
    setC(el, key) {
      const { list, label, title, lead, desc } = SET_CHOICES[key];
      openLayer({
        from: el, w: 640,
        html: `<h2>${title}</h2><p class="lead">${lead}</p><div class="opt-list">${list.map(v => `<button class="opt-row ${v === S.set[key] ? 'sel' : ''}" data-f ${v === S.set[key] ? 'data-init' : ''} data-act="setPick:${key}:${v}"><span class="main"><span class="t">${label(v)}</span>${desc ? `<span class="s">${desc(v)}</span>` : ''}</span><span class="end"><span class="check">${icon('check')}</span></span></button>`).join('')}</div>`,
      });
    },
    srcToggle(el, name) {
      const x = SOURCES.find(s => s.name === name);
      if (x.st === 'local') { bump(el, 'right'); toast('荐片插件只能在 Android 设备上运行', 'phone', ''); return; }
      S.srcOn[name] = !S.srcOn[name];
      flip($('.sw', el), S.srcOn[name]);
      libLoaded.clear(); // 站点变了，片库下次进入时重新加载
    },
    syncCfg(el) {
      const s = $('#syncS');
      const ic = $('.end svg', el);
      s.innerHTML = '<span class="dot warn pulse"></span><span class="shimmer">正在更新配置目录</span>';
      if (ic && !S.set.reduce) gsap.fromTo(ic, { rotate: 0 }, { rotate: 720, duration: 1.4, ease: 'power2.inOut' });
      setTimeout(() => { s.innerHTML = '<span class="dot"></span>已同步  刚刚  23 个站点'; toast('配置目录已更新'); }, 1500);
    },
    addCfg(el) {
      openLayer({ from: el, w: 760, html: `<h2>添加配置源</h2><p class="lead">用手机相机扫描二维码，在手机上粘贴配置地址，电视会自动收到。</p><div class="qr">${qrCells(7)}</div>
        <div class="opt-list"><button class="opt-row" data-f data-init data-act="cfgDone"><span class="main"><span class="t">我已在手机上提交</span><span class="s">没有手机时，也可以在电脑上打开 192.168.1.20:7788</span></span><span class="end">${icon('chevR')}</span></button></div>` });
    },
  },
};
ACT.setPick = (el, key, v) => {
  const row = M.from;
  $$('.opt-row', M.box).forEach(r => r.classList.toggle('sel', r === el));
  S.set[key] = v;
  if (key === 'glass' || key === 'fx') applyGlass();
  if (key === 'fx' && $('#fxS')) $('#fxS').textContent = fxSub();
  if (key === 'speed') P.speed = parseFloat(v);
  setTimeout(() => {
    closeLayer();
    const label = SET_CHOICES[key].label(v);
    if (!row) return;
    $$('.mini-seg span', row).forEach(s => s.classList.toggle('on', s.textContent === label));
    const on = $('.mini-seg span.on', row);
    if (on && !S.set.reduce) gsap.fromTo(on, { scale: .7 }, { scale: 1, duration: .25, ease: 'back.out(2)' });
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
  if (on) tl.to(k, { width: 54, duration: .06 }).to(k, { x: 22, duration: .08 }).to(k, { x: 38, width: 38, duration: .18, ease: 'back.out(2)' });
  else tl.to(k, { x: 22, width: 54, duration: .06 }).to(k, { x: 0, duration: .08 }).to(k, { width: 38, duration: .18, ease: 'back.out(2)' });
}

const PAGES = { home, library, live, mine, search, settings, detail, player };

/* 播放键：直接播放焦点所在的片子（有进度就续播），不用先进详情；详情页里播放这部片子 */
function playFocused() {
  const el = F.cur;
  if (el && el.classList.contains('ch')) { activate(el); return; } // 直播频道：直接全屏观看
  // 首页顶部的按钮没有 data-id，播放的是当前主推的那部
  const it = titleOf(el) || (el && el.closest('.feature') ? S.featured : null) || (route && route.name === 'detail' ? byId(route.params.id) : null);
  if (!it) { el && bump(el, 'down'); return; }
  press(el);
  startPlayer(el && el.classList.contains('card') ? el : null, it.id);
}

/* ─────────────── 快捷菜单：长按 OK 或菜单键 ─────────────── */
let okHold = null;
const titleOf = el => el && el.dataset.id ? byId(el.dataset.id) : null;
/* 菜单键：片子上打开快捷菜单；页面有自己的菜单（片库排序、直播频道、详情页这部片子）就打开页面菜单；
   都没有时回弹并提示，而不是毫无反应 */
function menuKey() {
  const el = F.cur;
  if (titleOf(el)) { cardMenu(el); return; }
  if (page && page.menu && page.menu(el)) return;
  if (el) bump(el, 'down');
  toast('这里没有更多操作，在片子上按菜单键可以打开快捷菜单', 'info', '');
}
function cardMenu(el, it = titleOf(el)) {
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
  $$('.shelf[data-key="cont"] h2 small, .mine-sec[data-key="cont"] h2 small', pg).forEach(s => { s.textContent = `${n} 部`; });
  if (!n) {
    // 继续观看被清空：首页整行收起（上下键会跳过它），我的页面换成空状态
    const sh = $('.shelf[data-key="cont"]', pg);
    if (sh) gsap.to(sh, { opacity: 0, duration: .3, delay: .5, onComplete() {
      sh.remove();
      if (route.name === 'home' && F.cur && F.cur.isConnected && pg.contains(F.cur)) home.ensure(F.cur);
    } });
    setTimeout(() => {
      const tc = $('.mine-sec[data-key="cont"] .track-clip', pg); if (tc) tc.outerHTML = MINE_EMPTY.cont;
      const hs = $('.mine-sec[data-key="hist"] .hist', pg); if (hs) hs.outerHTML = MINE_EMPTY.hist;
    }, 750);
  }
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
  const k = e.key.toLowerCase();
  if (route && route.name === 'player' && PLAYER_KEYS[k]) return PLAYER_KEYS[k];
  // 播放器外：P = 播放键，M = 菜单键（搜索页的字母留给输入）
  if (route && route.name !== 'search' && (k === 'p' || k === 'm')) return k === 'p' ? 'playpause' : 'menu';
  // 数字键只在直播（频道列表和直播播放器）里用来换台；搜索页的数字留给键盘输入
  if (/^[0-9]$/.test(e.key) && route && (route.name === 'live' || (route.name === 'player' && P.live))) return 'num';
  return REMOTE[e.key] || null;
}
addEventListener('keydown', e => {
  if (exited) { location.reload(); return; }
  if (keysLocked()) { e.preventDefault(); return; }
  bdbKick();
  // 正在输入框里打字：只接管 Enter（提交）、Esc（返回）和上下键（离开输入框），其余交给输入法
  const inp = e.target instanceof HTMLInputElement ? e.target : null;
  if (inp) {
    if (e.isComposing || e.keyCode === 229) return;
    if (e.key === 'Enter') { e.preventDefault(); activate(inp); return; }
    if (e.key === 'Escape') { e.preventDefault(); back(); return; }
    if (e.key !== 'ArrowDown' && e.key !== 'ArrowUp') return;
    inp.blur();
  }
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
  else if (r === 'menu' && !M.open) menuKey();
  else if (r === 'playpause' && !M.open) playFocused();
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
  bdbKick();
  const el = e.target.closest('[data-f]');
  if (!el) return;
  if (M.open && !M.box.contains(el)) return;
  focus(el, { pointer: true });
  if (el.tagName !== 'INPUT') activate(el); // 点进输入框只是开始输入，不是提交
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
  bdbKick();
  const vs = e.target.closest('[data-vs]');
  if (!vs) { if (!M.open && page && page.onWheel) page.onWheel(e); return; }
  const inner = vs.firstElementChild;
  const y = gsap.getProperty(inner, 'y') || 0;
  const ny = Math.max(Math.min(0, y - e.deltaY / SCALE), Math.min(0, vs.clientHeight - inner.scrollHeight));
  gsap.to(inner, { y: ny, duration: .5, ease: 'expo.out', overwrite: true });
}, { passive: true });

/* ─────────────── 启动：直接进入首页，没有开屏动画 ─────────────── */
function boot() {
  buildRefractionMap();
  applyGlass(); applyMotion();
  ornBuild();
  render('home', {});
  const hint = $('#hint');
  gsap.fromTo(hint, { opacity: 0, y: 20 }, { opacity: 1, y: 0, duration: .6, delay: .6, ease: 'expo.out' });
  gsap.to(hint, { opacity: 0, y: 20, duration: .5, delay: 6 });
}
boot();
