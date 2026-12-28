// Inlined into both device scripts before packaging. All times are school
// wall-clock minutes. Search the packed rows without expanding a whole term.
function makeAgenda(data) {
  const rows = data[0], labels = data[1], examRows = data[2], term = data[3]
  const count = rows.length / 11, pink = 0xffb3c7, green = 0x9de6b0
  let day = -1, begin, limit, plan, future, previous = -1
  function field(i, offset, width) {
    const p = i * 11 + offset
    return parseInt(rows.slice(p, p + width), 36)
  }
  function start(i) { return field(i, 0, 6) }
  function end(i) { return start(i) + field(i, 6, 3) }
  function label(i) { return labels[field(i, 9, 2)] }
  function first(minute) {
    let lo = 0, hi = count
    while (lo < hi) {
      const mid = (lo + hi) >> 1
      if (start(mid) < minute) lo = mid + 1
      else hi = mid
    }
    return lo
  }
  function pad(n) { return n < 10 ? '0' + n : String(n) }
  function time(m) { return pad(Math.floor(m / 60) % 24) + ':' + pad(m % 60) }
  function span(i) {
    const to = end(i)
    return time(start(i)) + '–' + (to % 1440 ? time(to) : '24:00')
  }
  function dateAt(m) {
    const d = new Date(m * 60000)
    return (d.getUTCMonth() + 1) + '/' + d.getUTCDate() + ' 周' + '日一二三四五六'[d.getUTCDay()]
  }
  function relative(days) { return days === 0 ? '今天' : days === 1 ? '明天' : days === 2 ? '后天' : days + '天后' }
  // Match WatchView's pastel course cards, including integer rounding.
  function pastel(rgb) { return 0x7f7f7f + ((rgb & 0xfefefe) >> 1) + (rgb & 0x010101) }
  function today(now) {
    const left = [], done = [], exams = []
    let change = day + 1440
    for (let i = begin; i < limit; i++) {
      if (label(i)[2]) continue
      if (end(i) <= now) done.push(i)
      else {
        left.push(i)
        change = Math.min(change, end(i))
      }
    }
    for (let j = 0; j < examRows.length; j++) {
      const i = examRows[j]
      if (i < begin) continue
      if (i < limit) {
        const to = end(i)
        if (to <= now) continue
        change = Math.min(change, to)
      }
      exams.push(i)
    }
    // Once classes finish, the first swipe goes straight to the next exam.
    const lessons = left.length || exams.length ? left : done
    const pages = Math.max(exams.length ? 0 : 1, Math.ceil(lessons.length / 2))
    return { lessons, pages, exams, change, finished: !left.length, had: !!done.length }
  }
  function home(now) {
    let i = begin
    while (i < limit && end(i) <= now) i++
    if (i < limit && !label(i)[2]) {
      for (let j = i + 1; j < limit && start(j) <= now; j++) {
        if (label(j)[2] && end(j) > now) { i = j; break }
      }
    }
    const status = plan.had ? '今天上完啦' : '今天没有课'
    const hint = plan.pages ? '上滑今天' : '上滑考试'
    if (i === count) return {
      kind: 'home', change: plan.change, pet: 'done', accent: green, badge: dateAt(day),
      name: status, room: '暂无后续安排', span: '', number: '休息', unit: '放松一下',
      target: 0, next: '', hint
    }
    const c = label(i), from = start(i), active = from <= now, exam = c[2]
    const target = active ? end(i) : from, days = Math.floor((from - day) / 1440)
    let change = Math.min(plan.change, target), next = ''
    if (active) {
      const j = first(now + 1)
      if (j < limit) change = Math.min(change, start(j))
      const k = first(target)
      if (k < limit) next = time(start(k)) + ' ' + label(k)[0]
      else if (!exam) next = '今天最后一节'
    }
    const close = target - now <= 15
    if (!active && !close) change = Math.min(change, target - 15)
    const badge = days ? status : exam ? (active ? '考试中' : '待考试') : (active ? '上课中' : '下一节')
    const when = !days ? span(i) : (days <= 2 ? relative(days) : dateAt(from).split(' ')[0]) + ' ' + time(from)
    return {
      kind: 'home', change, badge, name: c[0], room: c[1], span: when, next, hint,
      roomFirst: !active && !exam && c[1] !== '地点待定',
      target, days, duration: active ? target - from : 15,
      accent: exam ? pink : pastel(c[3]),
      pet: active ? 'work' : close ? 'wait' : days ? 'done' : 'listen',
      unit: exam ? (active ? '分钟交卷' : '分钟开考') : (active ? '分钟下课' : '分钟上课')
    }
  }
  function examPage(index) {
    const i = plan.exams[index], c = label(i), from = start(i)
    const days = Math.floor((from - day) / 1440)
    return {
      kind: 'exam', change: plan.change, pet: 'work', accent: pink,
      badge: '考试 ' + (index + 1) + '/' + plan.exams.length, date: dateAt(from),
      number: days < 2 ? relative(days) : String(days), unit: days === 0 ? '加油' : days === 1 ? '早点睡' : '天后',
      name: c[0], room: c[1], span: span(i), seat: c[4] ? '座位 ' + c[4] : '',
      hint: index + 1 < plan.exams.length ? '上滑下一场' : '下滑返回'
    }
  }
  function item(i, dim) {
    const c = label(i)
    return { name: c[0], room: c[1], span: (c[2] ? '考 ' : '') + span(i),
      accent: c[2] ? pink : pastel(c[3]), dim }
  }
  function listPage(page) {
    if (page > plan.pages) return examPage(page - plan.pages - 1)
    const items = [], offset = (page - 1) * 2
    for (let j = offset; j < Math.min(plan.lessons.length, offset + 2); j++) {
      items.push(item(plan.lessons[j], plan.finished))
    }
    return {
      kind: 'list', change: plan.change, items, pet: plan.finished ? 'done' : 'listen',
      badge: '今天' + (plan.pages > 1 ? ' ' + page + '/' + plan.pages : ''),
      summary: plan.finished ? (plan.had ? '上完啦' : '没有课') : '还有 ' + plan.lessons.length + ' 节',
      hint: page < plan.pages ? '上滑看更多' : plan.exams.length ? '上滑看考试' : '下滑返回'
    }
  }
  // Negative pages are the seven-day lookahead. Only cache eight offsets,
  // even for a busy week. Keep empty days so a swipe never silently skips one.
  function dayPage(page) {
    if (!future) {
      future = [limit]
      for (let d = 2; d <= 8; d++) future.push(first(day + d * 1440))
    }
    for (let d = 1; d <= 7; d++) {
      const a = future[d - 1], b = future[d], pages = Math.max(1, Math.ceil((b - a) / 2))
      if (page > pages) { page -= pages; continue }
      const date = day + d * 1440, offset = a + (page - 1) * 2, items = []
      for (let i = offset; i < Math.min(b, offset + 2); i++) items.push(item(i, false))
      const week = Math.floor((date / 1440 - term[0]) / 7) + 1
      const title = week > 0 && week <= term[1] ? '第' + week + '周' : '假期'
      return {
        kind: 'list', change: day + 1440, items, pet: items.length ? 'listen' : 'done',
        badge: dateAt(date), summary: title + (pages > 1 ? ' ' + page + '/' + pages : ''),
        hint: page < pages ? '下滑看更多' : d < 7 ? '下滑看次日' : '上滑返回'
      }
    }
    return null
  }
  function view(page, now) {
    const midnight = now - now % 1440
    if (midnight !== day) {
      day = midnight
      begin = first(day)
      limit = first(day + 1440)
      plan = future = null
    }
    if (!plan || now < previous || now >= plan.change) plan = today(now)
    previous = now
    if (page < 0) return dayPage(-page)
    if (page > plan.pages + plan.exams.length) return null
    return page ? listPage(page) : home(now)
  }
  function number(state, left) {
    if (!state.target) return state.number
    if (left >= 2880) return state.days > 999 ? String(new Date(state.target * 60000).getUTCFullYear()) : String(state.days)
    return left > 180 ? Math.floor(left / 60) + ':' + pad(left % 60) : String(left)
  }
  function unit(state, left) {
    if (!state.target) return state.unit
    if (left >= 2880) return state.days > 999 ? '年' : '天后'
    return left > 180 ? '小时后' : state.unit
  }
  // Hold the exact same view until a lesson/exam ends or the user swipes.
  // Time jumps and waking up across midnight must also invalidate it.
  let current = null, last = -1, page = 0
  function step(now, direction) {
    const reset = now - now % 1440 !== day
    if (!current || reset || now < last || now >= current.change) {
      page = reset ? 0 : page > 0 ? 1 : page
      current = view(page, now)
    }
    last = now
    if (direction) {
      const next = view(page + direction, now)
      if (next) { page += direction; current = next }
    }
    return current
  }
  return { time, step, number, unit }
}
