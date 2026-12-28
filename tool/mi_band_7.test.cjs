// Run the real Zepp entry point with a fixed set of native widgets and a controllable clock.
const assert = require('node:assert/strict')
const fs = require('node:fs')
const path = require('node:path')
const vm = require('node:vm')
const test = require('node:test')
const read = name => fs.readFileSync(path.join(__dirname, '../assets/mi_band_7', name), 'utf8')
const base = Date.UTC(2026, 11, 31) / 60000
const labels = [
  ['概率论', '教一-305', false, 0xec407a],
  ['英语', '外语楼', true, 0xff9800, 'A12'],
  ['物理', 'B201', false, 0x00c853],
  ['高等数学', 'C102', false, 0x448aff]
]
const courses = [[0, 480, 580, 2], [0, 890, 990, 0], [0, 1170, 1270, 1]]

function device(events = courses, gestures = true, compact = false, reenter = false) {
  const enc = (n, w) => n.toString(36).padStart(w, '0')
  const rows = events.map(([day, from, to, id]) =>
    enc(base + day * 1440 + from, 6) + enc(to - from, 3) + enc(id, 2)
  ).sort().join('')
  const app = { current: {} }
  let tick, swipe, writes = 0, reads = 0
  const widgets = []
  let updates = 0
  const clock = {
    event: { MINUTEEND: 1 },
    addEventListener(event, fn) {
      assert.equal(event, 1)
      assert.equal(tick, undefined)
      tick = fn
    },
    removeEventListener(event, fn) {
      assert.equal(event, 1)
      assert.equal(fn, tick)
      tick = undefined
    }
  }
  const hmApp = {
    gesture: { UP: 1, DOWN: 2, LEFT: 3, RIGHT: 4 },
    registerGestureEvent(fn) {
      assert.equal(swipe, undefined)
      swipe = fn
    },
    unregisterGestureEvent() {
      assert.ok(swipe)
      swipe = undefined
    }
  }
  // Only the four widget types used by the band are available. Gesture tests
  // must fail if a click handler, timer, native group or delete is reintroduced.
  const hmUI = {
    widget: { TEXT: 1, FILL_RECT: 3, ARC: 4, IMG: 5 },
    prop: { TEXT: 1, MORE: 2, VISIBLE: 3 }, align: {}, text_style: {},
    createWidget(type, p) {
      function valid(params) {
        assert.ok(params.w > 0 && params.h > 0 && params.x >= 0 && params.y >= 0 &&
          params.x + params.w <= (compact ? 194 : 192) &&
          params.y + params.h <= (compact ? 368 : 480), JSON.stringify(params))
        assert.equal(params.click_func, undefined)
        if (type === 1) assert.equal(typeof params.text, 'string')
        else if (type === 5) assert.match(params.src, /^pet-(listen|wait|work|done)\.png$/)
        else {
          assert.ok(Number.isInteger(params.color))
          if (type === 4) assert.ok(params.end_angle > params.start_angle)
          else {
            assert.equal(type, 3)
            assert.ok(params.radius >= 0 && params.radius * 2 <= Math.min(params.h, params.w))
          }
        }
      }
      valid(p)
      widgets.push(p)
      return {
        setProperty(prop, value) {
          assert.ok(widgets.includes(p), 'stale write after exit')
          if (reenter && swipe) { swipe(1); tick() }
          updates++
          if (prop === 1) {
            assert.equal(type, 1)
            assert.equal(typeof value, 'string')
            assert.notEqual(value, p.text)
            writes++
            p.text = value
          } else if (prop === 2) {
            valid(value)
            Object.assign(p, value)
          } else {
            assert.equal(prop, 3)
            assert.equal(typeof value, 'boolean')
            p.hidden = !value
          }
        }
      }
    }
  }
  const context = vm.createContext({
    __$$hmAppManager$$__: { currentApp: app },
    DeviceRuntimeCore: { App: x => x, Page: x => x },
    hmSensor: { id: { TIME: 1 }, createSensor: () => clock },
    parseInt(s, radix) { reads++; return parseInt(s, radix) },
    hmUI, hmApp: gestures ? hmApp : undefined
  })
  vm.runInContext(read('app.js'), context)
  vm.runInContext(read('index.js').replace('/* GUGA_AGENDA */', () => read('agenda.js')).replace('/* GUGA_AMAZFIT */false', String(compact)).replace('/* GUGA_DATA */null',
    () => JSON.stringify([rows, labels, events.flatMap((e, i) => labels[e[3]][2] ? [i] : []),[base/1440-3,20]])), context)
  const page = app.current.module
  return {
    at(hm, day = 0) {
      clock.utc = Date.parse('2026-12-31T' + hm + '+08:00') + day * 86400000
      if (tick) tick()
      else page.build()
    },
    up() { assert.equal(swipe(1), true) },
    down() { assert.equal(swipe(2), true) },
    has(...items) { return items.every(s => widgets.some(p => p.text === s)) },
    widgets, page, updates: () => updates, writes: () => writes, reads: () => reads,
    callbacks: () => ({ tick, swipe }),
    close() {
      page.onDestroy()
      widgets.length = 0 // Firmware owns and releases native widgets on page exit.
      assert.equal(tick, undefined)
      assert.equal(swipe, undefined)
    }
  }
}

test('Amazfit Band 7 在 194 × 368 内绘制倒计时、进度和两页课程', () => {
  const d = device(courses, true, true)
  d.at('15:40')
  const check = () => {
    for (const w of d.widgets) {
      assert.ok(w.x >= 0 && w.x + w.w <= 194)
      assert.ok(w.y >= 0 && w.y + w.h <= 368)
    }
  }
  assert.ok(d.has('概率论', '50'))
  check()
  d.up()
  check()
  d.up()
  check()
  assert.ok(d.has('英语'))
  d.down()
  d.down()
  for (let i = 0; i < 60; i++) {
    d.at('15:' + String(i).padStart(2, '0'))
    check()
  }
  d.close()
})

test('课前、课中和考试只按分钟刷新，最后一分钟不创建秒表', () => {
  const d = device()
  d.at('14:49')
  assert.ok(d.has('概率论', '教一-305', '分钟上课', '1'))
  const writes = d.writes()
  d.at('14:49:59')
  assert.equal(d.writes(), writes)
  d.at('14:50')
  assert.ok(d.has('分钟下课', '100', '14:50–16:30'))
  d.at('15:54')
  assert.ok(d.has('36'))
  const last = d.writes()
  d.at('15:55')
  assert.equal(d.writes() - last, 2)
  d.at('16:30')
  assert.ok(d.has('英语', '分钟开考', '180'))
  d.at('19:30')
  assert.ok(d.has('分钟交卷', '100'))
  d.at('21:10')
  assert.ok(d.has('今天上完啦', '暂无后续安排'))
  assert.ok(!d.has('英语'))
  d.close()
})

test('上滑每页两节，下滑回到最新倒计时，左右手势交给系统', () => {
  const d = device()
  d.at('14:49')
  d.down()
  assert.ok(d.has('1/1 周五', '第1周', '这天没有课'))
  d.up()
  assert.ok(d.has('分钟上课'))
  d.up()
  assert.ok(d.has('今天', '还有 1 节', '概率论', '上滑看考试'))
  const writes = d.writes()
  d.at('14:50')
  assert.equal(d.writes(), writes)
  d.up()
  assert.ok(d.has('考试 1/1', '英语', '19:30–21:10', '座位 A12'))
  assert.ok(!d.has('概率论') && !d.has('物理') && !d.has('分钟'))
  const last = d.writes()
  d.up()
  assert.equal(d.callbacks().swipe(3), false)
  assert.equal(d.callbacks().swipe(4), false)
  assert.equal(d.writes(), last)
  d.down()
  assert.ok(d.has('今天','还有 1 节'))
  d.down()
  assert.ok(d.has('14:50', '分钟下课', '100'))
  d.close()
})

test('高频滑动复用同一批控件，不注册点击、不创建定时器或控件组', () => {
  const d = device()
  d.at('15:54')
  assert.equal(d.widgets.length, 27)
  const initial = d.widgets.slice()
  for (let i = 0; i < 2500; i++) {
    d.up()
    d.up()
    d.down()
    d.down()
  }
  assert.equal(d.widgets.length, 27)
  assert.ok(initial.every((w, i) => d.widgets[i] === w))
  assert.ok(d.has('分钟下课', '36'))
  d.close()
})

test('重入、退出和重复打开不叠加监听，旧分钟和滑动回调不会访问新页面', () => {
  const d = device()
  let old
  for (let i = 0; i < 500; i++) {
    d.at('15:54')
    d.page.build()
    assert.equal(d.widgets.length, 27)
    if (old) {
      old.tick()
      assert.equal(old.swipe(1), false)
    }
    assert.ok(d.has('36'))
    d.up()
    old = d.callbacks()
    d.close()
    d.close()
    old.tick()
    assert.equal(old.swipe(2), false)
  }
})

test('空课日、跨年、零点和重设时间均重算日期与课次', () => {
  const d = device([[1, 5, 60, 1], [1, 1390, 1440, 3], [5, 480, 580, 0]])
  d.at('19:20')
  assert.ok(d.has('明天 00:05', '英语', '4:45', '小时后'))
  d.up()
  assert.ok(d.has('考试 1/1', '英语', '1/1 周五', '00:05–01:00'))
  d.at('00:00', 1)
  assert.ok(d.has('分钟开考', '5'))
  d.up()
  assert.ok(d.has('23:10–24:00', '高等数学'))
  d.at('00:00', 2)
  assert.ok(d.has('1/5 08:00', '3', '天后'))
  d.at('23:59', 1)
  assert.ok(d.has('分钟下课', '1'))
  d.close()
})

test('同一时间的考试优先，结束后继续显示未结束的课', () => {
  const d = device([[0, 480, 590, 2], [0, 490, 540, 1]])
  d.at('08:00')
  assert.ok(d.has('物理'))
  d.at('08:10')
  assert.ok(d.has('英语', '分钟交卷'))
  d.at('09:00')
  assert.ok(d.has('物理', '50'))
  d.close()
})

test('手势接口不可用时仍可看倒计时，不显示无效的滑动提示', () => {
  const d = device(courses, false)
  d.at('15:54')
  assert.ok(d.has('36') && !d.has('上滑今天'))
  d.at('16:00')
  assert.ok(d.has('30'))
  d.close()
})

test('接近导出预算的课表可直接定位学期末一节', () => {
  const all = Array.from({ length: 1000 }, (_, i) => {
    const start = 480 + (i % 5) * 120
    return [Math.floor(i / 5), start, start + 100, i % 4]
  })
  const d = device(all)
  d.at('16:01', 199)
  assert.ok(d.has('高等数学', '99', '分钟下课'))
  d.up()
  assert.ok(d.has('今天', '还有 1 节', '高等数学'))
  d.close()
})

test('节电：分钟事件仅更新时钟、余量和进度，今日页不重绘，不重新解码记录', () => {
  const d = device()
  d.at('14:50')
  const beforeText = d.writes()
  const beforeUpdates = d.updates()
  const initial = d.reads()
  for (let i = 1; i <= 60; i++) {
    const m = 890 + i
    const stamp = Math.floor(m / 60) + ':' + String(m % 60).padStart(2, '0')
    d.at(stamp)
    d.at(stamp + ':59')
  }
  // At 100 → 99 the number grows and is written via MORE (size + text).
  assert.equal(d.writes() - beforeText, 119)
  // At most one stroke, the tip and the bar per minute, plus joint transitions.
  assert.ok(d.updates() - beforeUpdates <= 310)
  assert.equal(d.reads(), initial)
  assert.ok(d.has('15:50', '40'))
  d.up()
  const before = [d.updates(), d.reads()]
  for (let i = 1; i <= 60; i++) {
    const m = 950 + i
    d.at(Math.floor(m / 60) + ':' + String(m % 60).padStart(2, '0'))
  }
  // The final lesson ends at 16:30, triggering a single switch to exams.
  assert.ok(d.has('考试 1/1', '英语'))
  assert.ok(d.updates() > before[0])
  const after = [d.updates(), d.reads()]
  d.at('16:51')
  assert.deepEqual([d.updates(), d.reads()], after)
  d.down()
  assert.ok(d.has('16:51', '英语', '分钟开考', '159'))
  const stale = d.callbacks()
  d.close()
  const closed = [d.updates(), d.reads()]
  for (let i = 0; i < 60; i++) stale.tick()
  assert.deepEqual([d.updates(), d.reads()], closed)
})

test('跨越 48 小时显示边界和同日校时，缓存失效后重新计算', () => {
  const d = device([[2, 480, 580, 2]])
  d.at('08:00')
  assert.ok(d.has('2', '天后'))
  d.at('08:01')
  assert.ok(d.has('47:59', '小时后'))
  d.at('08:15', 2)
  assert.ok(d.has('分钟下课', '85'))
  d.at('07:59', 2)
  assert.ok(d.has('分钟上课', '1'))
  d.close()
})

test('课前 15 分钟起算，上课重置，切换小咕嘎状态与手表同色的进度环', () => {
  const d = device()
  const tip = () => {
    const p = d.widgets.find(w => w.w === 8 && w.h === 8)
    return [p.x + 4, p.y + 4, p.color]
  }
  const bar = () => d.widgets.find(w => w.x === 28 && w.y === 336 && w.color === 0x231a20)
  const pet = () => d.widgets.find(w => w.src)
  const track = () => d.widgets.find(w => w.x === 28 && w.y === 336 && w.w === 136)
  d.at('14:30')
  assert.ok(d.has('下一节', '教一-305'))
  assert.equal(pet().src, 'pet-listen.png')
  assert.ok(!track().hidden)
  assert.deepEqual(tip(), [96, 7, 0x2c2831])
  d.at('14:35')
  assert.deepEqual(tip(), [96, 7, 0x2c2831])
  d.at('14:40')
  assert.equal(tip()[0], 185)
  assert.equal(bar().w, 45)
  d.at('14:50')
  assert.deepEqual(tip(), [96, 7, 0x2c2831])
  assert.ok(d.has('上课中') && !track().hidden)
  d.at('15:15')
  assert.deepEqual(tip(), [185, 240, 0xffffff])
  assert.equal(bar().w, 34)
  assert.equal(bar().h, 8)
  assert.equal(track().h, 8)
  d.at('15:40')
  assert.deepEqual(tip(), [96, 473, 0xffffff])
  assert.equal(bar().w, 68)
  d.at('15:54')
  assert.equal(bar().w, 87)
  assert.ok(d.has('36'))
  d.up()
  assert.ok(bar().hidden && !pet().hidden)
  assert.ok(d.widgets.some(w => w.x === 10 && w.color === 0xf59fbc))
  d.at('16:05')
  d.down()
  assert.equal(bar().w, 102)
  assert.deepEqual(tip(), [7, 240, 0xffffff])
  d.at('16:30')
  assert.ok(!track().hidden && bar().hidden)
  assert.equal(pet().src, 'pet-listen.png')
  assert.ok(d.has('待考试'))
  d.at('19:30')
  assert.ok(d.has('考试中'))
  d.close()
})

test('整圈按路径长度前进，在四个接缝连续，同一分钟不重绘', () => {
  const d = device([[0, 0, 1440, 0]])
  const joints = new Set()
  let previous
  for (let m = 0; m < 1440; m++) {
    const stamp = String(Math.floor(m / 60)).padStart(2, '0') + ':' + String(m % 60).padStart(2, '0')
    d.at(stamp)
    const point = d.widgets.find(w => w.w === 8 && w.h === 8)
    const x = point.x + 4, y = point.y + 4
    if (previous) assert.ok(Math.hypot(x - previous.x, y - previous.y) <= 1.5)
    if ((x === 7 || x === 185) && (y === 96 || y === 384)) joints.add(x + ',' + y)
    previous = { x, y }
    const updated = d.updates()
    d.at(stamp + ':59')
    assert.equal(d.updates(), updated)
  }
  assert.equal(joints.size, 4)
  d.close()
})

test('同一帧收到重复手势和分钟回调时，不重入原生绘制，不累计控件', () => {
  for (const compact of [false, true]) {
    const d = device(courses, true, compact, true)
    d.at('14:49')
    const count = d.widgets.length
    for (let i = 0; i < 500; i++) {
      d.up()
      assert.ok(d.has('今天', '还有 1 节'))
      d.down()
      assert.ok(d.has('分钟上课', '1'))
      assert.equal(d.widgets.length, count)
    }
    d.at('14:50')
    assert.ok(d.has('分钟下课', '100'))
    d.close()
  }
})

test('长假后的首节课保留三位天数', () => {
  const d = device([[123, 600, 690, 0]])
  d.at('13:00')
  assert.ok(d.has('123', '天后'))
  d.close()
})

test('考试日程接在今日列表后，末节下课自动切换，按场次结束时间更新', () => {
  for (const compact of [false, true]) {
    const d = device([[0,480,540,2],[0,600,660,1],[1,480,580,1],[3,810,910,1]], true, compact)
    d.at('08:59')
    d.up()
    assert.ok(d.has('今天','上滑看考试','还有 1 节'))
    d.up()
    assert.ok(d.has('考试 1/3','12/31 周四','10:00–11:00','座位 A12','今天','加油'))
    d.down()
    d.at('09:00')
    assert.ok(d.has('考试 1/3','12/31 周四','10:00–11:00'))
    d.up()
    assert.ok(d.has('考试 2/3','1/1 周五','08:00–09:40','明天','早点睡'))
    d.up()
    assert.ok(d.has('考试 3/3','1/3 周日','13:30–15:10','3','天后'))
    d.at('11:00')
    assert.ok(d.has('考试 1/2','1/1 周五','08:00–09:40'))
    assert.ok(!d.has('12/31 周四') && !d.has('10:00–11:00'))
    d.down()
    assert.ok(d.has('小时后','明天 08:00'))
    const number = d.widgets.find(w => w.text === '21:00')
    assert.equal(number.w,104)
    assert.equal(number.y,compact ? 79 : 103)
    assert.equal(d.widgets.length,27)
    d.close()
  }
})

test('剩余课堂、之后的课、周次和七日翻页，退回首页恢复进度条', () => {
  const d = device([[0,480,525,2],[0,530,620,3],[0,680,760,0],[1,480,540,0],[1,600,660,1],[1,700,800,3],[7,540,660,3]])
  d.at('08:30')
  assert.ok(d.has('08:50 高等数学', '物理','15','分钟下课'))
  d.up()
  assert.ok(d.has('今天 1/2','还有 3 节','物理','高等数学'))
  d.up()
  assert.ok(d.has('今天 2/2','概率论','上滑看考试'))
  d.at('08:45')
  assert.ok(d.has('今天','还有 2 节','高等数学','概率论'))
  assert.ok(!d.has('物理'))
  d.down()
  assert.ok(d.has('5','分钟上课'))
  d.down()
  assert.ok(d.has('1/1 周五','第1周 1/2','概率论','考 10:00–11:00'))
  d.down()
  assert.ok(d.has('第1周 2/2','高等数学'))
  for (let n=2; n<=7; n++) d.down()
  assert.ok(d.has('1/7 周四','第2周','高等数学'))
  d.down()
  assert.ok(d.has('1/7 周四'))
  for (let n=0; n<8; n++) d.up()
  assert.ok(d.has('分钟上课','5','C102') && !d.has('第2周'))
  assert.equal(d.widgets.length,27)
  d.close()
})
