// 沈阳化工大学适配脚本回归测试：node --test tool/test_syuct_adapter.cjs
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const test = require('node:test');

const source = fs.readFileSync(path.join(__dirname, '../assets/adapters/syuct.js'), 'utf8');
const AsyncFunction = (async () => {}).constructor;
const adapter = new AsyncFunction('window', 'document', 'location', 'fetch', 'DOMParser', source);

function makeCell(innerHTML, { rowSpan = 1, colSpan = 1 } = {}) {
  return {
    innerHTML,
    textContent: innerHTML.replace(/<br\s*\/?>/gi, '\n').replace(/<[^>]+>/g, ''),
    rowSpan,
    colSpan,
  };
}

function makeTable(rows) {
  const trs = rows.map(cells => ({
    querySelectorAll: () => cells,
  }));
  return {
    textContent: rows.flat().map(c => c.textContent).join(' '),
    querySelectorAll: sel => (sel === 'tr' ? trs : []),
  };
}

function makeScheduleDoc({ table, years = ['2025-2026'], terms = ['1', '2'], year = '2025-2026', term = '2', url = 'https://jws.syuct.edu.cn/xskbcx.aspx?xh=20240001' }) {
  const yearSel = { value: year, options: years.map(v => ({ value: v })) };
  const termSel = { value: term, options: terms.map(v => ({ value: v })) };
  const hidden = {
    __VIEWSTATE: 'vs-token',
    __VIEWSTATEGENERATOR: 'gen-token',
  };
  return {
    URL: url,
    querySelector: sel => {
      if (sel.includes('Table1')) return table;
      if (sel.includes('xnd')) return yearSel;
      if (sel.includes('xqd')) return termSel;
      const m = sel.match(/input\[name="([^"]+)"\]/);
      if (m && m[1] in hidden) return { value: hidden[m[1]] };
      return null;
    },
    querySelectorAll: sel => (sel === 'table' && table ? [table] : []),
  };
}

function createBridge(answers = []) {
  const saved = { sheets: [], completed: false };
  const bridge = {
    showSingleSelection: async (title, items, selected) => {
      saved.sheets.push({ title, items: JSON.parse(items), selected });
      return answers.length ? answers.shift() : selected;
    },
    saveImportedCourses: async value => { saved.courses = JSON.parse(value); },
    saveCourseConfig: async value => { saved.config = JSON.parse(value); },
  };
  const window = {
    shiguangBridgePromise: bridge,
    shiguangBridge: { showToast() {}, notifyTaskCompletion() { saved.completed = true; } },
  };
  return { window, saved };
}

test('解析当前页经典正方课表：单双周、多门课同格与相邻节合并', async () => {
  const table = makeTable([
    [makeCell('时间'), makeCell('节次'), makeCell('星期一'), makeCell('星期二')],
    [
      makeCell('上午', { rowSpan: 2 }),
      makeCell('第1节'),
      makeCell(
        '化工原理<br>周一第1,2节{第1-16周}<br>张老师<br>校本部A101<br><br>' +
        '大学英语<br>周一第1,2节{第1-15周|单周}<br>李老师<br>外语楼202',
        { rowSpan: 2 },
      ),
      makeCell('高等数学<br>周二第1,2节{第2-16周|双周}<br>王老师<br>理学院301', { rowSpan: 2 }),
    ],
    [makeCell('第2节')],
  ]);
  const doc = makeScheduleDoc({ table });
  const { window, saved } = createBridge();
  await adapter(
    window,
    doc,
    { origin: 'https://jws.syuct.edu.cn', pathname: '/xskbcx.aspx', search: '?xh=20240001', href: doc.URL },
    async () => { throw Error('不应触发网络请求'); },
    class {},
  );

  assert.equal(saved.completed, true);
  assert.equal(saved.config.termName, '2025-2026 学年 第二学期');
  assert.equal(saved.courses.length, 3);
  // 同一时段的两门课按系统语言排序，中文和英文环境的顺序可能相反。
  const monday = saved.courses.slice(0, 2);
  assert.deepEqual(monday.find(course => course.name === '大学英语'), {
    name: '大学英语',
    teacher: '李老师',
    position: '外语楼202',
    day: 1,
    startSection: 1,
    endSection: 2,
    weeks: [1, 3, 5, 7, 9, 11, 13, 15],
  });
  assert.deepEqual(monday.find(course => course.name === '化工原理'), {
    name: '化工原理',
    teacher: '张老师',
    position: '校本部A101',
    day: 1,
    startSection: 1,
    endSection: 2,
    weeks: [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16],
  });
  assert.deepEqual(saved.courses[2], {
    name: '高等数学',
    teacher: '王老师',
    position: '理学院301',
    day: 2,
    startSection: 1,
    endSection: 2,
    weeks: [2, 4, 6, 8, 10, 12, 14, 16],
  });
});

test('在教务首页自动拉取 xskbcx.aspx 并支持切换学期', async () => {
  const term2Table = makeTable([
    [makeCell('时间'), makeCell('节次'), makeCell('星期三')],
    [makeCell('上午'), makeCell('第1节'), makeCell('物理化学<br>周三第1,2节{第1-8周}<br>赵老师<br>实验楼105')],
  ]);
  const term1Table = makeTable([
    [makeCell('时间'), makeCell('节次'), makeCell('星期四')],
    [makeCell('上午'), makeCell('第3节'), makeCell('无机化学<br>周四第3,4节{第1-12周}<br>钱老师<br>博学楼204')],
  ]);

  const requests = [];
  const homeDoc = {
    URL: 'https://jws.syuct.edu.cn/xs_main.aspx?xh=20240001',
    querySelector: () => null,
    querySelectorAll: sel => (sel.includes('xskbcx.aspx')
      ? [{ getAttribute: () => 'xskbcx.aspx?xh=20240001&gnmkdm=N121603' }]
      : []),
  };
  const { window, saved } = createBridge([0]); // 选第 0 项：2025-2026 第 1 学期
  await adapter(
    window,
    homeDoc,
    { origin: 'https://jws.syuct.edu.cn', pathname: '/xs_main.aspx', search: '?xh=20240001', href: homeDoc.URL },
    async (url, init) => {
      requests.push({ url, method: init?.method || 'GET', body: init?.body || '' });
      return { ok: true, status: 200, text: async () => (init?.method === 'POST' ? 'TERM1' : 'TERM2') };
    },
    class {
      parseFromString(html) {
        return makeScheduleDoc({
          table: html === 'TERM1' ? term1Table : term2Table,
          term: html === 'TERM1' ? '1' : '2',
        });
      }
    },
  );

  assert.equal(requests.length, 2);
  assert.equal(requests[0].url, 'https://jws.syuct.edu.cn/xskbcx.aspx?xh=20240001&gnmkdm=N121603');
  assert.equal(requests[1].method, 'POST');
  assert.match(requests[1].body, /__EVENTTARGET=xqd/);
  assert.match(requests[1].body, /__VIEWSTATE=vs-token/);
  assert.equal(saved.config.termName, '2025-2026 学年 第一学期');
  assert.equal(saved.courses[0].name, '无机化学');
  assert.equal(saved.courses[0].day, 4);
});

test('未登录停留在登录页时提示重新登录', async () => {
  const loginDoc = {
    querySelector: sel => (sel.includes('password') ? {} : null),
  };
  const { window } = createBridge();
  await assert.rejects(
    adapter(
      window,
      loginDoc,
      { origin: 'https://jws.syuct.edu.cn', pathname: '/', search: '', href: 'https://jws.syuct.edu.cn/' },
      async () => {},
      class {},
    ),
    /重新登录/,
  );
});
