// 咕嘎自有适配：东莞理工学院本科教务（强智新版，https://jwx.dgut.edu.cn）。
// 登录经 https://auth.dgut.edu.cn 中央认证；认证后教务地址可能是 http://jwx.dgut.edu.cn，由 302 跳回 https。
// 该部署没有 /jsxsd 前缀：课表 GET /xskb/xskb_list.do?viweType=0（#xnxq01id 学期下拉、#kbjcmsid 默认节次模式、
// table.qz-weeklyTable）；教学周历 GET /jxzl/jxzl_query?xnxq01id=…（table#dataTable，第 1 周日期与总周数）。
// 作息取教务部《上课时间表》（https://jwb.dgut.edu.cn/info/1161/28621.htm，2026 年 3 月起执行），共 11 节。

const origin = location.origin;
const bridge = window.shiguangBridgePromise;
const notice = window.shiguangBridge;
const loginRequired = '请在东莞理工学院教务系统重新登录后再采集';
const timetablePath = '/xskb/xskb_list.do';
const calendarPath = '/jxzl/jxzl_query';

// HTTP 仅用于中央认证回跳，等教务站点重定向回 HTTPS 后才能采集。
if (origin !== 'https://jwx.dgut.edu.cn') throw Error(loginRequired);

const slots = [
  {number: 1, startTime: '08:30', endTime: '09:15'},
  {number: 2, startTime: '09:25', endTime: '10:10'},
  {number: 3, startTime: '10:25', endTime: '11:10'},
  {number: 4, startTime: '11:15', endTime: '12:00'},
  {number: 5, startTime: '14:30', endTime: '15:15'},
  {number: 6, startTime: '15:25', endTime: '16:10'},
  {number: 7, startTime: '16:25', endTime: '17:10'},
  {number: 8, startTime: '17:20', endTime: '18:05'},
  {number: 9, startTime: '19:30', endTime: '20:15'},
  {number: 10, startTime: '20:25', endTime: '21:10'},
  {number: 11, startTime: '21:15', endTime: '22:00'},
];

// 只覆盖 7 号教学楼受影响的课次，保留全校节次和其他楼栋的默认作息。
function buildingTime(position, {start, end}) {
  if (!/(?:^|[^\d])(?:7|七)\s*号(?:教学)?楼/.test(position)) return {};
  const from = {3: '10:30', 4: '11:20'}[start];
  const to = {3: '11:15', 4: '12:05'}[end];
  if (!from && !to) return {};
  return {
    isCustomTime: true,
    customStartTime: from || slots[start - 1].startTime,
    customEndTime: to || slots[end - 1].endTime,
  };
}

function clean(value) {
  return String(value == null ? '' : value).replace(/\u00a0/g, ' ').replace(/\s+/g, ' ').trim();
}

function cellsOf(row) {
  const cells = [];
  for (const child of Array.from(row.children || [])) {
    const tag = String(child.tagName || '').toUpperCase();
    if (tag === 'TH' || tag === 'TD') cells.push(child);
  }
  return cells;
}

function isLoginText(raw) {
  return /auth\.dgut\.edu\.cn\/authserver\/login|authserver\/login\?service|input[^>]+type=["']?password/i.test(raw);
}

async function requestPage(path, init) {
  let response;
  try {
    response = await fetch(origin + path, {credentials: 'include', ...init});
  } catch (_) {
    throw Error('无法连接教务系统，请检查网络或登录状态后重试');
  }
  const raw = await response.text();
  if (response.status === 401 || response.status === 403 || /authserver\/login/.test(String(response.url || '')) || isLoginText(raw)) {
    throw Error(loginRequired);
  }
  if (!response.ok) throw Error('教务请求失败（HTTP ' + response.status + '），请稍后重试');
  return {doc: new DOMParser().parseFromString(raw, 'text/html'), raw};
}

function readSemesters(doc) {
  const select = doc.getElementById('xnxq01id') || doc.querySelector('select[name="xnxq01id"]');
  if (!select) return null;
  const items = [];
  let selected = 0;
  for (const option of Array.from(select.querySelectorAll('option'))) {
    const value = clean(option.getAttribute('value') || option.value);
    if (!value) continue;
    if (option.selected === true || option.hasAttribute('selected')) selected = items.length;
    items.push({value, label: clean(option.textContent) || value});
  }
  if (!items.length) return null;
  // 教务下拉从最远的未来排到过去；把当前学期放第一项并默认选中，之后依次是较早学期，最后才是未来学期。
  return {items: [items[selected], ...items.slice(selected + 1), ...items.slice(0, selected)], selected: 0};
}

function readTimeScheme(doc) {
  const field = doc.getElementById('kbjcmsid') || doc.querySelector('select[name="kbjcmsid"]');
  if (!field) return '';
  if (String(field.tagName || '').toUpperCase() === 'SELECT') {
    const options = Array.from(field.querySelectorAll('option'));
    const chosen = options.find(option => option.selected === true || option.hasAttribute('selected')) || options[0];
    return chosen ? clean(chosen.getAttribute('value') || chosen.value) : '';
  }
  return clean(field.getAttribute('value') || field.value || '');
}

// 周次写法：1-16周、2-6（双）周、1-16(周)、第17周、17周(补)、1-5周(单),8周、2-4,8-20双周、3-12(周)[01-02节]。
// 其余写法整段不认，由调用方记入 skipped 并在预览提示。
function weeksFor(expression) {
  const raw = clean(expression).replace(/\[[^\]]*\]/g, ' ').replace(/【[^】]*】/g, ' ');
  if (!raw) return [];
  const tokens = raw.split(/[,，、;；]/).map(token => token.trim()).filter(Boolean);
  if (!tokens.length) return [];
  let expressionParity = null;
  const parts = [];
  for (let index = 0; index < tokens.length; index++) {
    let part = tokens[index].replace(/（/g, '(').replace(/）/g, ')');
    let parity = null;
    for (const group of part.match(/\([^()]*\)/g) || []) {
      const inner = group.slice(1, -1).trim();
      if (!/^(?:单|双)(?:周)?$/.test(inner)) continue;
      if (parity && parity !== inner[0]) return [];
      parity = inner[0];
    }
    part = part.replace(/\([^()]*\)/g, ' ').trim();
    const tail = part.match(/(单|双)周?$/);
    if (tail) {
      if (parity && parity !== tail[1]) return [];
      part = part.slice(0, part.length - tail[0].length).trim();
      // 没有括号的单双周写在整段末尾（如「2-4,8-20双周」）时管整段；写在中间段时只管本段。
      if (index === tokens.length - 1) {
        if (expressionParity && expressionParity !== tail[1]) return [];
        expressionParity = tail[1];
      } else if (!parity) {
        parity = tail[1];
      }
    }
    part = part.replace(/\s+/g, '').replace(/周/g, '').replace(/^第/, '');
    const match = part.match(/^(\d{1,2})(?:[-~～—–至到](\d{1,2}))?$/);
    if (!match) return [];
    const start = Number(match[1]), end = Number(match[2] || match[1]);
    if (start < 1 || end < start || end > 60) return [];
    parts.push({start, end, parity});
  }
  const weeks = new Set();
  for (const part of parts) {
    const parity = part.parity || expressionParity;
    for (let week = part.start; week <= part.end; week++) {
      if (parity === '单' && week % 2 === 0) continue;
      if (parity === '双' && week % 2 === 1) continue;
      weeks.add(week);
    }
  }
  return [...weeks].sort((a, b) => a - b);
}

function weekdayNumber(text) {
  const match = String(text || '').match(/^星期\s*([一二三四五六日天])$/);
  return match ? ({'一': 1, '二': 2, '三': 3, '四': 4, '五': 5, '六': 6, '日': 7, '天': 7})[match[1]] : 0;
}

// 新版课表单元格：li.courselists-item 的标题 + 一行「老师:…;时间:…周[xx节];地点:…」。
function infoField(text, label) {
  const match = String(text || '').match(new RegExp(label + '\\s*[:：]\\s*([^;；]*)'));
  return match ? clean(match[1]) : '';
}

function sectionsFromBracket(text) {
  const value = clean(text).replace(/\s+/g, '').replace(/^第/, '').replace(/小?节$/, '');
  const range = value.match(/^(\d{1,2})(?:[-~～—–至到](\d{1,2}))?$/);
  if (range) {
    const start = Number(range[1]), end = Number(range[2] || range[1]);
    return start > 0 && end >= start ? {start, end} : null;
  }
  // 明列的节次只有连续时才可写作一个区间，避免在中间凭空增加课次。
  if (!/^\d{1,2}(?:[,，、]\d{1,2})+$/.test(value)) return null;
  const list = value.split(/[,，、]/).map(Number);
  if (!list[0] || list.some((n, i) => n !== list[0] + i)) return null;
  return {start: list[0], end: list[list.length - 1]};
}

// 行首节次兜底：「0102节」「11节」「0304节 (03、04小节)」。
function rowSectionRange(label) {
  const match = clean(label).match(/^(\d{2,4})节/);
  if (!match) return null;
  const token = match[1];
  const start = token.length === 4 ? Number(token.slice(0, 2)) : Number(token);
  const end = token.length === 4 ? Number(token.slice(2)) : Number(token);
  if (!Number.isInteger(start) || !Number.isInteger(end) || start < 1 || end < start) return null;
  return {start, end};
}

function parseTimetable(doc, slotCount) {
  const courses = [];
  const skipped = [];
  const skip = (name, reason) => skipped.push(`「${name}」${reason}，未导入，可在课表里手动补上`);
  const table = doc.querySelector('table.qz-weeklyTable');
  if (!table) return {courses, skipped, found: false};
  const rows = Array.from(table.querySelectorAll('tr'));
  const dayByColumn = {};
  let headerIndex = -1;
  for (let r = 0; r < rows.length; r++) {
    const cells = cellsOf(rows[r]);
    let headers = 0;
    for (let index = 0; index < cells.length; index++) {
      const day = weekdayNumber(clean(cells[index].textContent));
      if (day) {
        dayByColumn[index] = day;
        headers++;
      }
    }
    if (headers) {
      headerIndex = r;
      break;
    }
  }
  if (headerIndex < 0) return {courses, skipped, found: false};

  // 合并单元格（rowspan/colspan）占用的网格位置，后续行要跳过。
  const occupied = new Set();
  for (let r = headerIndex + 1; r < rows.length; r++) {
    const gridRow = r - headerIndex - 1;
    const cells = cellsOf(rows[r]);
    if (!cells.length) continue;
    const rowSections = rowSectionRange(clean(cells[0].textContent));
    let column = 1;
    for (let index = 1; index < cells.length; index++) {
      while (occupied.has(gridRow + ':' + column)) column++;
      const cell = cells[index];
      const rowspan = Math.min(rows.length - r, Math.max(1, parseInt(cell.getAttribute('rowspan'), 10) || 1));
      const colspan = Math.min(7, Math.max(1, parseInt(cell.getAttribute('colspan'), 10) || 1));
      for (let offset = 0; offset < colspan; offset++) {
        const day = dayByColumn[column + offset];
        if (!day) continue;
        for (const item of Array.from(cell.querySelectorAll('li.courselists-item'))) {
          const title = item.querySelector('.qz-hasCourse-title');
          const name = clean(title ? title.textContent : '');
          if (!name) continue;
          const abbr = item.querySelector('.qz-hasCourse-abbrinfo') || item.querySelector('.qz-hasCourse-detaillists');
          const info = clean(abbr ? abbr.textContent : '');
          const teacher = infoField(info, '老师');
          let position = infoField(info, '地点');
          if (/^[（(]\s*[）)]$/.test(position)) position = '';
          const codeNode = item.querySelector('[name="kchSpan"]');
          const codeMatch = clean(codeNode ? codeNode.textContent : '').match(/课程编号\s*[:：]\s*([0-9A-Za-z_-]+)/);
          const courseCode = codeMatch ? codeMatch[1] : '';
          const timeRaw = infoField(info, '时间');
          // 一个条目里可能有多个「周次[节次]」时间段；没有方括号时退回行首节次。
          const ranges = [];
          const pattern = /([^\[\]]+?)\s*\[([^\[\]]*)\]/g;
          let found;
          while ((found = pattern.exec(timeRaw)) !== null) ranges.push({weeksText: found[1], sectionsText: found[2]});
          if (!ranges.length) ranges.push({weeksText: timeRaw});
          for (const range of ranges) {
            const weeks = weeksFor(range.weeksText);
            const sections = range.sectionsText === undefined ? rowSections : sectionsFromBracket(range.sectionsText);
            if (!weeks.length) {
              skip(name, `周次「${clean(range.weeksText) || '空'}」无法识别`);
              continue;
            }
            if (!sections) {
              skip(name, '节次无法识别');
              continue;
            }
            if (sections.start < 1 || sections.end > slotCount) {
              skip(name, `节次「${clean(range.sectionsText || timeRaw || '空')}」超出 ${slotCount} 节作息`);
              continue;
            }
            courses.push({
              name, teacher, position, day,
              startSection: sections.start, endSection: sections.end, weeks,
              ...buildingTime(position, sections),
              ...(courseCode ? {courseCode} : {}),
            });
          }
        }
      }
      for (let dr = 0; dr < rowspan; dr++) {
        for (let dc = 0; dc < colspan; dc++) occupied.add((gridRow + dr) + ':' + (column + dc));
      }
      column += colspan;
    }
  }
  const seen = new Set();
  const unique = [];
  for (const course of courses) {
    const key = [course.name, course.teacher, course.position, course.day, course.startSection, course.endSection, course.weeks.join(','), course.courseCode || ''].join('|');
    if (seen.has(key)) continue;
    seen.add(key);
    unique.push(course);
  }
  unique.sort((a, b) => a.day - b.day || a.startSection - b.startSection || a.endSection - b.endSection || a.name.localeCompare(b.name));
  return {courses: unique, skipped, found: true};
}

function isoDate(date) {
  return date.getUTCFullYear() + '-' + String(date.getUTCMonth() + 1).padStart(2, '0') + '-' + String(date.getUTCDate()).padStart(2, '0');
}

// 教学周历 table#dataTable：第 1 周所在行的星期一格只写日号，周末格写「MM月DD日」；年份由学年学期推出。
// 第一学期在起始年的秋季，第二学期在结束年的春季。
function parseCalendar(doc, semesterValue) {
  const termField = doc.getElementById('xnxq') || doc.querySelector('input[name="xnxq"]');
  if (termField && termField.value && clean(termField.value) !== semesterValue) return null;
  const table = doc.getElementById('dataTable') || doc.querySelector('table.qz-weeklyTable');
  if (!table) return null;
  const rows = Array.from(table.querySelectorAll('tr'));
  let mondayColumn = -1;
  for (const row of rows) {
    const cells = cellsOf(row);
    for (let index = 0; index < cells.length; index++) {
      if (weekdayNumber(clean(cells[index].textContent)) === 1) {
        mondayColumn = index;
        break;
      }
    }
    if (mondayColumn >= 0) break;
  }
  if (mondayColumn < 0) return null;
  const term = String(semesterValue || '').match(/^(\d{4})-(\d{4})-([12])$/);
  const fallbackYear = term ? Number(term[3] === '1' ? term[1] : term[2]) : 0;
  let totalWeeks = 0, startDate = null;
  for (const row of rows) {
    const cells = cellsOf(row);
    if (!cells.length) continue;
    const weekMatch = clean(cells[0].textContent).match(/^第\s*(\d{1,2})\s*周$/);
    if (!weekMatch) continue;
    const week = Number(weekMatch[1]);
    if (week > totalWeeks) totalWeeks = week;
    if (week !== 1 || startDate) continue;
    // 带四位年份的日期格最可靠。
    for (const cell of cells) {
      const full = clean(cell.textContent).match(/(\d{4})\s*[年\/\-.]\s*(\d{1,2})\s*[月\/\-.]\s*(\d{1,2})/);
      if (!full) continue;
      const date = new Date(Date.UTC(Number(full[1]), Number(full[2]) - 1, Number(full[3])));
      if (date.getUTCDay() === 1 && date.getUTCDate() === Number(full[3])) {
        startDate = isoDate(date);
        break;
      }
    }
    if (startDate || !fallbackYear) continue;
    const mondayText = clean(cells[mondayColumn] ? cells[mondayColumn].textContent : '');
    let month = null, anchorDay = null;
    for (const cell of cells) {
      const match = clean(cell.textContent).match(/(\d{1,2})月(\d{1,2})日/);
      if (match) {
        month = Number(match[1]);
        anchorDay = Number(match[2]);
        break;
      }
    }
    const direct = mondayText.match(/(\d{1,2})月(\d{1,2})日/);
    let mondayDay = null;
    if (direct) {
      month = Number(direct[1]);
      mondayDay = Number(direct[2]);
      anchorDay = mondayDay;
    } else {
      const dayMatch = mondayText.match(/\d{1,2}/);
      if (dayMatch) mondayDay = Number(dayMatch[0]);
    }
    if (month == null || mondayDay == null || anchorDay == null) continue;
    let candidateMonth = month;
    if (!direct && mondayDay > anchorDay) candidateMonth = month - 1;
    let year = fallbackYear;
    if (candidateMonth < 1) {
      candidateMonth += 12;
      year -= 1;
    }
    const date = new Date(Date.UTC(year, candidateMonth - 1, mondayDay));
    if (date.getUTCFullYear() === year && date.getUTCMonth() === candidateMonth - 1 && date.getUTCDate() === mondayDay && date.getUTCDay() === 1) {
      startDate = isoDate(date);
    }
  }
  return startDate || totalWeeks ? {startDate, totalWeeks: totalWeeks || null} : null;
}

async function readCalendar(value) {
  try {
    const page = await requestPage(calendarPath + '?xnxq01id=' + encodeURIComponent(value), {method: 'GET'});
    return parseCalendar(page.doc, value);
  } catch (_) {
    return null;
  }
}

notice.showToast('正在读取东莞理工学院教务课表…');
const first = await requestPage(timetablePath + '?viweType=0', {method: 'GET'});
const semesters = readSemesters(first.doc);
if (!semesters) {
  if (first.raw.length < 4000 || /no-open|重新登录|登录超时|未登录|authserver/i.test(first.raw)) throw Error(loginRequired);
  throw Error('教务页面没有学期列表，请确认已登录并打开「个人课表信息」后重试');
}

const picked = await bridge.showSingleSelection('选择学期', JSON.stringify(semesters.items.map(item => item.label)), semesters.selected);
if (picked == null || !(picked >= 0 && picked < semesters.items.length)) throw Error('已取消采集');
const chosen = semesters.items[picked];
let tableDoc = first.doc;
if (picked !== semesters.selected) {
  notice.showToast('正在读取「' + chosen.label + '」课表…');
  const scheme = readTimeScheme(first.doc);
  const query = 'viweType=0&xnxq01id=' + encodeURIComponent(chosen.value) + '&zc=' + (scheme ? '&kbjcmsid=' + encodeURIComponent(scheme) : '');
  const page = await requestPage(timetablePath + '?' + query, {method: 'GET'});
  if (!page.doc.querySelector('table.qz-weeklyTable')) throw Error('没有读到所选学期的课表，请确认该学期已开放后重试');
  const returned = readSemesters(page.doc);
  if (returned && returned.items[returned.selected].value !== chosen.value) {
    throw Error('教务返回的课表与所选学期不一致，请在教务页面切换学期后重试');
  }
  tableDoc = page.doc;
}

const parsed = parseTimetable(tableDoc, slots.length);
if (!parsed.found) throw Error('没有找到个人课表表格，请确认已登录并打开「个人课表信息」后重试');
if (!parsed.courses.length && !parsed.skipped.length) throw Error('所选学期没有课程，请确认学期后再试');

const calendar = await readCalendar(chosen.value);
let totalWeeks = calendar?.totalWeeks || 20;
for (const course of parsed.courses) for (const week of course.weeks) if (week > totalWeeks) totalWeeks = week;

const config = {
  sourceTerm: chosen.label,
  semesterTotalWeeks: totalWeeks,
  firstDayOfWeek: 1,
  skippedRows: parsed.skipped.length,
  skippedCourses: parsed.skipped,
};
if (calendar && calendar.startDate) config.semesterStartDate = calendar.startDate;
else config.confirmSemesterStart = true;

await bridge.saveCourseConfig(JSON.stringify(config));
await bridge.savePresetTimeSlots(JSON.stringify(slots));
await bridge.saveImportedCourses(JSON.stringify(parsed.courses));
notice.showToast('已读取 ' + parsed.courses.length + ' 门课程');
notice.notifyTaskCompletion();
