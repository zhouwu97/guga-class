const test = require('node:test')
const assert = require('node:assert/strict')
const vm = require('node:vm')
const fs = require('node:fs')
const path = require('node:path')
const source = fs.readFileSync(path.join(__dirname, '../assets/vela/index.ux'), 'utf8')
const base = Date.UTC(2026, 11, 31) / 60000

function device(shape = [192,490,96], extra = []) {
  const labels = [['数学','A203',false,0x448aff],['英语','B112',true,0xff9800,'12号'],['物理','C101',false,0x00c853]]
  const enc = (n, i) => n.toString(36).padStart(i, '0')
  const events = [[480,100,0],[510,40,1],[920,60,2],[1440+480,90,0],...extra]
  const rows = events.map(
    ([from,len,id]) => enc(base+from,6)+enc(len,3)+enc(id,2)
  ).join('')
  const script = source.split('<script>')[1].split('</script>')[0]
    .replace('/* GUGA_AGENDA */',()=>fs.readFileSync(path.join(__dirname, '../assets/mi_band_7/agenda.js'),'utf8'))
    .replace('"GUGA_SCHEDULE_V1"',JSON.stringify(JSON.stringify([rows,labels,events.flatMap((e,i)=>labels[e[2]][2]?[i]:[]),[base/1440-3,20],shape])))
    .replace('export default', 'api =')
  let now, timer
  const ctx = vm.createContext({
    Date: class extends Date { static now() { return now } },
    setTimeout(fn, delay) {
      assert.ok(!timer)
      assert.ok(delay >= 20 && delay <= 60020)
      timer = fn
      return 1
    },
    clearTimeout() { timer = null }
  })
  vm.runInContext(script, ctx)
  const api = Object.assign(ctx.api,ctx.api.private)
  return {
    api, timer:()=>timer,
    at(m) {
      now=(base+m-480)*60000
      if (timer) timer()
      else api.onShow()
    }
  }
}

test('Vela 课前环、上课进度与重叠考试优先级',()=>{
  const d=device(), a=d.api
  d.at(475)
  assert.equal(a.number,'5')
  assert.equal(a.ne,100)
  assert.equal(a.east,100)
  assert.equal(a.se,100)
  assert.equal(a.sw,100)
  assert.ok(a.west > 0 && a.west < 100)
  d.at(480)
  assert.equal(a.percent,0)
  d.at(505)
  assert.equal(a.percent,25)
  assert.equal(a.ne,100)
  assert.equal(a.east,50)
  assert.equal(a.se,0)
  d.at(525)
  assert.equal(a.title,'英语')
  assert.equal(a.unit,'分钟交卷')
  d.at(550)
  assert.equal(a.title,'数学')
  assert.equal(a.percent,70)
  d.at(580)
  assert.equal(a.detail,'物理')
})

test('Vela 上下翻页、横滑交给系统、跨天回首页',()=>{
  const d=device(), a=d.api
  d.at(470)
  a.slide({direction:'left'})
  assert.equal(a.home,true)
  a.slide({direction:'up'})
  assert.equal(a.items.length,2)
  assert.equal(a.items[1].name,'物理')
  a.slide({direction:'up'})
  assert.equal(a.title,'英语')
  a.slide({direction:'down'})
  assert.equal(a.listTitle,'今天')
  d.at(1440)
  assert.equal(a.home,true)
  assert.equal(a.clock,'00:00')
  d.at(2880)
  assert.equal(a.title,'今天没有课')
  assert.equal(a.number,'休息')
})

test('Vela 频繁唤醒不叠加定时器，销毁后不再刷新',()=>{
  const d=device(), a=d.api
  d.at(481)
  for(let i=0;i<100;i++) {
    a.onShow()
    const stale=d.timer()
    a.onHide()
    stale()
    assert.equal(d.timer(),null)
  }
  d.at(530)
  assert.equal(a.number,'20')
  a.onDestroy()
  assert.equal(d.timer(),null)
})

test('真实触摸端点切换，点击、横滑、抖动、取消、多指、重复松手和隐藏后回调均不翻页',()=>{
  const d=device(), a=d.api
  d.at(468)
  const start=(x,y)=>a.touchStart({touches:[{clientX:x,clientY:y,identifier:0}]})
  const end=(x,y,id=0)=>a.touchEnd({changedTouches:[{clientX:x,clientY:y,identifier:id}]})
  start(104,265); end(104,265)
  start(150,265); end(10,231)
  start(104,265); end(104,236)
  start(104,265); a.touchCancel(); end(104,60)
  start(104,265); end(104,60,1)
  a.touchStart({touches:[{},{}]});end(104,60)
  assert.equal(a.home,true)
  start(110,390);end(98,100);end(98,100)
  assert.equal(a.listTitle,'今天')
  const rows = a.items
  d.at(469)
  assert.equal(a.items,rows)
  start(110,390);end(98,100)
  assert.equal(a.clock,'考试 1/1')
  start(92,50);end(90,350)
  assert.equal(a.listTitle,'今天')
  start(92,50);a.onHide();end(90,350)
  assert.equal(a.listTitle,'今天')
  a.onShow()
  start(92,50);end(90,350)
  assert.equal(a.home,true)
  assert.equal(a.number,'11')
})

test('三种尺寸的外环按实际周长线性前进，课表重新计算时归零',()=>{
  for(const shape of [[192,490,96],[192,471,96],[288,411,42]]){
    const d=device(shape), a=d.api
    const [w,h,r]=shape
    const arc=Math.PI*(r-7)/2, long=h-2*r, flat=w-2*r
    const full=4*arc+2*long+2*flat
    for(let i=0;i<15;i++){
      d.at(465+i)
      const value=(a.sw+a.se+a.ne+a.nw)*arc+(a.west+a.east)*long+
        (a.westTop/2+a.eastTop/2+a.south)*flat
      assert.ok(Math.abs(value/100/full-i/15) < 0.003)
    }
    d.at(480)
    for(const k of ['eastTop','ne','east','se','south','sw','west','nw','westTop']){
      assert.equal(a[k],0)
    }
  }
})

test('Vela 今日末页上滑看考试，最后一节课结束后直接显示，跨年和多页返回',()=>{
  const d=device([192,490,96],[[1440+900,90,1],[2880+480,60,1],[4320+480,60,1]])
  const a=d.api
  d.at(979)
  const up = () => a.slide({direction:'up'})
  const down = () => a.slide({direction:'down'})
  up()
  assert.equal(a.hint,'上滑看考试')
  assert.equal(a.summary,'还有 1 节')
  up()
  assert.equal(a.clock,'考试 1/3')
  assert.equal(a.badge,'1/1 周五')
  assert.equal(a.span,'15:00–16:30')
  assert.equal(a.number,'明天')
  assert.equal(a.seat,'座位 12号')
  down()
  d.at(980)
  assert.equal(a.clock,'考试 1/3')
  up()
  assert.equal(a.clock,'考试 2/3')
  assert.equal(a.badge,'1/2 周六')
  assert.equal(a.number,'2')
  down()
  down()
  assert.equal(a.home,true)
  assert.equal(a.seat,'')
  d.at(2880+490)
  up()
  assert.equal(a.badge,'1/2 周六')
  d.at(2880+540)
  assert.equal(a.badge,'1/3 周日')
})

test('下滑按日期跨周，连续滑动与空课日返回不泄漏考试数据',()=>{
  const d=device(), a=d.api
  d.at(481)
  const up=()=>a.slide({direction:'up'}), down=()=>a.slide({direction:'down'})
  down()
  assert.equal(a.listTitle,'1/1 周五')
  assert.equal(a.summary,'第1周')
  assert.equal(a.items[0].name,'数学')
  down()
  assert.equal(a.items[0].name,'这天没有课')
  for(let i=0;i<7;i++)down()
  assert.equal(a.listTitle,'1/7 周四')
  assert.equal(a.summary,'第2周')
  for(let i=0;i<7;i++)up()
  assert.ok(a.home && a.meter)
  assert.equal(a.title,'数学')
  assert.equal(a.accent,'#a1c4ff')
  assert.equal(a.pet,'/common/pet-work.png')
  assert.equal(a.number,'99')
  for(let i=0;i<300;i++){up();up();down();down()}
  assert.ok(a.home && a.meter)
  assert.equal(a.seat,'')
  a.onDestroy()
  assert.equal(d.timer(),null)
})
