// 沈阳理工大学本科正方教务。仅使用当前学校页面的本人会话。
const portal = 'https://jxw.sylu.edu.cn';
const loginPath = '/xtgl/login_slogin.html';
const bridge = window.shiguangBridgePromise;
const loginRequired = '请在沈理本科教务重新登录后再采集';
const text = value => typeof value === 'string' ? value.trim() : '';

if (location.origin !== portal || location.pathname === loginPath ||
    document.querySelector('form input[type="password"]')) throw Error(loginRequired);

const yearValue = value => /^(?:20\d{2}|2100)$/.test(value);
const labels = {'3': '第一学期', '12': '第二学期', '16': '第三学期（短学期）'};
const names = {'3': '上学期', '12': '下学期', '16': '小学期'};
const label = ([y, t]) => `${y}–${Number(y) + 1} ${names[t]}`;
const order = ([y, t]) => Number(y) * 2 + (t === '3' ? 0 : 1);
const now = new Date();
// 与客户端 CourseTermCatalog 使用相同月份边界：8 月到次年 1 月是上学期，2 到 7 月是下学期。
let anchor = [String(now.getFullYear() - (now.getMonth() + 1 <= 7 ? 1 : 0)),
  now.getMonth() + 1 >= 2 && now.getMonth() + 1 <= 7 ? '12' : '3'];
const pageYear = document.querySelector('#xnm,[name=xnm]')?.value;
const pageTerm = document.querySelector('#xqm,[name=xqm]')?.value;
const pageChoice = yearValue(pageYear) && (pageTerm === '3' || pageTerm === '12') ? [pageYear, pageTerm] : null;
// 教务已经切到比日期推算更新的学期，就从它开始列。
if (pageChoice && order(pageChoice) > order(anchor)) anchor = pageChoice;
// 从本学期往前数的上下学期，不用再手输学年。
const regular = [];
for (let [y, t] = [Number(anchor[0]), anchor[1]]; regular.length < 13;) {
  regular.push([String(y), t]);
  if (t === '12') t = '3'; else { t = '12'; y--; }
}
const recent = regular.slice(0, 5);
const earlier = [0, 1, 2].map(k => [String(Number(anchor[0]) - k), '16']).concat(regular.slice(5));
async function choose(title, items, selected) {
  const index = await bridge.showSingleSelection(title, JSON.stringify(items), selected);
  if (index == null || !(index >= 0 && index < items.length)) throw Error('已取消采集');
  return index;
}
const same = ([y, t]) => pageChoice && y === pageChoice[0] && t === pageChoice[1];
const first = await choose('导入哪个学期',
  [...recent.map((s, i) => label(s) + (i === 0 ? '（本学期）' : '')), '更早的学期 / 小学期…'],
  Math.max(0, recent.findIndex(same)));
const [year, term] = first < recent.length ? recent[first]
  : earlier[await choose('更早的学期', earlier.map(label), 0)];

async function request(path, fields, signal) {
  const response = await fetch(portal + path, {
    method: 'POST',
    mode: 'same-origin',
    credentials: 'same-origin',
    headers: {
      'Content-Type': 'application/x-www-form-urlencoded;charset=UTF-8',
      'X-Requested-With': 'XMLHttpRequest',
    },
    body: new URLSearchParams({xnm: year, xqm: term, ...fields}),
    signal,
  });
  const body = await response.text();
  if (response.status === 401 || response.status === 403 || response.url.includes(loginPath) ||
      (/^\s*</.test(body) && /login_slogin|用户登录|统一身份认证|type=["']password/i.test(body))) {
    throw Error(loginRequired);
  }
  if (!response.ok) throw Error('沈理教务请求失败，请重试');
  try { return JSON.parse(body); }
  catch (_) { throw Error('沈理教务未返回可识别的课表数据'); }
}

// 教务的周次写法：1-16周、2-6（双）周、第17周、17周(补)。
// 开头的「第」和末尾括号里的备注不影响周次；其余认不出的写法整行跳过并提示。
function weeksFor(expression) {
  const weeks = new Set();
  for (const raw of text(expression).split(/[,，、;；]/)) {
    let part = raw.trim();
    let parity = null;
    for (;;) {
      const note = part.match(/^(.*?)\s*[（(]\s*([^（）()]*?)\s*[）)]\s*(周?)$/);
      if (!note) break;
      if (note[2] === '单' || note[2] === '双') {
        if (parity) return [];
        parity = note[2];
      }
      part = note[1] + note[3];
    }
    const match = part.match(/^第?\s*(\d+)\s*(?:[-~～至到—–]\s*(\d+))?\s*周?\s*([单双])?\s*周?$/);
    if (!match || match[3] && parity) return [];
    parity = parity ?? match[3];
    const start = Number(match[1]), end = Number(match[2] ?? match[1]);
    if (start < 1 || end < start || end > 60) return [];
    for (let week = start; week <= end; week++) {
      if (parity === '单' && week % 2 === 0 || parity === '双' && week % 2 === 1) continue;
      weeks.add(week);
    }
  }
  return [...weeks].sort((a, b) => a - b);
}

function dateOnly(value) {
  const match = text(value).match(/^(\d{4})[-/年](\d{1,2})[-/月](\d{1,2})(?=$|[ T日/至])/);
  if (!match) return null;
  const iso = [match[1], match[2].padStart(2, '0'), match[3].padStart(2, '0')].join('-');
  const date = new Date(iso + 'T00:00:00Z');
  return Number.isFinite(date.valueOf()) && date.toISOString().slice(0, 10) === iso ? iso : null;
}

async function semesterStart(payload) {
  const reported = dateOnly(payload.xqksrq);
  if (reported) return reported;
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), 5000);
  try {
    const calendar = await request('/kbcx/xskbcxZccx_cxZcByXnxq.html?gnmkdm=N2154', {}, controller.signal);
    const first = Array.isArray(calendar) ? calendar.find(week =>
      /^(?:第)?1(?:周)?$/.test(String(week?.zs ?? week?.zsmc ?? '').trim())) : null;
    return dateOnly(first?.rq ?? first?.zcrq ?? first?.ksrq);
  } catch (_) {
    return null;
  } finally {
    clearTimeout(timer);
  }
}

window.shiguangBridge.showToast('正在读取沈理本科课表…');
const payload = await request('/kbcx/xskbcx_cxXsKb.html', {kblx: '1'});
if (!Array.isArray(payload?.kbList)) throw Error('沈理教务未返回课表列表，请确认登录后重试');

const slots = captureTools.presetTimeSlots;
const courses = [];
// 跳过的排课带上课名和原文，预览里直接告诉用户是哪门课、哪里没认出来。
const skipped = [];
const skip = (row, reason) => skipped.push(
  `「${text(row?.kcmc) || '未命名课程'}」${reason}，未导入，可在课表里手动补上`);
for (const row of payload.kbList) {
  const name = text(row?.kcmc);
  const day = Number(row?.xqj);
  const sections = String(row?.jc ?? '').trim().match(/^(\d+)\s*(?:[-~～至到—–]\s*(\d+))?\s*节?$/);
  if (!name) { skip(row, '缺少课程名'); continue; }
  if (!Number.isInteger(day) || day < 1 || day > 7) { skip(row, '没有上课星期'); continue; }
  if (!sections) { skip(row, `节次「${text(row?.jc) || '空'}」无法识别`); continue; }
  const startSection = Number(sections[1]), endSection = Number(sections[2] ?? sections[1]);
  const weeks = weeksFor(row.zcd);
  if (startSection < 1 || endSection < startSection || endSection > slots.length) {
    skip(row, `节次「${text(row.jc)}」超出 ${slots.length} 节作息`); continue;
  }
  if (!weeks.length) { skip(row, `周次「${text(row.zcd) || '空'}」无法识别`); continue; }
  courses.push({
    name, day, startSection, endSection, weeks,
    teacher: text(row.xm), position: text(row.cdmc),
    courseCode: text(row.kch_id ?? row.kch), teachingClassId: text(row.jxb_id),
  });
}

const start = await semesterStart(payload);
await bridge.savePresetTimeSlots(JSON.stringify(slots));
await bridge.saveCourseConfig(JSON.stringify({
  sourceTerm: year + '-' + (Number(year) + 1) + ' ' + labels[term],
  skippedRows: skipped.length,
  skippedCourses: skipped,
  semesterStartDate: start,
  confirmSemesterStart: start == null,
}));
await bridge.saveImportedCourses(JSON.stringify(courses));
window.shiguangBridge.notifyTaskCompletion();
