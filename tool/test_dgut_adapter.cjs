// 东莞理工学院适配脚本离线夹具：node --test tool/test_dgut_adapter.cjs
// 页面结构按 2026-12 东莞理工实际页面（强智新版 qz-weeklyTable）合成，不访问真实教务。
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const test = require('node:test');

const source = fs.readFileSync(path.join(__dirname, '../assets/adapters/dgut.js'), 'utf8');
const AsyncFunction = (async () => {}).constructor;
const adapter = new AsyncFunction('window', 'document', 'location', 'fetch', 'DOMParser', 'captureTools', source);

const ORIGIN = 'https://jwx.dgut.edu.cn';
const WEEKDAYS = ['星期一', '星期二', '星期三', '星期四', '星期五', '星期六', '星期日'];

/* ---------- 测试用极简 DOM：够解析 select/option 与 table/tr/td/li/span ---------- */

function decodeEntities(text) {
  return text.replace(/&(#x?[0-9a-fA-F]+|[a-zA-Z]+);/g, (whole, code) => {
    if (code === 'nbsp') return '\u00a0';
    if (code === 'amp') return '&';
    if (code === 'lt') return '<';
    if (code === 'gt') return '>';
    if (code === 'quot') return '"';
    if (code === 'apos') return "'";
    if (code[0] === '#') {
      const n = code[1] === 'x' || code[1] === 'X' ? parseInt(code.slice(2), 16) : parseInt(code.slice(1), 10);
      return Number.isFinite(n) && n > 0 ? String.fromCodePoint(n) : whole;
    }
    return whole;
  });
}

function parseAttrs(raw) {
  const attrs = {};
  const re = /([^\s=\/]+)(?:\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]+)))?/g;
  let m;
  while ((m = re.exec(raw)) !== null) attrs[m[1].toLowerCase()] = decodeEntities(m[2] ?? m[3] ?? m[4] ?? '');
  return attrs;
}

class TextNode {
  constructor(text) { this.nodeType = 3; this.textContent = text; }
}

class Element {
  constructor(tag, attrs = {}) {
    this.nodeType = 1;
    this.tagName = tag.toUpperCase();
    this._attrs = attrs;
    this.childNodes = [];
    this.parentNode = null;
  }
  append(node) { node.parentNode = this; this.childNodes.push(node); }
  getAttribute(name) {
    const key = name.toLowerCase();
    return Object.prototype.hasOwnProperty.call(this._attrs, key) ? this._attrs[key] : null;
  }
  hasAttribute(name) { return Object.prototype.hasOwnProperty.call(this._attrs, name.toLowerCase()); }
  get children() { return this.childNodes.filter(node => node.nodeType === 1); }
  get textContent() { return this.childNodes.map(node => node.textContent).join(''); }
  get value() { return this.getAttribute('value') ?? this.textContent; }
  get selected() {
    if (this.tagName !== 'OPTION') return false;
    if (this.hasAttribute('selected')) return true;
    const select = this.parentNode;
    if (!select || select.tagName !== 'SELECT') return false;
    const options = select.querySelectorAll('option');
    return options[0] === this && !options.some(option => option.hasAttribute('selected'));
  }
  matches(selector) {
    let m = selector.match(/^#([\w-]+)$/);
    if (m) return this.getAttribute('id') === m[1];
    m = selector.match(/^([a-zA-Z][\w-]*)?\.([\w-]+)$/);
    if (m) {
      const classes = String(this.getAttribute('class') || '').split(/\s+/);
      return (!m[1] || this.tagName === m[1].toUpperCase()) && classes.includes(m[2]);
    }
    m = selector.match(/^([a-zA-Z][\w-]*)?\[([\w-]+)(?:=(?:"([^"]*)"|'([^']*)'|([^\]]+)))?\]$/);
    if (m) {
      if (m[1] && this.tagName !== m[1].toUpperCase()) return false;
      if (!this.hasAttribute(m[2])) return false;
      const wanted = m[3] ?? m[4] ?? m[5];
      return wanted === undefined || this.getAttribute(m[2]) === wanted;
    }
    if (/^[a-zA-Z][\w-]*$/.test(selector)) return this.tagName === selector.toUpperCase();
    throw new Error('unsupported selector in fixture DOM: ' + selector);
  }
  descendants(out = []) {
    for (const child of this.childNodes) {
      if (child.nodeType !== 1) continue;
      out.push(child);
      child.descendants(out);
    }
    return out;
  }
  querySelectorAll(selector) {
    const parts = selector.split(',').map(part => part.trim());
    return this.descendants().filter(node => parts.some(part => node.matches(part)));
  }
  querySelector(selector) { return this.querySelectorAll(selector)[0] || null; }
  getElementById(id) { return this.descendants().find(node => node.getAttribute('id') === id) || null; }
}

const VOID_TAGS = new Set(['area', 'base', 'br', 'col', 'embed', 'hr', 'img', 'input', 'link', 'meta', 'source', 'wbr']);

class MiniDOMParser {
  parseFromString(html) {
    const root = new Element('#document');
    const cleaned = String(html).replace(/<!--[\s\S]*?-->/g, '');
    const stack = [root];
    const tokenRe = /<(\/?)([a-zA-Z][a-zA-Z0-9]*)([^>]*)>|([^<]+)/g;
    let m;
    while ((m = tokenRe.exec(cleaned)) !== null) {
      const top = stack[stack.length - 1];
      if (m[4] !== undefined) {
        if (m[4]) top.append(new TextNode(decodeEntities(m[4])));
        continue;
      }
      const closing = m[1] === '/';
      const tag = m[2].toLowerCase();
      if (closing) {
        for (let i = stack.length - 1; i >= 1; i--) {
          if (stack[i].tagName === tag.toUpperCase()) { stack.length = i; break; }
        }
        continue;
      }
      const selfClosing = /\/\s*$/.test(m[3]) || VOID_TAGS.has(tag);
      const node = new Element(tag, parseAttrs(m[3]));
      top.append(node);
      if (!selfClosing) stack.push(node);
    }
    return root;
  }
}

/* ---------- 教务页面夹具（强智新版 qz-weeklyTable） ---------- */

const TERMS = ['2027-2028-1', '2026-2027-1', '2025-2026-2', '2024-2025-2'];

function courseLi({ name, teacher = '', time = '', place = '', code = '' }) {
  return `<li class="courselists-item qz-hasCourse-1"><div class="qz-hasCourse-title qz-ellipse">${name}</div>` +
    `<p class="qz-hasCourse-detaillists"><span class="qz-hasCourse-detailitem qz-hasCourse-abbrinfo">老师:${teacher};时间:${time};地点:${place}</span>` +
    `<span class="qz-default" name="kchSpan">;课程编号:${code}</span></p></li>`;
}

function dataCell(items, attrs = '') {
  if (!items || !items.length) return `<td class="qz-weeklyTable-td qz-hasCourse" rowspan="1" name="kbDataTd"${attrs}></td>`;
  return `<td class="qz-weeklyTable-td qz-hasCourse" name="kbDataTd"${attrs}><div class="td-cell qz-flex-col"><ul class="courselists qz-flex-col" name="kbdataUl">` +
    `${items.map(courseLi).join('')}</ul><div class="qz-tooltip"><div class="qz-tooltipContent"><ul class="qz-toolitiplists">` +
    `<li class="qz-toolitiplists"><div class="qz-tooltipContent-title qz-ellipse">${items[0].name}</div></li></ul></div></div></div></td>`;
}

function timeCell(label, detail = '') {
  return `<td class="qz-weeklyTable-td qz-weeklyTable-label" name="timeTd"><div class="td-cell qz-flex-col"><div class="index-title">${label}</div><div class="index-detailtext">${detail}</div></div></td>`;
}

function weeklyTable(rows) {
  return `<table class="qz-weeklyTable" border="1"><thead><tr class="qz-weeklyTable-tr"><th class="qz-weeklyTable-th qz-weeklyTable-label">周次</th>` +
    `${WEEKDAYS.map(day => `<th class="qz-weeklyTable-th qz-ellipse">${day}</th>`).join('')}</tr></thead><tbody>${rows.join('')}</tbody></table>`;
}

function termRow(label, detail, cells) {
  return `<tr class="qz-weeklyTable-tr">${timeCell(label, detail)}${cells.join('')}</tr>`;
}

function optionsHtml(selected) {
  return TERMS.map(term => `<option value="${term}"${term === selected ? ' selected="selected"' : ''}>${term}</option>`).join('');
}

function timetablePage({ selected = '2026-2027-1', tableHtml, scheme = 'SCHEME-1' } = {}) {
  return `<html><body><form id="searchFrom"><select id="xnxq01id" name="xnxq01id" lay-filter="xnxq01id">${optionsHtml(selected)}</select>` +
    `<select id="kbjcmsid" name="kbjcmsid"><option value="${scheme}" selected="selected">默认节次模式</option></select>` +
    `${tableHtml}</form><div class="qz-tooltip"><div class="qz-tooltipContent"><div class="qz-tooltipContent-title">线性代数</div></div></div></body></html>`;
}

const empty = () => dataCell([]);

const mainRows = [
  termRow('0102节', '(01、02小节)', [
    dataCell([{ name: '高等数学', teacher: '张三', time: '1-16周[1-2节]', place: '7号楼(7B-101)', code: '0000001' }]),
    dataCell([
      { name: '程序设计基础', teacher: '李四', time: '1-12周[1-2节]', place: '7号楼(7B-102)', code: '0000002' },
      { name: '人工智能导论', teacher: '王五', time: '13-16周[1-2节]', place: '()', code: '0000003' },
    ]),
    dataCell([{ name: '线性代数', teacher: '赵六', time: '1-9周(单)[1-2节]', place: '7号楼(7B-103)', code: '0000004' }]),
    dataCell([{ name: '离散数学', teacher: '钱七', time: '1-8周[1-2节]', place: '教一-201', code: '0000005' }]),
    empty(),
    dataCell([{ name: '大学英语', teacher: '孙八', time: '2-4,8-20双周[1-2节]', place: '教一-202', code: '0000006' }]),
    empty(),
  ]),
  termRow('0304节', '(03、04小节)', [
    dataCell([{ name: '数据结构', teacher: '周九', time: '1-16周[3-4节]', place: '实验楼-301', code: '0000007' }]),
    empty(), empty(), empty(), empty(), empty(), empty(),
  ]),
  termRow('0506节', '(05、06小节)', [
    empty(), empty(),
    dataCell([{ name: 'Python数据分析', teacher: '吴十', time: '1-16周[5-7节]', place: '6号楼F座(6F-202)', code: '0000008' }], ' rowspan="2"'),
    empty(), empty(), empty(), empty(),
  ]),
  // 上一行星期三被 rowspan 覆盖，本行只有 6 个单元格：周一、周二、周四、周五、周六、周日。
  termRow('0708节', '(07、08小节)', [
    empty(), empty(),
    dataCell([{ name: '计算机网络', teacher: '郑一', time: '1-12周[7-8节]', place: '实验楼-302', code: '0000009' }]),
    empty(), empty(), empty(),
  ]),
  termRow('0910节', '(09、10小节)', [
    empty(), empty(),
    dataCell([
      { name: '形势与政策', teacher: '冯二', time: '2-11周[9-11节]', place: '6号楼E座(6E-207)', code: '0000010' },
      { name: '形势与政策', teacher: '冯二', time: '12周[9-10节]', place: '6号楼E座(6E-207)', code: '0000010' },
    ]),
    empty(),
    dataCell([{ name: '心理健康', teacher: '陈三', time: '1-16周[9节]', place: '教一-105', code: '0000011' }]),
    empty(), empty(),
  ]),
  termRow('11节', '(11小节)', [
    empty(), empty(), empty(), empty(), empty(), empty(),
    dataCell([{ name: '晚课示例', teacher: '褚四', time: '1-4周[11节]', place: '7号楼(7B-111)', code: '0000012' }]),
  ]),
  `<tr class="qz-weeklyTable-tr">${timeCell('备注')}<td class="qz-weeklyTable-td qz-weeklyTable-detailtext" colspan="7">教材费另行通知</td></tr>`,
];

function calendarPage({ term = '2026-2027-1', firstWeek, totalWeeks = 20 }) {
  const rows = [];
  for (let week = 1; week <= totalWeeks; week++) {
    if (week === 1) {
      rows.push(`<tr><td>第1周</td>${firstWeek.map(text => `<td class="qz-weeklyTable-normalDay">${text}</td>`).join('')}</tr>`);
    } else {
      rows.push(`<tr><td>第${week}周</td>${WEEKDAYS.map(() => '<td class="qz-weeklyTable-normalDay">01</td>').join('')}</tr>`);
    }
  }
  return `<html><head><title>教学周历查看</title></head><body><input type="hidden" id="xnxq" name="xnxq" value="${term}">` +
    `<table class="qz-weeklyTable" id="dataTable" border="1"><thead><tr><th>周次</th>${WEEKDAYS.map(day => `<th>${day}</th>`).join('')}</tr></thead>` +
    `<tbody>${rows.join('')}</tbody></table></body></html>`;
}

const autumnCalendar = calendarPage({ term: '2026-2027-1', firstWeek: ['31', '01', '02', '03', '04', '09月05日', '09月06日'] });
const springCalendar = calendarPage({ term: '2025-2026-2', firstWeek: ['09', '10', '11', '12', '13', '03月14日', '03月15日'] });

/* ---------- 运行夹具 ---------- */

async function run({ firstHtml, otherHtml, calendarHtml = autumnCalendar, answers = [], origin = ORIGIN } = {}) {
  const saved = { sheets: [], calls: [], courses: null, slots: null, config: null, toasts: [], done: false };
  const bridge = {
    showPrompt: async () => { throw new Error('不应要求手输学期'); },
    showAlert: async () => { throw new Error('不应弹确认框'); },
    showSingleSelection: async (title, items, selected) => {
      saved.sheets.push({ title, items: JSON.parse(items), selected });
      return answers.length ? answers.shift() : selected;
    },
    savePresetTimeSlots: async value => { saved.slots = JSON.parse(value); },
    saveCourseConfig: async value => { saved.config = JSON.parse(value); },
    saveImportedCourses: async value => { saved.courses = JSON.parse(value); },
  };
  const window = {
    shiguangBridgePromise: bridge,
    shiguangBridge: {
      showToast: message => saved.toasts.push(message),
      notifyTaskCompletion: () => { saved.done = true; },
    },
  };
  const location = { origin, href: origin + '/framework/xsMainV.htmlx' };
  const response = (html, status = 200, url = ORIGIN + '/xskb/xskb_list.do?viweType=0') => ({
    status, ok: status >= 200 && status < 300, url, text: async () => html,
  });
  const fetch = async (url, init = {}) => {
    const method = (init.method || 'GET').toUpperCase();
    saved.calls.push({ method, url });
    if (url.includes('/xskb/xskb_list.do')) {
      if (/[?&]xnxq01id=/.test(url)) return typeof otherHtml === 'function' ? otherHtml(url) : response(otherHtml ?? firstHtml, 200, ORIGIN + url);
      return typeof firstHtml === 'function' ? firstHtml() : response(firstHtml);
    }
    if (url.includes('/jxzl/jxzl_query')) {
      if (calendarHtml === null) return response('', 404);
      const html = typeof calendarHtml === 'function' ? calendarHtml(url) : calendarHtml;
      return response(html, 200, ORIGIN + url);
    }
    throw new Error('unexpected fetch ' + url);
  };
  try {
    await adapter(window, null, location, fetch, MiniDOMParser, {});
  } catch (error) {
    error.saved = saved;
    throw error;
  }
  return saved;
}

const named = (saved, name) => saved.courses.filter(course => course.name === name);

/* ---------- 测试 ---------- */

test('真实结构：qz-weeklyTable、一格多课、合并单元格行列、课程字段与校历', async () => {
  const firstHtml = timetablePage({ tableHtml: weeklyTable(mainRows) });
  const saved = await run({ firstHtml });
  assert.equal(saved.done, true);
  assert.equal(saved.sheets.length, 1);
  assert.equal(saved.sheets[0].title, '选择学期');
  // 当前学期置顶；较旧学期保持原顺序在前，未来学期排到最后。
  assert.deepEqual(saved.sheets[0].items, ['2026-2027-1', '2025-2026-2', '2024-2025-2', '2027-2028-1']);
  assert.equal(saved.sheets[0].selected, 0);

  assert.equal(saved.courses.length, 13);
  assert.deepEqual(saved.config.skippedCourses, []);
  assert.equal(saved.config.skippedRows, 0);

  assert.deepEqual(named(saved, '高等数学'), [{
    name: '高等数学', teacher: '张三', position: '7号楼(7B-101)', day: 1, startSection: 1, endSection: 2,
    weeks: [...Array(16)].map((_, i) => i + 1), courseCode: '0000001',
  }]);
  assert.deepEqual(named(saved, '程序设计基础')[0], {
    name: '程序设计基础', teacher: '李四', position: '7号楼(7B-102)', day: 2, startSection: 1, endSection: 2,
    weeks: [...Array(12)].map((_, i) => i + 1), courseCode: '0000002',
  });
  const ai = named(saved, '人工智能导论')[0];
  assert.equal(ai.position, '');
  assert.equal(ai.day, 2);
  assert.deepEqual(ai.weeks, [13, 14, 15, 16]);
  assert.equal(ai.courseCode, '0000003');
  assert.deepEqual(named(saved, '线性代数')[0].weeks, [1, 3, 5, 7, 9]);
  assert.equal(named(saved, '线性代数')[0].day, 3);
  assert.equal(named(saved, '离散数学')[0].day, 4);
  assert.deepEqual(named(saved, '大学英语')[0], {
    name: '大学英语', teacher: '孙八', position: '教一-202', day: 6, startSection: 1, endSection: 2,
    weeks: [2, 4, 8, 10, 12, 14, 16, 18, 20], courseCode: '0000006',
  });
  assert.equal(named(saved, '数据结构')[0].day, 1);
  assert.equal(named(saved, '数据结构')[0].startSection, 3);
  assert.equal(named(saved, '数据结构')[0].endSection, 4);

  // 0506 节星期三的课 rowspan=2，格内时间写 [5-7节]，跨到 0708 节的第 7 节。
  assert.deepEqual(named(saved, 'Python数据分析'), [{
    name: 'Python数据分析', teacher: '吴十', position: '6号楼F座(6F-202)', day: 3, startSection: 5, endSection: 7,
    weeks: [...Array(16)].map((_, i) => i + 1), courseCode: '0000008',
  }]);
  // 0708 行少了被 rowspan 占住的星期三，第一个剩余格是星期四而不是星期三。
  assert.deepEqual(named(saved, '计算机网络'), [{
    name: '计算机网络', teacher: '郑一', position: '实验楼-302', day: 4, startSection: 7, endSection: 8,
    weeks: [...Array(12)].map((_, i) => i + 1), courseCode: '0000009',
  }]);

  // 同格两门同名课（节次、周次不同）保留两条；工具提示区不重复计数。
  const policy = named(saved, '形势与政策');
  assert.equal(policy.length, 2);
  const longPolicy = policy.find(course => course.endSection === 11);
  const shortPolicy = policy.find(course => course.endSection === 10);
  assert.equal(longPolicy.day, 3);
  assert.equal(longPolicy.startSection, 9);
  assert.deepEqual(longPolicy.weeks, [...Array(10)].map((_, i) => i + 2));
  assert.equal(shortPolicy.day, 3);
  assert.equal(shortPolicy.startSection, 9);
  assert.deepEqual(shortPolicy.weeks, [12]);
  assert.equal(named(saved, '线性代数').length, 1, '页面底部同名 tooltip 不应被当成课程');
  assert.deepEqual(named(saved, '心理健康')[0], {
    name: '心理健康', teacher: '陈三', position: '教一-105', day: 5, startSection: 9, endSection: 9,
    weeks: [...Array(16)].map((_, i) => i + 1), courseCode: '0000011',
  });
  assert.deepEqual(named(saved, '晚课示例')[0], {
    name: '晚课示例', teacher: '褚四', position: '7号楼(7B-111)', day: 7, startSection: 11, endSection: 11,
    weeks: [1, 2, 3, 4], courseCode: '0000012',
  });

  assert.deepEqual(saved.config, {
    sourceTerm: '2026-2027-1',
    semesterTotalWeeks: 20,
    firstDayOfWeek: 1,
    skippedRows: 0,
    skippedCourses: [],
    semesterStartDate: '2026-08-31',
  });
  assert.equal(saved.slots.length, 11);
  assert.deepEqual(saved.slots[0], { number: 1, startTime: '08:30', endTime: '09:15' });
  assert.deepEqual(saved.slots[10], { number: 11, startTime: '21:15', endTime: '22:00' });
  for (let i = 1; i < saved.slots.length; i++) assert.ok(saved.slots[i].startTime >= saved.slots[i - 1].endTime);

  assert.equal(saved.calls.length, 2);
  assert.equal(saved.calls[0].url, ORIGIN + '/xskb/xskb_list.do?viweType=0');
  assert.equal(saved.calls[1].url, ORIGIN + '/jxzl/jxzl_query?xnxq01id=2026-2027-1');
  assert.equal(saved.toasts[saved.toasts.length - 1], '已读取 13 门课程');
});

test('切换学期：带 xnxq01id 与 kbjcmsid 重新取课表，春季校历推算到 3 月 9 日', async () => {
  const springRows = [
    termRow('0102节', '(01、02小节)', [
      dataCell([{ name: '机器学习', teacher: '阮老师', time: '1-8周[1-2节]', place: '7号楼(7B-311)', code: '0410543' }]),
      empty(), empty(), empty(), empty(), empty(), empty(),
    ]),
  ];
  const firstHtml = timetablePage({ selected: '2026-2027-1', tableHtml: weeklyTable(mainRows) });
  const otherHtml = timetablePage({ selected: '2025-2026-2', tableHtml: weeklyTable(springRows) });
  const saved = await run({
    firstHtml,
    otherHtml,
    answers: [1],
    calendarHtml: url => url.includes('2025-2026-2') ? springCalendar : autumnCalendar,
  });
  assert.equal(saved.courses.length, 1);
  assert.equal(saved.courses[0].name, '机器学习');
  assert.equal(saved.courses[0].day, 1);
  assert.equal(saved.config.sourceTerm, '2025-2026-2');
  assert.equal(saved.config.semesterStartDate, '2026-03-09');
  assert.equal(saved.config.confirmSemesterStart, undefined);
  assert.equal(saved.config.semesterTotalWeeks, 20);
  assert.equal(saved.calls[0].url, ORIGIN + '/xskb/xskb_list.do?viweType=0');
  assert.equal(saved.calls[1].url, ORIGIN + '/xskb/xskb_list.do?viweType=0&xnxq01id=2025-2026-2&zc=&kbjcmsid=SCHEME-1');
  assert.equal(saved.calls[2].url, ORIGIN + '/jxzl/jxzl_query?xnxq01id=2025-2026-2');
});

test('校历不可用时由预览确认开学日期，总周数取 20 与课程最大周', async () => {
  const rows = [termRow('0102节', '(01、02小节)', [
    dataCell([{ name: '仅一门课', time: '1-22周[1-2节]', place: '教一-101' }]), empty(), empty(), empty(), empty(), empty(), empty(),
  ])];
  const saved = await run({ firstHtml: timetablePage({ tableHtml: weeklyTable(rows) }), calendarHtml: null });
  assert.equal(saved.config.semesterStartDate, undefined);
  assert.equal(saved.config.confirmSemesterStart, true);
  assert.equal(saved.config.semesterTotalWeeks, 22);
  assert.equal(saved.courses.length, 1);
});

test('周次与节次异常记入跳过提示；有效课程照常导入', async () => {
  const rows = [
    termRow('0102节', '(01、02小节)', [
      dataCell([{ name: '作息外课程', teacher: '甲', time: '1-4周[12节]', place: 'A101' }]),
      dataCell([{ name: '周次异常课程', teacher: '乙', time: '未排定[1-2节]', place: 'A102' }]),
      dataCell([{ name: '正常课程', teacher: '丙', time: '1-4周[1-2节]', place: 'A103' }]),
      dataCell([{ name: '无节次课程', teacher: '丁', time: '1-4周', place: 'A104' }]),
      empty(), empty(), empty(),
    ]),
    termRow('0304节', '(03、04小节)', [
      empty(), empty(), empty(), empty(), empty(), empty(), empty(),
    ]),
  ];
  const saved = await run({ firstHtml: timetablePage({ tableHtml: weeklyTable(rows) }) });
  assert.deepEqual(saved.courses.map(course => course.name).sort(), ['正常课程', '无节次课程'].sort());
  assert.equal(saved.config.skippedRows, 2);
  const text = saved.config.skippedCourses.join('\n');
  assert.match(text, /「作息外课程」节次「12节」超出 11 节作息/);
  assert.match(text, /「周次异常课程」周次「未排定」无法识别/);
  // 「1-4周」没有节次方括号时退回行首的 0102 节，仍应正常导入。
  const fallback = saved.courses.find(course => course.name === '无节次课程');
  assert.equal(fallback.day, 4);
  assert.equal(fallback.startSection, 1);
  assert.equal(fallback.endSection, 2);
  assert.deepEqual(fallback.weeks, [1, 2, 3, 4]);
});

test('取消选择学期立即结束，不保存任何草稿', async () => {
  const firstHtml = timetablePage({ tableHtml: weeklyTable(mainRows) });
  await assert.rejects(run({ firstHtml, answers: [null] }), /已取消采集/);
  const error = await run({ firstHtml, answers: [9] }).catch(e => e);
  assert.match(error.message, /已取消采集/);
  assert.equal(error.saved.courses, null);
});

test('匿名跳转脚本、HTTP 401 或 no-open 页都给出重新登录提示', async () => {
  const login = `<script languge='javascript'>window.location.href='https://auth.dgut.edu.cn/authserver/login?service=http%3A%2F%2Fjwx.dgut.edu.cn%2Fxskb%2Fxskb_list.do'</script>`;
  await assert.rejects(run({ firstHtml: login }), /重新登录后再采集/);
  await assert.rejects(run({ firstHtml: () => ({ status: 401, ok: false, url: '', text: async () => '' }) }), /重新登录后再采集/);
  await assert.rejects(run({ firstHtml: '<html><head><title>no-open</title></head><body>请重新登录</body></html>' }), /重新登录后再采集/);
});

test('没有学期列表、找不到课表或空课表时给出可读错误', async () => {
  await assert.rejects(run({ firstHtml: '<html><body>' + 'x'.repeat(5000) + '</body></html>' }), /没有学期列表/);
  // 有学期列表但没有 qz-weeklyTable。
  const noTable = '<html><body><select id="xnxq01id"><option value="2026-2027-1" selected>2026-2027-1</option></select>' + '<p>' + 'x'.repeat(5000) + '</p></body></html>';
  await assert.rejects(run({ firstHtml: noTable }), /没有找到个人课表表格/);
  // 有表但只有表头与空单元格。
  const emptyPage = timetablePage({ tableHtml: weeklyTable([
    termRow('0102节', '(01、02小节)', [empty(), empty(), empty(), empty(), empty(), empty(), empty()]),
  ]) });
  await assert.rejects(run({ firstHtml: emptyPage }), /所选学期没有课程/);
});

test('仅允许在 HTTPS 教务页采集，认证页和 HTTP 回跳页不能取课表', async () => {
  const entry = JSON.parse(fs.readFileSync(path.join(__dirname, '../assets/schools.json'), 'utf8'))
    .find(row => row.id === 'dgut/undergraduate');
  assert.deepEqual(entry.captureOrigins, [ORIGIN]);
  for (const origin of ['https://auth.dgut.edu.cn', 'http://jwx.dgut.edu.cn']) {
    assert.ok(entry.origins.includes(origin));
    const error = await run({ firstHtml: '', origin }).catch(e => e);
    assert.match(error.message, /重新登录后再采集/);
    assert.deepEqual(error.saved.calls, []);
  }
});

test('切换学期后教务仍返回原学期，不把旧课表记到选中学期', async () => {
  const firstHtml = timetablePage({ tableHtml: weeklyTable(mainRows) });
  await assert.rejects(run({ firstHtml, otherHtml: firstHtml, answers: [1] }), error => {
    assert.match(error.message, /学期不一致/);
    assert.equal(error.saved.courses, null);
    return true;
  });
});

test('校历用实际周数，学期不匹配时退回手动确认', async () => {
  const firstHtml = timetablePage({ tableHtml: weeklyTable([termRow('0102节', '', [
    dataCell([{ name: '短学期课', time: '1-8周[1-2节]' }]),
  ])]) });
  const calendarHtml = calendarPage({ totalWeeks: 18, firstWeek: ['31', '01', '02', '03', '04', '09月05日', '09月06日'] });
  const saved = await run({ firstHtml, calendarHtml });
  assert.equal(saved.config.semesterTotalWeeks, 18);
  const wrong = await run({ firstHtml, calendarHtml: springCalendar });
  assert.equal(wrong.config.semesterStartDate, undefined);
  assert.equal(wrong.config.confirmSemesterStart, true);
});

test('显式节次有误不能套用行首或补齐中间节次，多段排课分别解析', async () => {
  const firstHtml = timetablePage({ tableHtml: weeklyTable([termRow('0102节', '', [
    dataCell([{ name: '待排', time: '1-8周[待定]' }, { name: '倒序', time: '1-8周[4-3节]' }]),
    dataCell([{ name: '间隔', time: '1-8周[1,3节]' }]),
    dataCell([{ name: '多段', time: '1-3周[01-02节]，5周[3、4节]' }]),
  ])]) });
  const saved = await run({ firstHtml });
  assert.equal(saved.config.skippedRows, 3);
  assert.deepEqual(saved.courses.map(c => [c.name, c.weeks, c.startSection, c.endSection]), [
    ['多段', [1, 2, 3], 1, 2], ['多段', [5], 3, 4],
  ]);
});

test('7 号教学楼第 3、4 节用独立钟点，其他楼栋和全校作息不变', async () => {
  const firstHtml = timetablePage({ tableHtml: weeklyTable([termRow('0304节', '', [
    dataCell([{ name: '连堂', time: '1周[3-4节]', place: '7号楼(7B-101)' }]),
    dataCell([{ name: '单节', time: '2周[4节]', place: '7号教学楼' }]),
    dataCell([{ name: '常规', time: '3周[3-4节]', place: '17号楼' }]),
  ])]) });
  const saved = await run({ firstHtml });
  const [two, one, normal] = saved.courses;
  assert.deepEqual([two.isCustomTime, two.customStartTime, two.customEndTime], [true, '10:30', '12:05']);
  assert.deepEqual([one.isCustomTime, one.customStartTime, one.customEndTime], [true, '11:20', '12:05']);
  assert.equal(normal.isCustomTime, undefined);
  assert.equal(saved.slots[2].startTime, '10:25');
  assert.equal(saved.slots[3].endTime, '12:00');
});
