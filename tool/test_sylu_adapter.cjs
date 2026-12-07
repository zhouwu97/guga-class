// 沈理适配脚本的周次解析回归测试，不需要手机：node --test tool/test_sylu_adapter.cjs
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const test = require('node:test');

const source = fs.readFileSync(path.join(__dirname, '../assets/adapters/sylu.js'), 'utf8');
const AsyncFunction = (async () => {}).constructor;
const adapter = new AsyncFunction('window', 'document', 'location', 'fetch', 'captureTools', source);

// 用假的教务接口跑一遍脚本，返回导入的课程和跳过提示。
async function capture(zcd) {
  const saved = {};
  const bridge = {
    showPrompt: async () => '2026',
    showSingleSelection: async () => 0,
    savePresetTimeSlots: async () => {},
    saveCourseConfig: async value => { saved.config = JSON.parse(value); },
    saveImportedCourses: async value => { saved.courses = JSON.parse(value); },
  };
  const window = {
    shiguangBridgePromise: bridge,
    shiguangBridge: {showToast() {}, notifyTaskCompletion() {}},
  };
  const document = {querySelector: () => null};
  const location = {origin: 'https://jxw.sylu.edu.cn', pathname: '/xtgl/index_initMenu.html'};
  const fetch = async url => {
    const body = url.includes('Zccx') ? [] : {
      xqksrq: '2026-08-24',
      kbList: [{kcmc: '概率论与数理统计A', xqj: '3', jc: '1-2节', zcd}],
    };
    return {status: 200, ok: true, url, text: async () => JSON.stringify(body)};
  };
  const slots = Array.from({length: 12}, (_, i) => ({number: i + 1}));
  await adapter(window, document, location, fetch, {presetTimeSlots: slots});
  return {weeks: saved.courses[0]?.weeks ?? null, skipped: saved.config.skippedCourses};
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
