// Zepp OS 1.0, 192 × 480 safe area. The phone resolves the timetable.
// Each record is 11 base-36 digits: start minute (UTC+8, 6), duration (3), label (2).
(function () {
  const data = /* GUGA_DATA */null
  const compact = /* GUGA_AMAZFIT */false
  /* GUGA_AGENDA */
  const white = 0xffffff, soft = 0xb9b3bd, ink = 0x231a20
  const surface = 0x26222b, gray = 0x2c2831
  let screen

  function build() {
    if (screen) return
    const agenda = makeAgenda(data)
    const clock = hmSensor.createSensor(hmSensor.id.TIME)
    const widgets = {}, hidden = {}, values = []
    let drawing = false, state, previous = -1, accent, lastWidth, lastDistance
    const swipes = typeof hmApp !== 'undefined' && hmApp.gesture &&
      typeof hmApp.registerGestureEvent === 'function' &&
      typeof hmApp.unregisterGestureEvent === 'function'

    // Each key owns a single native widget for the entire session. No widget
    // groups, click listeners, timers, animations or deletions during swipes.
    function draw(key, type, props) {
      // Amazfit Band 7 is 194 × 368. Keep arcs circular and reduce the
      // vertical gaps and font heights in the two shared content layouts.
      if (compact) {
        props.x++
        if (key === 'outer' || key === 'inner') props.h -= 112
        else if (key !== 'tip' && String(key).slice(0, 3) !== 'arc') {
          if (key === 'pet') props.y = Math.round((props.y + props.h) * 368 / 480) - props.h
          else {
            props.y = Math.round(props.y * 368 / 480)
            props.h = Math.max(1, Math.round(props.h * 368 / 480))
          }
          if (props.text_size) props.text_size = Math.min(props.text_size, props.h - 1)
        }
      }
      if (type === hmUI.widget.FILL_RECT) {
        // Native rounded rectangles must fit even on a one-pixel progress
        // bar and after scaling the shorter Amazfit layout.
        props.radius = Math.min(props.radius, props.w >> 1, props.h >> 1)
      }
      if (widgets[key]) widgets[key].setProperty(hmUI.prop.MORE, props)
      else widgets[key] = hmUI.createWidget(type, props)
    }
    function show(key, visible) {
      if (Boolean(hidden[key]) === !visible) return
      widgets[key].setProperty(hmUI.prop.VISIBLE, visible)
      hidden[key] = !visible
    }
    function box(key, x, y, w, h, radius, color) {
      draw(key, hmUI.widget.FILL_RECT, { x, y, w, h, radius, color })
    }
    // Keep eleven text slots, six boxes and one image above the masked rim.
    function text(key, value, x, y, w, h, size, color, left) {
      values[key] = value || ' '
      draw(key, hmUI.widget.TEXT, {
        x, y, w, h, text: values[key], text_size: size, color,
        align_h: left ? hmUI.align.LEFT : hmUI.align.CENTER_H,
        align_v: hmUI.align.CENTER_V, text_style: hmUI.text_style.ELLIPSIS
      })
    }
    function put(key, value) {
      value = value || ' '
      if (value === values[key]) return
      values[key] = value
      if (widgets[key]) widgets[key].setProperty(hmUI.prop.TEXT, value)
    }

    // Stretch NextClassService.ring over the capsule. The two straight strokes
    // overlap the curved ends by 2 px. Only a changed segment gets a native write.
    const radius = 89, side = compact ? 176 : 288, quarter = Math.PI * radius / 2
    const lengths = [quarter, side, 2 * quarter, side, quarter]
    const amounts = []
    function perimeter(fraction) {
      let distance = Math.round((4 * quarter + 2 * side) * fraction)
      if (distance === lastDistance) return
      lastDistance = distance
      let x = 96, y = 7
      for (let i = 0; i < 5; i++) {
        const t = Math.min(1, Math.max(0, distance / lengths[i]))
        if (amounts[i] !== t) {
          amounts[i] = t
          const color = t ? accent : gray
          if (i % 2) {
            const h = Math.round(t * side) + (t === 1 ? 4 : 2)
            box('arc' + i, i === 1 ? 182 : 4, i === 1 ? 94 : 98 + side - h, 6, h, 0, color)
          } else {
            const angle = i === 0 ? -90 : i === 2 ? 0 : 180
            draw('arc' + i, hmUI.widget.ARC, {
              x: 4, y: i === 2 ? side + 4 : 4, w: 184, h: 184, radius,
              start_angle: angle, end_angle: angle + Math.max(1, Math.round(t * (i === 2 ? 180 : 90))),
              line_width: 6, color
            })
          }
        }
        if (distance >= 0 && distance <= lengths[i]) {
          if (i % 2) {
            x = i === 1 ? 185 : 7
            y = i === 1 ? 96 + distance : 96 + side - distance
          } else {
            const angle = (i === 0 ? -Math.PI / 2 : i === 2 ? 0 : Math.PI) + distance / radius
            x = 96 + Math.cos(angle) * radius
            y = (i === 2 ? 96 + side : 96) + Math.sin(angle) * radius
          }
        }
        distance -= lengths[i]
      }
      box('tip', Math.round(x) - 4, Math.round(y) - 4, 8, 8, 4, fraction ? white : gray)
    }

    function pet(x, y) {
      draw('pet', hmUI.widget.IMG, { x, y, w: 56, h: 50, src: 'pet-' + state.pet + '.png' })
    }
    function nameSize(name) { return name.length > 7 ? 16 : name.length > 6 ? 19 : name.length > 5 ? 22 : 25 }
    function row(item, y, base, primary) {
      const dim = item && item.dim
      const bright = primary && item && !dim
      const color = bright ? ink : dim ? soft : white
      const line = bright ? ink : dim ? soft : item ? item.accent : soft
      box(primary ? 'card' : 'chip', 10, y, 172, 120, 22, bright ? item.accent : item || primary ? surface : 0)
      box(primary ? 'rail' : 'dot', 21, y + 24, 5, 72, 2,
        bright ? item.accent : !item ? primary ? surface : 0 : dim ? 0x5d5763 : item.accent)
      const x = bright ? 22 : 32
      text(base, item ? item.span : '', x, y + 10, 142, 30, item && item.span.length > 11 ? 17 : 20, line, true)
      const title = item ? item.name : primary ? '这天没有课' : ''
      text(base + 1, title, item ? x : 13, y + 42, item ? 142 : 166, 36, nameSize(title), color, !!item)
      text(base + 2, item ? item.room : '', x, y + 79, 142, 30, 17, bright ? ink : soft, true)
    }
    function list() {
      const items = state.items, y = items.length > 1 ? 132 : 175
      show('track', false)
      show('bar', false)
      text(0, state.badge, 20, items.length > 1 ? 30 : 54, 152, 40, 23, white)
      pet(112, y - 50)
      text(10, state.summary, 14, y - 49, 98, 40, state.summary.length > 5 ? 17 : 21, white)
      row(items[0], y, 1, true)
      row(items[1], y + 130, 4, false)
      put(7, '')
      put(8, '')
      text(9, state.hint, 21, 397, 150, 30, 17, soft)
    }

    // Course and exam cards share the watch's pet and speech bubble.
    function hero(now) {
      const home = state.kind === 'home', seat = state.seat
      const roomFirst = state.roomFirst
      const title = roomFirst ? state.room : state.name
      const detail = roomFirst ? state.name : state.room
      box('card', 15, 214, 162, 145, 23, accent)
      box('chip', 70, 100, 106, 103, 23, surface)
      box('rail', 65, 161, 12, 11, 5, surface)
      box('dot', 60, 169, 6, 6, 3, surface)
      box('track', 28, 336, 136, 8, 4, 0x655967)
      if (!widgets.bar) box('bar', 28, 336, 1, 8, 0, ink)
      show('track', !!state.target)
      show('bar', false)
      lastWidth = -1
      pet(15, 164)
      text(0, home ? agenda.time(now) : state.badge, 24, 27, 144, 40, home ? 28 : 24, white)
      text(10, home ? state.badge : state.date, 16, 67, 160, 30, 20, soft)
      text(1, title, 23, state.target || seat ? 223 : 233, 146, 37, nameSize(title), ink)
      text(2, detail, 23, state.target || seat ? 261 : 274, 146, 30, Math.min(20, nameSize(detail)), ink)
      text(3, state.span, 22, state.target || seat ? 293 : 307, 148, 30, 19, ink)
      text(4, seat, 22, 323, 148, 28, 16, ink)
      text(6, state.next, 20, 365, 152, 28, 15, soft)
      text(7, home && swipes ? '下滑明天' : '', 42, 425, 108, 25, 15, soft)
      text(8, '', 71, 164, 104, 31, 18, white)
      text(9, swipes ? state.hint : '', 24, 396, 144, 28, 17, white)
      lastSize = 0
    }
    let lastSize
    function updateTime(now) {
      if (state.kind === 'home') put(0, agenda.time(now))
      const left = state.target - now
      const number = agenda.number(state, left)
      const size = !state.target && number.length === 2 ? 38 : number.length > 4 ? 30 : number.length > 2 ? 39 : 48
      if (lastSize !== size) {
        text(5, number, 71, 103, 104, 62, size, accent)
        lastSize = size
      } else put(5, number)
      put(8, agenda.unit(state, left))
      if (!state.target) return
      const fraction = Math.max(0, 1 - left / state.duration)
      perimeter(fraction)
      const width = Math.round(136 * fraction)
      if (width === lastWidth) return
      lastWidth = width
      if (width) box('bar', 28, 336, width, 8, Math.min(4, width >> 1), ink)
      show('bar', width > 0)
    }
    function refresh(direction) {
      const now = Math.floor(clock.utc / 60000) + 480
      if (!direction && previous === now) return
      const changedMinute = now !== previous
      previous = now
      const next = agenda.step(now, direction)
      if (next !== state) {
        state = next
        if (state.kind === 'home') {
          if (accent !== state.accent) {
            amounts.length = 0
            lastDistance = -1
          }
          accent = state.accent
          if (!widgets.outer) {
            box('outer', 4, 4, 184, 472, 92, gray)
            box('inner', 10, 10, 172, 460, 86, 0)
            perimeter(0)
            box('mask', 0, 0, 192, 480, 0, 0)
          }
          if (!state.target) perimeter(0)
        } else if (state.kind === 'exam') {
          accent = state.accent
          // The previous rim may have a different color when we return.
          amounts.length = 0
          lastDistance = -1
        }
        show('mask', state.kind !== 'home')
        if (state.kind === 'list') return list()
        hero(now)
        updateTime(now)
      } else if (changedMinute && state.kind === 'home') updateTime(now)
    }

    function tick() {
      if (screen !== session || drawing) return
      drawing = true
      try { refresh() } finally { drawing = false }
    }

    function swipe(direction) {
      if (screen !== session) return false
      const up = direction === hmApp.gesture.UP
      if (!up && direction !== hmApp.gesture.DOWN) return false
      if (!drawing) {
        drawing = true
        try { refresh(up ? 1 : -1) } finally { drawing = false }
      }
      return true
    }

    const session = { clock, tick, swipes }
    screen = session
    tick()
    clock.addEventListener(clock.event.MINUTEEND, tick)
    if (swipes) hmApp.registerGestureEvent(swipe)
  }

  __$$hmAppManager$$__.currentApp.current.module = DeviceRuntimeCore.Page({
    build,
    onDestroy() {
      const old = screen
      if (!old) return
      screen = null
      if (old.swipes) hmApp.unregisterGestureEvent()
      const clock = old.clock
      if (clock.removeEventListener) clock.removeEventListener(clock.event.MINUTEEND, old.tick)
    }
  })
})()
