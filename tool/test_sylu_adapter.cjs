// 沈理适配脚本的周次解析回归测试，不需要手机：node --test tool/test_sylu_adapter.cjs
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const test = require('node:test');

const source = fs.readFileSync(path.join(__dirname, '../assets/adapters/sylu.js'), 'utf8');
const AsyncFunction = (async () => {}).constructor;
const adapter = new AsyncFunction('window', 'document', 'location', 'fetch', 'captureTools', source);

// 用假的教务接口跑一遍脚本，返回导入的课程、跳过提示、弹出的选项和请求的学年学期。
// answers 依次回答每个选择框；today 固定「今天」；page 是教务页面上已选的 [学年, 学期]。
async function capture(zcd, {answers = [], today, page} = {}) {
  const saved = {sheets: [], terms: []};
  const bridge = {
    showPrompt: async () => { throw Error('不应再让用户输入学年'); },
    showSingleSelection: async (title, items, selected) => {
      saved.sheets.push({title, items: JSON.parse(items), selected});
      return answers.length ? answers.shift() : 0;
    },
    savePresetTimeSlots: async () => {},
    saveCourseConfig: async value => { saved.config = JSON.parse(value); },
    saveImportedCourses: async value => { saved.courses = JSON.parse(value); },
  };
  const window = {
    shiguangBridgePromise: bridge,
    shiguangBridge: {showToast() {}, notifyTaskCompletion() {}},
  };
  const document = {querySelector: selector => page && selector.includes('xnm') ? {value: page[0]}
    : page && selector.includes('xqm') ? {value: page[1]} : null};
  const location = {origin: 'https://jxw.sylu.edu.cn', pathname: '/xtgl/index_initMenu.html'};
  const fetch = async (url, options) => {
    saved.terms.push(`${options.body.get('xnm')}-${options.body.get('xqm')}`);
    const body = url.includes('Zccx') ? [] : {
      xqksrq: '2026-08-24',
      kbList: [{kcmc: '概率论与数理统计A', xqj: '3', jc: '1-2节', zcd}],
    };
    return {status: 200, ok: true, url, text: async () => JSON.stringify(body)};
  };
  const slots = Array.from({length: 12}, (_, i) => ({number: i + 1}));
  const RealDate = global.Date;
  if (today) {
    global.Date = class extends RealDate {
      constructor(...args) { super(...(args.length ? args : [today])); }
    };
  }
  try {
    await adapter(window, document, location, fetch, {presetTimeSlots: slots});
  } finally {
    global.Date = RealDate;
  }
  return {
    weeks: saved.courses[0]?.weeks ?? null,
    skipped: saved.config.skippedCourses,
    sheets: saved.sheets,
    term: saved.terms[0],
  };
}

const recognized = {
  '1-16周': [...Array(16)].map((_, i) => i + 1),
  '17周': [17],
  '第17周': [17],
  '第 17 周': [17],
  '17周(补)': [17],
  '第17周（考试）': [17],
  '1-8周,第17周': [1, 2, 3, 4, 5, 6, 7, 8, 17],
  '1-5周(单),8周': [1, 3, 5, 8],
  '1-16周(单)': [1, 3, 5, 7, 9, 11, 13, 15],
  '2-6（双）周': [2, 4, 6],
  '2-6双周': [2, 4, 6],
  '第1-7周(单)(补)': [1, 3, 5, 7],
};

for (const [zcd, weeks] of Object.entries(recognized)) {
  test(`识别周次「${zcd}」`, async () => {
    const result = await capture(zcd);
    assert.deepEqual(result.weeks, weeks);
    assert.deepEqual(result.skipped, []);
  });
}

for (const zcd of ['', '未排定', '(单)', '第周', '1-5周(单)(双)', '1-5单周(双)', '0周', '5-3周', '61周']) {
  test(`跳过无法识别的周次「${zcd}」并提示`, async () => {
    const result = await capture(zcd);
    assert.equal(result.weeks, null);
    assert.equal(result.skipped.length, 1);
    assert.match(result.skipped[0], /概率论与数理统计A.*周次.*无法识别/);
  });
}

test('学期从列表里选：按日期列出最近 5 个上下学期，默认本学期', async () => {
  const result = await capture('1-16周', {today: '2026-12-08T10:00:00', answers: [1]});
  assert.deepEqual(result.sheets[0].items, [
    '2026–2027 上学期（本学期）', '2025–2026 下学期', '2025–2026 上学期',
    '2024–2025 下学期', '2024–2025 上学期', '更早的学期 / 小学期…',
  ]);
  assert.equal(result.sheets[0].selected, 0);
  assert.equal(result.sheets.length, 1);
  assert.equal(result.term, '2025-12');
});

test('春季学期按下学期算，教务页面已选的学期默认选中', async () => {
  const result = await capture('1-16周', {today: '2027-03-01T10:00:00', page: ['2026', '3']});
  assert.equal(result.sheets[0].items[0], '2026–2027 下学期（本学期）');
  assert.equal(result.sheets[0].selected, 1);
  assert.equal(result.term, '2026-12');
});

test('教务已切到更新的学期时从它开始列', async () => {
  const result = await capture('1-16周', {today: '2027-07-20T10:00:00', page: ['2027', '3']});
  assert.equal(result.sheets[0].items[0], '2027–2028 上学期（本学期）');
  assert.equal(result.term, '2027-3');
});

test('更早的学期里有小学期和更早的上下学期', async () => {
  const result = await capture('1-16周', {today: '2026-12-08T10:00:00', answers: [5, 0]});
  assert.deepEqual(result.sheets[1].items.slice(0, 4), [
    '2026–2027 小学期', '2025–2026 小学期', '2024–2025 小学期', '2023–2024 下学期',
  ]);
  assert.equal(result.term, '2026-16');
  const older = await capture('1-16周', {today: '2026-12-08T10:00:00', answers: [5, 3]});
  assert.equal(older.term, '2023-12');
});

test('取消选择学期就停止采集', async () => {
  await assert.rejects(capture('1-16周', {answers: [null]}), /已取消采集/);
});
