(() => {
  'use strict';

  const CONFIG = {
    githubRepo: 'zhouwu97/guga-class',
    giteeRepo: 'chunhezi/guga-class',
    timeoutMs: 10000,
  };

  const REDUCED_MOTION = window.matchMedia('(prefers-reduced-motion: reduce)').matches;

  /* --------------------------------------------------------------------------
   * 0. Toast Notification Helper
   * -------------------------------------------------------------------------- */
  let toastTimer = null;
  function showToast(message) {
    const el = document.getElementById('site-toast');
    if (!el) return;
    el.textContent = message;
    el.classList.add('is-shown');
    window.clearTimeout(toastTimer);
    toastTimer = window.setTimeout(() => {
      el.classList.remove('is-shown');
    }, 2200);
  }

  /* --------------------------------------------------------------------------
   * 1. Authentic Liquid Glass Jelly Spring Physics (Ported from lib/glass/dynamics.dart)
   * -------------------------------------------------------------------------- */
  class Spring {
    constructor(initial = 0) {
      this.value = initial;
      this.velocity = 0;
      this.target = initial;
    }

    get moving() {
      return Math.abs(this.velocity) > 0.025 || Math.abs(this.target - this.value) > 0.005;
    }

    step(dt, stiffness, damping) {
      this.velocity += ((this.target - this.value) * stiffness - this.velocity * damping) * dt;
      this.value += this.velocity * dt;
      if (!this.moving) this.snap(this.target);
    }

    snap(to) {
      this.value = to;
      this.target = to;
      this.velocity = 0;
    }
  }

  class LiquidGlassDynamics {
    constructor({ maxIndex = 3, index = 0, shapeElasticity = 1.35, onUpdate }) {
      this.maxIndex = maxIndex;
      this.shapeElasticity = shapeElasticity;
      this.onUpdate = onUpdate;
      this.itemWidth = 76;
      this.x = new Spring(index * this.itemWidth);
      this.y = new Spring(0);
      this.press = new Spring(0);
      this.stretch = new Spring(0);
      this.bendX = new Spring(0);
      this.held = false;
      this.tapActive = false;
      this.tapPosition = false;
      this.heldSeconds = 0;
      this.tapSeconds = 0;
      this.tapLift = 0;
      this.tapFrom = 0;
      this.tapTo = 0;
      this.rafId = null;
      this.lastTime = null;
    }

    get isMoving() {
      return (
        this.tapActive ||
        this.x.moving ||
        this.y.moving ||
        this.press.moving ||
        this.stretch.moving ||
        this.bendX.moving
      );
    }

    get speed() {
      return Math.hypot(this.x.velocity, this.y.velocity);
    }

    configure(itemWidth) {
      if (!itemWidth || Math.abs(this.itemWidth - itemWidth) < 0.25) return;
      const ratio = itemWidth / this.itemWidth;
      this.x.value *= ratio;
      this.x.target *= ratio;
      this.x.velocity *= ratio;
      this.tapFrom *= ratio;
      this.tapTo *= ratio;
      this.itemWidth = itemWidth;
      this.emit();
    }

    grab(pressure = 1) {
      this.heldSeconds = 0;
      this.held = true;
      this.tapActive = false;
      this.tapPosition = false;
      this.x.target = this.x.value;
      this.press.target = pressure;
      this.wake();
    }

    dragTo(index, pullY = 0, pressure = 1.05) {
      this.tapActive = false;
      this.tapPosition = false;
      this.held = true;
      const clamped = Math.max(0, Math.min(this.maxIndex, index));
      this.x.target = clamped * this.itemWidth;
      this.y.target = Math.max(-7, Math.min(7, pullY));
      this.press.target = pressure;
      this.wake();
    }

    releaseTo(index) {
      this.tapActive = false;
      this.tapPosition = false;
      this.held = false;
      const clamped = Math.max(0, Math.min(this.maxIndex, index));
      this.x.target = clamped * this.itemWidth;
      this.y.target = 0;
      this.press.target = 0;
      this.wake();
    }

    tapTo(index) {
      const clamped = Math.max(0, Math.min(this.maxIndex, index));
      if (REDUCED_MOTION) {
        this.snapTo(clamped);
        return;
      }
      this.held = false;
      this.tapFrom = this.x.value;
      this.tapTo = clamped * this.itemWidth;
      this.tapSeconds = 0;
      this.tapLift = 0.04;
      this.tapActive = true;
      this.tapPosition = true;
      this.x.target = this.tapFrom;
      this.y.target = 0;
      this.press.target = 1;
      this.wake();
    }

    snapTo(index) {
      this.tapActive = false;
      this.tapPosition = false;
      this.held = false;
      this.x.snap(index * this.itemWidth);
      this.y.snap(0);
      this.press.snap(0);
      this.stretch.snap(0);
      this.bendX.snap(0);
      this.stop();
      this.emit();
    }

    wake() {
      if (REDUCED_MOTION) {
        this.snapTo(this.x.target / this.itemWidth);
        return;
      }
      if (this.rafId == null) {
        this.lastTime = null;
        this.rafId = window.requestAnimationFrame((ts) => this.tick(ts));
      }
    }

    stop() {
      if (this.rafId != null) {
        window.cancelAnimationFrame(this.rafId);
        this.rafId = null;
      }
      this.lastTime = null;
    }

    tick(ts) {
      const dt = this.lastTime == null ? 1 / 60 : Math.min(0.08, (ts - this.lastTime) / 1000);
      this.lastTime = ts;
      this.advance(dt);
      this.emit();
      if (this.isMoving) {
        this.rafId = window.requestAnimationFrame((next) => this.tick(next));
      } else {
        this.rafId = null;
        this.lastTime = null;
      }
    }

    advance(dt) {
      let remaining = dt;
      while (remaining > 1e-6) {
        const realStep = Math.min(remaining, 1 / 180);
        const h = realStep * (this.tapPosition ? 1.15 : 1);
        if (this.held) this.heldSeconds += realStep;

        if (this.tapActive) {
          this.tapSeconds += h;
          const t = Math.max(0, Math.min(1, (this.tapSeconds - this.tapLift) / 0.26));
          this.x.target = this.tapFrom + (this.tapTo - this.tapFrom) * t * t * (3 - 2 * t);
          if (t === 1 && Math.abs(this.tapTo - this.x.value) < 0.6 && Math.abs(this.x.velocity) < 14) {
            this.tapActive = false;
            if (!this.held) this.press.target = 0;
          }
        }

        const damping = this.held ? 22 : 16.5;
        this.x.step(h, this.tapPosition ? 620 : 270, this.tapPosition ? 46 : damping);
        this.y.step(h, 260, damping);
        this.press.step(h, 310, this.tapPosition && !this.tapActive ? 22 : 17);

        const s = this.shapeElasticity;
        this.stretch.target = Math.min(this.speed / 1900, 0.28) * s;
        this.stretch.step(h, this.tapPosition ? 290 : 220 / s, this.tapPosition ? 22 : 14 / s);

        const rawBend = Math.max(-12, Math.min(12, (this.x.target - this.x.value) * 0.14)) * s;
        this.bendX.target = rawBend;
        this.bendX.step(h, this.tapPosition ? 290 : 190 / s, this.tapPosition ? 22 : 13.5 / s);

        remaining -= realStep;
      }
    }

    emit() {
      if (!this.onUpdate) return;
      const pressure = REDUCED_MOTION ? 0 : Math.max(0, Math.min(1.16, this.press.value));
      const stretch = REDUCED_MOTION ? 0 : Math.max(-0.2, Math.min(0.36, this.stretch.value));
      const bendX = REDUCED_MOTION ? 0 : this.bendX.value;
      this.onUpdate({
        x: this.x.value,
        y: REDUCED_MOTION ? 0 : this.y.value,
        pressure,
        stretch,
        bendX,
      });
    }
  }

  /* --------------------------------------------------------------------------
   * 2. Vertical Scroll Choreography (60fps rAF Scroll-Linked Motion)
   * -------------------------------------------------------------------------- */
  function initScrollChoreography() {
    const progressEl = document.getElementById('scroll-progress');
    const heroSection = document.getElementById('hero-section');
    const heroTop = document.querySelector('.hero-top');
    const heroVisual = document.getElementById('hero-visual-col');
    const theaterSection = document.getElementById('theater');
    const theaterCol = document.getElementById('theater-device-col');
    const theaterPanel = document.getElementById('theater-panel');
    const bentoLeft = document.querySelector('.bento-grid > .bento-card');
    const bentoRight = document.querySelector('.bento-stack');
    const downloadHub = document.querySelector('.download-hub');
    const railDots = Array.from(document.querySelectorAll('#section-rail .rail-dot'));
    const snapSections = Array.from(document.querySelectorAll('.snap-section'));

    // Sync right-edge vertical section rail indicator
    if ('IntersectionObserver' in window && railDots.length && snapSections.length) {
      const dotById = new Map(
        railDots.map((a) => [a.getAttribute('href')?.replace(/^#/, '') || '', a])
      );
      const railObserver = new IntersectionObserver(
        (entries) => {
          const best = entries
            .filter((e) => e.isIntersecting)
            .sort((a, b) => b.intersectionRatio - a.intersectionRatio)[0];
          if (!best) return;
          railDots.forEach((a) => a.removeAttribute('aria-current'));
          const active = dotById.get(best.target.id);
          if (active) active.setAttribute('aria-current', 'location');
        },
        { threshold: [0.25, 0.5, 0.75] }
      );
      snapSections.forEach((sec) => railObserver.observe(sec));
    }

    // Also attach progressive one-shot reveals for smaller elements
    const revealTargets = Array.from(document.querySelectorAll('[data-reveal]'));
    if (revealTargets.length && !REDUCED_MOTION && 'IntersectionObserver' in window) {
      document.documentElement.classList.add('js-ready');
      const observer = new IntersectionObserver(
        (entries) => {
          entries.forEach((entry) => {
            if (entry.isIntersecting) {
              entry.target.classList.add('is-visible');
              observer.unobserve(entry.target);
            }
          });
        },
        { rootMargin: '0px 0px 20% 0px', threshold: 0 }
      );
      revealTargets.forEach((el) => observer.observe(el));
    }

    if (REDUCED_MOTION) return;

    let ticking = false;
    const clamp01 = (v) => Math.max(0, Math.min(1, v));

    function updateOnScroll() {
      ticking = false;
      const vh = window.innerHeight || 800;
      const scrollY = window.scrollY || 0;
      const maxScroll = Math.max(1, document.documentElement.scrollHeight - vh);
      const docProgress = clamp01(scrollY / maxScroll);

      if (progressEl) {
        progressEl.style.transform = `scaleX(${docProgress.toFixed(4)})`;
      }

      const isDesktop = window.matchMedia('(min-width: 64.001rem) and (min-aspect-ratio: 3/4)').matches;
      if (!isDesktop) {
        [heroTop, heroVisual, theaterCol, theaterPanel, bentoLeft, bentoRight, downloadHub].forEach((el) => {
          if (!el) return;
          el.style.removeProperty('transform');
          el.style.removeProperty('opacity');
        });
      }

      // 1) Hero exit depth motion
      if (heroSection && isDesktop) {
        const rect = heroSection.getBoundingClientRect();
        const p = clamp01(-rect.top / Math.max(380, rect.height * 0.78));
        if (heroTop) {
          heroTop.style.transform = `translate3d(0, ${(p * -52).toFixed(1)}px, 0) scale(${(1 - p * 0.06).toFixed(4)})`;
          heroTop.style.opacity = String((1 - p * 0.85).toFixed(3));
        }
        if (heroVisual) {
          heroVisual.style.transform = `translate3d(0, ${(p * -38).toFixed(1)}px, 0) scale(${(1 - p * 0.05).toFixed(4)})`;
        }
      }

      // 2) Obsidian Theater scroll-in 3D perspective rise
      if (theaterSection && isDesktop) {
        const rect = theaterSection.getBoundingClientRect();
        const enter = clamp01((vh - rect.top) / (vh * 0.82));
        const inv = 1 - enter;
        if (theaterCol) {
          theaterCol.style.transform = `perspective(1100px) translate3d(0, ${(inv * 86).toFixed(1)}px, 0) rotateX(${(inv * 13).toFixed(2)}deg) scale(${(0.88 + enter * 0.12).toFixed(4)})`;
          theaterCol.style.opacity = String((0.35 + enter * 0.65).toFixed(3));
        }
        if (theaterPanel) {
          theaterPanel.style.transform = `translate3d(0, ${(inv * 56).toFixed(1)}px, 0)`;
          theaterPanel.style.opacity = String((0.35 + enter * 0.65).toFixed(3));
        }
      }

      // 3) Bento differential depth parallax
      if (bentoLeft && bentoRight && isDesktop) {
        const rect = bentoLeft.getBoundingClientRect();
        const centerOffset = (rect.top + rect.height * 0.5 - vh * 0.5) / vh;
        const clamped = Math.max(-1, Math.min(1, centerOffset));
        bentoLeft.style.transform = `translate3d(0, ${(clamped * 22).toFixed(1)}px, 0)`;
        bentoRight.style.transform = `translate3d(0, ${(clamped * -24).toFixed(1)}px, 0)`;
      }

      // 4) Download Hub crisp focus settle-in
      if (downloadHub && isDesktop) {
        const rect = downloadHub.getBoundingClientRect();
        const enter = clamp01((vh - rect.top) / (vh * 0.65));
        const inv = 1 - enter;
        downloadHub.style.transform = `translate3d(0, ${(inv * 44).toFixed(1)}px, 0) scale(${(0.95 + enter * 0.05).toFixed(4)})`;
      }
    }

    function requestTick() {
      if (!ticking) {
        ticking = true;
        window.requestAnimationFrame(updateOnScroll);
      }
    }

    window.addEventListener('scroll', requestTick, { passive: true });
    window.addEventListener('resize', requestTick, { passive: true });
    updateOnScroll();
  }

  /* --------------------------------------------------------------------------
   * 2b'. 分区轻吸附：CSS scroll-snap 停手时猛地一拽、还和惯性抢，改成停稳后才顺滑滑过去，
   *      只在分区顶边离视口顶不远时吸；一碰滚轮、触屏或键盘就松手，绝不和人抢。
   * -------------------------------------------------------------------------- */
  function initSoftSnap() {
    if (REDUCED_MOTION) return;
    const sections = Array.from(document.querySelectorAll('.snap-section'));
    if (!sections.length) return;
    let idle = null;
    let glide = null;
    let touching = false;
    const stop = () => {
      if (glide != null) cancelAnimationFrame(glide);
      glide = null;
    };
    const settle = () => {
      if (touching || glide != null || !window.matchMedia('(min-width: 64.001rem) and (min-aspect-ratio: 3/4) and (hover: hover) and (pointer: fine)').matches) return;
      const vh = window.innerHeight || 800;
      const y = window.scrollY;
      const max = document.documentElement.scrollHeight - vh;
      let best = null;
      sections.forEach((sec) => {
        const d = Math.min(sec.getBoundingClientRect().top, max - y);
        if (Math.abs(d) < vh * 0.14 && (best == null || Math.abs(d) < Math.abs(best))) best = d;
      });
      if (best == null || Math.abs(best) < 2) return;
      const from = y;
      const to = y + best;
      const duration = Math.min(560, 320 + Math.abs(best) * 1.4);
      const start = performance.now();
      const frame = (now) => {
        const t = Math.min(1, (now - start) / duration);
        const e = 1 - Math.pow(1 - t, 3);
        window.scrollTo({ top: from + (to - from) * e, behavior: 'instant' });
        glide = t < 1 ? requestAnimationFrame(frame) : null;
      };
      glide = requestAnimationFrame(frame);
    };
    const schedule = () => {
      clearTimeout(idle);
      idle = setTimeout(settle, 160);
    };
    window.addEventListener('scroll', () => { if (glide == null) schedule(); }, { passive: true });
    window.addEventListener('wheel', () => { stop(); schedule(); }, { passive: true });
    window.addEventListener('keydown', stop, { passive: true });
    window.addEventListener('pointerdown', stop, { passive: true });
    window.addEventListener('touchstart', () => { touching = true; stop(); }, { passive: true });
    window.addEventListener('touchend', () => { touching = false; schedule(); }, { passive: true });
  }

  /* --------------------------------------------------------------------------
   * 2c. 顶部导航：往下滚收起，往回滚就出现
   * -------------------------------------------------------------------------- */
  function initCollapsibleHeader() {
    const header = document.getElementById('site-header');
    if (!header) return;
    let lastScrollY = window.scrollY || 0;

    function syncHeader() {
      const y = window.scrollY || 0;
      if (y <= 150) header.classList.remove('is-hidden');
      else if (y > lastScrollY + 4) header.classList.add('is-hidden');
      else if (y < lastScrollY - 4) header.classList.remove('is-hidden');
      if (Math.abs(y - lastScrollY) > 4 || y <= 150) lastScrollY = y;
    }

    // 键盘用户 Tab 进导航时让它露出来
    header.addEventListener('focusin', () => header.classList.remove('is-hidden'));
    window.addEventListener('scroll', syncHeader, { passive: true });
    syncHeader();
  }

  /* --------------------------------------------------------------------------
   * 2d. Interactive Hero 2-Card Front/Back 3D Shuffle Swap
   * -------------------------------------------------------------------------- */
  function initHeroCardSwap() {
    const cardToday = document.getElementById('hero-card-today');
    const cardWeek = document.getElementById('hero-card-week');
    const hint = document.getElementById('hero-swap-hint');
    if (!cardToday || !cardWeek) return;

    let frontCard = cardToday;
    let backCard = cardWeek;
    let animating = false;

    function updateHint() {
      if (!hint) return;
      hint.textContent =
        frontCard === cardToday
          ? '当前前置「今天」，点击卡片切出「周课表」'
          : '当前前置「周课表」，点击卡片切回「今天」';
    }

    function swapCards() {
      if (animating) return;
      if (REDUCED_MOTION) {
        frontCard.classList.remove('is-front');
        frontCard.classList.add('is-back');
        backCard.classList.remove('is-back');
        backCard.classList.add('is-front');
        [frontCard, backCard] = [backCard, frontCard];
        updateHint();
        return;
      }

      animating = true;
      const outgoing = frontCard;
      const incoming = backCard;

      // Step 1: Swing apart in opposite 3D arcs
      outgoing.classList.add('is-arc-left');
      incoming.classList.add('is-arc-right');

      // Step 2: Trade front/back depth cleanly at arc apex
      window.setTimeout(() => {
        outgoing.classList.remove('is-front', 'is-arc-left');
        outgoing.classList.add('is-back');
        incoming.classList.remove('is-back', 'is-arc-right');
        incoming.classList.add('is-front');
        frontCard = incoming;
        backCard = outgoing;
        updateHint();
      }, 175);

      window.setTimeout(() => {
        animating = false;
      }, 540);
    }

    [cardToday, cardWeek].forEach((card) => {
      card.addEventListener('click', swapCards);
      card.addEventListener('keydown', (e) => {
        if (e.key === 'Enter' || e.key === ' ') {
          e.preventDefault();
          swapCards();
        }
      });
    });

    updateHint();
  }

  function initPointerEffects() {
    if (REDUCED_MOTION) return;

    const icon = document.getElementById('hero-app-icon');
    if (icon) {
      icon.addEventListener('pointermove', (e) => {
        const rect = icon.getBoundingClientRect();
        const x = (e.clientX - rect.left) / rect.width - 0.5;
        const y = (e.clientY - rect.top) / rect.height - 0.5;
        icon.style.transform = `perspective(520px) rotateX(${(-y * 14).toFixed(2)}deg) rotateY(${(x * 14).toFixed(2)}deg) scale(1.04)`;
      });
      icon.addEventListener('pointerleave', () => {
        icon.style.transform = '';
      });
    }

    const headerPill = document.querySelector('.header-pill');
    if (headerPill) {
      headerPill.addEventListener('pointermove', (e) => {
        const rect = headerPill.getBoundingClientRect();
        headerPill.style.setProperty('--gx', `${(e.clientX - rect.left).toFixed(1)}px`);
        headerPill.style.setProperty('--gy', `${(e.clientY - rect.top).toFixed(1)}px`);
      });
    }

    // 交互预览里的手机不跟鼠标倾斜：主要靠点按操作，深浅色揭开时也要和定格画面严丝合缝。

    document.querySelectorAll('.bento-card').forEach((card) => {
      card.addEventListener('pointermove', (e) => {
        const rect = card.getBoundingClientRect();
        card.style.setProperty('--mx', `${(e.clientX - rect.left).toFixed(1)}px`);
        card.style.setProperty('--my', `${(e.clientY - rect.top).toFixed(1)}px`);
      });
    });
  }

  /* --------------------------------------------------------------------------
   * 3. 交互预览：手机里的底栏、右下圆钮、「下一节」胶囊和深浅色揭开，照当前版 App 还原
   *    （lib/glass_dock.dart、lib/schedule_page.dart dockAction、lib/theme_reveal.dart）。
   * -------------------------------------------------------------------------- */
  const DOCK_SCREENS = ['today', 'week', 'ai', 'settings'];
  // App 走系统字体：安卓上是 Roboto + 思源黑体。
  const GLASS_FONT = 'Roboto, "Noto Sans SC", "Source Han Sans SC", "PingFang SC", "Microsoft YaHei", system-ui, sans-serif';
  const shot = (name) => ({ light: `./assets/theater/${name}-light.webp`, dark: `./assets/theater/${name}-dark.webp` });

  const STORY_DATA = {
    today: {
      img: shot('today'),
      alt: '咕嘎课程表今天页面预览',
      accessory: false,
      heading: '打开先看今天，不用翻整张大表',
      summary: '主卡直接显示正在上的课和剩余时间，课上完后自动转为当日小结；时间轴在当前时刻画红线，并标出半小时以上的空档。',
      points: [
        ['本周日期条', '一眼看清每天有几节课，左右滑动可跨周末与跨学期浏览。'],
        ['液态玻璃底栏', '按住手机里的底栏胶囊左右拖动，透镜会鼓起、折射底下的画面，与 App 同一套着色器和弹簧。'],
        ['右下角圆钮', '跟着页面换事做：今天、课表页是添加，AI 页展开输入框，设置页切换深浅色。'],
      ],
    },
    week: {
      img: shot('week'),
      alt: '咕嘎课程表周课表页面预览',
      accessory: true,
      heading: '整周排课清晰排布，调课不改原值',
      summary: '点顶部星期栏就能跳到当天，右上角随时切换不同学期课表；停课、调课、换教室均独立记成调整，刷新教务也能保留。',
      points: [
        ['非破坏性调课', '支持按全部周次、当周或指定周次修改教师与教室，随时恢复教务原值。'],
        ['「下一节」胶囊', '底栏上方的玻璃胶囊随时告诉你下一节课在哪、还有多久。'],
        ['防误删保护', '左滑删除课表提供 5 秒撤销，删除的课程在回收列表里随时找回。'],
      ],
    },
    ai: {
      img: shot('ai'),
      alt: '咕嘎 AI 学习助手页面预览',
      accessory: false,
      heading: '咕嘎 AI，陪你从读课件到排复习',
      summary: '「周五考高数，第三章我还没看，来得及吗？」在完整版接入自己的模型，先带着课件问，再用课表找时间练习。',
      points: [
        ['抓住考点', '附上 PDF，问「第三章哪几个定理容易混？各举一个反例，标出对应页码。」'],
        ['对着图追问', '让 AI 画出函数曲线。拖到想看的位置再问「这里为什么是极小值？」提问会带上图里的当前读数。'],
        ['把复习放进空档', '让 AI 避开上课时间安排练习。预览时可以调整冲突的时段，保存后在侧栏逐项打勾。'],
      ],
    },
    settings: {
      img: shot('settings'),
      alt: '咕嘎课程表设置页面预览',
      accessory: true,
      heading: '右下角点一下，深浅色从圆钮处揭开',
      summary: '设置页的玻璃圆钮就是深浅色开关：新外观从按钮处画圆揭开，和 App 的切换动画一样。课表、作息、提醒和系统日历同步也都在这里。',
      points: [
        ['圆形揭开', '先定格旧画面，再从圆钮处挖开一个越来越大的圆，露出新外观。'],
        ['课表与存档', '多张课表、开学第一周、教学周与作息、已删除的课程集中管理。'],
        ['课表保存在本机', '无需注册。使用 AI 对话时，消息与按需读取的数据会发给你配置的接口。'],
      ],
    },
    detail: {
      img: { light: './assets/theater/course-detail.webp', dark: './assets/theater/course-detail.webp' },
      alt: '咕嘎课程表课程详情预览',
      accessory: false,
      heading: '点开任意课程，调整安排两步就能记好',
      summary: '课程详情列出老师、教室、时间与周次；「调整课程安排」可按周换教室、停课或补课，不影响教务原始排课。',
      points: [
        ['精准按周调整', '单周换教室或补课不影响其余周次排课。'],
        ['随时还原原值', '教务调整有变时，一键把单门课恢复为教务原始排课。'],
        ['识图辅助调课', '也可以把调课通知截图交给咕嘎 AI 识别后再确认应用。'],
      ],
    },
  };

  /** 右下圆钮在各标签下的图标、读屏文字和点按提示（lib/schedule_page.dart dockAction）。 */
  function dockActionFor(tab, theme) {
    if (tab === 'settings') {
      return theme === 'dark'
        ? { icon: 'light', label: '切换到浅色' }
        : { icon: 'dark', label: '切换到深色' };
    }
    if (tab === 'ai') return { icon: 'edit', label: '展开 AI 输入框' };
    return { icon: 'add', label: '添加课程、考试或咕嘎 AI', toast: '在 App 里，点这里添加课程、考试或咕嘎 AI' };
  }

  const easeInOutCubic = (t) => (t < 0.5 ? 4 * t * t * t : 1 - Math.pow(-2 * t + 2, 3) / 2);
  const clamp = (v, lo, hi) => Math.max(lo, Math.min(hi, v));
  const easeOut = (t) => 1 - (1 - t) * (1 - t);
  const easeOutBack = (t) => {
    const c1 = 1.70158;
    const c3 = c1 + 1;
    return 1 + c3 * Math.pow(t - 1, 3) + c1 * Math.pow(t - 1, 2);
  };

  let jumpToTheaterScreen = null;

  /** 一根弹簧（Flutter SpringDescription.withDurationAndBounce + AnimationController.animateWith）。
   *  target 记着正奔去的终点：终点没变就不打断（App 的 _to 表）；中途反向时接着当前速度走。 */
  class DockSpring {
    constructor(value) {
      this.value = value;
      this.velocity = 0;
      this.target = value;
      this.active = false;
      this.done = null;
    }

    to(target, [response, bounce], { velocity = null, done = null, still = false } = {}) {
      if (velocity == null && this.target === target) {
        if (done && !this.active) done();
        else if (done) this.done = done;
        return;
      }
      this.target = target;
      this.done = done;
      if (velocity != null) this.velocity = velocity;
      if (still) {
        this.value = target;
        this.velocity = 0;
        this.active = false;
        this.done = null;
        done?.();
        return;
      }
      this.k = Math.pow((2 * Math.PI) / response, 2);
      this.c = (4 * Math.PI * (1 - bounce)) / response;
      this.active = true;
    }

    step(dt) {
      if (!this.active) return;
      for (let left = dt; left > 1e-9; left -= 1 / 480) {
        const h = Math.min(left, 1 / 480);
        this.velocity += ((this.target - this.value) * this.k - this.velocity * this.c) * h;
        this.value += this.velocity * h;
      }
      // Flutter 的容差 1e-3：停时对齐到终点。
      if (Math.abs(this.target - this.value) < 1e-3 && Math.abs(this.velocity) < 1e-3) {
        this.value = this.target;
        this.velocity = 0;
        this.active = false;
        const done = this.done;
        this.done = null;
        done?.();
      }
    }
  }

  function initTheater() {
    const phone = document.getElementById('theater-phone');
    const row = document.getElementById('dock-row');
    const capsule = document.getElementById('dock-capsule');
    const mini = document.getElementById('dock-mini');
    const tabsClip = document.getElementById('dock-tabs-clip');
    const dock = document.getElementById('glass-dock');
    const lens = document.getElementById('dock-lens');
    const dockTabs = Array.from(document.querySelectorAll('.dock-tab'));
    const img = document.getElementById('theater-img');
    const actionHost = document.getElementById('dock-action');
    const field = document.getElementById('dock-field');
    const accessory = document.getElementById('dock-accessory');
    const accName = accessory?.querySelector('.acc-text b');
    const accDetail = accessory?.querySelector('.acc-detail');
    const pet = document.getElementById('dock-pet');
    const heading = document.getElementById('theater-heading');
    const summary = document.getElementById('theater-summary');
    const points = document.getElementById('theater-points');
    const extraActions = document.getElementById('story-extra-actions');
    const note = document.getElementById('theater-mode-note');
    const hint = document.getElementById('dock-hint');
    const defaultHint = hint?.textContent;
    const panel = document.getElementById('theater-panel');
    if (!phone || !row || !capsule || !mini || !tabsClip || !dock || !dockTabs.length || !img || !actionHost) return;
    const ICONS = (window.GugaGlass && window.GugaGlass.ICONS) || {};
    const SCENES = window.GUGA_THEATER_SCENES || {};
    const still = REDUCED_MOTION;

    let activeTab = 'today';
    let peekScreen = null; // 'detail'
    let phoneTheme = 'light';
    let revealing = false;
    // 切到 AI 时保留四个标签。只有右下角的铅笔能展开输入框。
    let collapsed = false;
    let composerOpen = false;

    // 所有画面先载入，切标签、揭开深浅色时不等图。
    Object.values(STORY_DATA).forEach((d) => [d.img.light, d.img.dark].forEach((src) => { new Image().src = src; }));

    // 底栏图标统一用 App 的 Material 字形（CSS 降级版本也用得上）。
    const TAB_ICONS = { today: 'today', week: 'week', ai: 'ai', settings: 'settings' };
    const TAB_NAMES = { today: '今天', week: '课表', ai: 'AI', settings: '设置' };
    dockTabs.forEach((tab) => {
      tab.setAttribute('aria-label', TAB_NAMES[tab.dataset.screen]);
      const svg = tab.querySelector('.dock-icon');
      const d = ICONS[TAB_ICONS[tab.dataset.screen]];
      if (svg && d) {
        svg.setAttribute('fill', 'currentColor');
        svg.setAttribute('stroke', 'none');
        svg.innerHTML = `<path d="${d}"></path>`;
      }
    });

    const currentData = () => STORY_DATA[peekScreen || activeTab] || STORY_DATA.today;
    const currentSrc = () => currentData().img[phoneTheme];
    // 各页的底色（取自截图边缘）：换标签时页面滑进来，露出的是页面自己的底色。
    const PAGE_BG = {
      today: { light: '#F5F7FC', dark: '#14161A' },
      week: { light: '#FEF9F3', dark: '#14161A' },
      ai: { light: '#FFFFFF', dark: '#14161A' },
      settings: { light: '#F2F2F7', dark: '#14161A' },
    };
    const stretched = () => activeTab === 'ai' && composerOpen;
    const folded = () => collapsed && activeTab !== 'ai';
    const hasAccessory = () => Boolean(STORY_DATA[activeTab]?.accessory) && !peekScreen;

    /* ---------- 液态玻璃（glass.js）；不支持 WebGL2 时退回 CSS 毛玻璃 ---------- */
    const sceneImages = new Map();
    let dockGlass = null;
    let miniGlass = null;
    let actionGlass = null;
    const glasses = () => [dockGlass, miniGlass, actionGlass].filter(Boolean);
    const refreshScene = () => glasses().forEach((g) => g.sceneChanged());
    const env = {
      reduced: REDUCED_MOTION,
      dp: () => phone.clientWidth / 432,
      phoneSize: () => [phone.clientWidth, phone.clientHeight],
      // 玻璃宿主套在底栏一行里：一路加到手机为止（不算弹簧写的 transform）。
      offsetOf: (el) => {
        let x = 0;
        let y = 0;
        for (let node = el; node && node !== phone; node = node.offsetParent) {
          x += node.offsetLeft;
          y += node.offsetTop;
        }
        return [x, y];
      },
      // 颜色取自 App：GugaAccent.blue、AppPalette.textPrimary、glass_bar.dart 的底栏底色。
      theme: () => {
        const rgb = (hex) => [1, 3, 5].map((i) => parseInt(hex.slice(i, i + 2), 16) / 255);
        return phoneTheme === 'dark'
          ? { dark: true, accent: '#7AB0FF', ink: '#F2F4F3', nav: rgb('#2A2E31'), font: GLASS_FONT }
          : { dark: false, accent: '#2F7CF6', ink: '#1F2328', nav: rgb('#F8F8F6'), font: GLASS_FONT };
      },
      // 折射取样用内联的底部条（data URL），直接打开本地文件时 WebGL 也读得到像素。
      scene: () => {
        const src = currentSrc();
        const strip = SCENES[src];
        if (strip) {
          let image = sceneImages.get(src);
          if (!image) {
            image = new Image();
            image.onload = refreshScene;
            image.src = strip.src;
            sceneImages.set(src, image);
          }
          if (image.complete && image.naturalWidth) {
            return { key: `strip:${src}`, image, top: strip.top, width: strip.width };
          }
        }
        const color = phoneTheme === 'dark' ? '#14161A' : '#F4F6FB';
        return { key: `color:${color}`, color };
      },
    };

    // App 的 _PressBounce：按下 1.04（snappy），松手弹回（bouncy）。
    const bounce = window.GugaGlass ? new window.GugaGlass.IosSpringValue(1, (v) => {
      dock.style.transform = v === 1 ? '' : `scale(${v.toFixed(4)})`;
    }) : null;
    const pressBounce = (down) => {
      if (still || !bounce) return;
      if (down) bounce.to(1.04, 250, 0.15);
      else bounce.to(1, 350, 0.25);
    };

    if (window.GugaGlass && window.GugaGlass.supported()) {
      try {
        dockGlass = new window.GugaGlass.GlassBar({
          host: dock,
          env,
          items: [
            { icon: 'today', label: '今天' },
            { icon: 'week', label: '课表' },
            { icon: 'ai', label: 'AI' },
            { icon: 'settings', label: '设置' },
          ],
          selected: 0,
          iconSize: 24,
          onTap: (i) => selectTab(DOCK_SCREENS[i]),
          onPress: pressBounce,
        });
        miniGlass = new window.GugaGlass.GlassBar({
          host: mini,
          env,
          items: [{ icon: 'today', label: '' }],
          selected: null,
          alwaysAccent: true,
          iconSize: 24,
          contentOpacity: 0,
          onTap: () => expandFromMini(),
        });
        actionGlass = new window.GugaGlass.GlassBar({
          host: actionHost,
          env,
          items: [{ icon: 'add', label: '' }],
          selected: null,
          alwaysAccent: true,
          iconSize: 28,
          onTap: () => runAction(),
        });
        phone.classList.add('is-shader');
        // 点按交给玻璃自己的指针处理；读屏软件等没有指针的激活（click 的 detail 为 0）照样能用。
        const assistive = (el, fn) => el.addEventListener('click', (e) => { if (e.detail === 0) fn(); });
        dockTabs.forEach((tab) => assistive(tab, () => selectTab(tab.dataset.screen)));
        assistive(actionHost, () => runAction());
        assistive(mini, () => expandFromMini());
        window.addEventListener('resize', refreshScene, { passive: true });
        if (window.ResizeObserver) new ResizeObserver(refreshScene).observe(phone);
      } catch (err) {
        phone.classList.remove('is-shader');
        dockGlass = null;
        miniGlass = null;
        actionGlass = null;
        document.querySelectorAll('.glass-canvas').forEach((c) => c.remove());
      }
    }

    // CSS 降级：透镜用同一套弹簧，只做点按切换。
    let dockFluid = null;
    if (!dockGlass) {
      if (lens) {
        dockFluid = new LiquidGlassDynamics({
          maxIndex: DOCK_SCREENS.length - 1,
          index: 0,
          shapeElasticity: 1.4,
          onUpdate: ({ x, y, pressure, stretch, bendX }) => {
            const sx = 1 + stretch + pressure * 0.14;
            const sy = 1 - stretch * 0.44 + pressure * 0.1;
            lens.style.transform = `translate3d(${x.toFixed(2)}px, ${y.toFixed(2)}px, 0) scaleX(${sx.toFixed(4)}) scaleY(${sy.toFixed(4)}) skewX(${(-bendX * 1.1).toFixed(2)}deg)`;
          },
        });
        const measure = () => dockFluid.configure((dock.clientWidth - 8 * env.dp()) / DOCK_SCREENS.length);
        measure();
        window.addEventListener('resize', measure, { passive: true });
      }
      dockTabs.forEach((tab) => tab.addEventListener('click', () => selectTab(tab.dataset.screen)));
      actionHost.addEventListener('click', () => runAction());
      mini.addEventListener('click', () => expandFromMini());
    }

    /* ---------- 底栏形变（lib/glass_dock.dart _GugaDockState） ---------- */
    const FULL = 328; // 胶囊：四个入口各 80，左右各留 4
    const H = 64; // 底栏高
    const ACC_H = 50; // 「下一节」托在上方时的高度
    const LIFT = ACC_H + 10;
    const INSET = H + 8;
    const TRAVEL = 70; // 拖一格（收起与展开之间）对应的手指位移
    // 收起和展开时各根弹簧的（响应秒数, 回弹），快慢不同，动作自然错开。
    const COLLAPSE = { narrow: [0.40, 0.33], across: [0.30, 0.25], drop: [0.50, 0.35], grow: [0.48, 0.37] };
    const EXPAND = { narrow: [0.48, 0.35], across: [0.48, 0.31], drop: [0.36, 0.30], grow: [0.38, 0.30] };
    const sp = {
      narrow: new DockSpring(0),
      across: new DockSpring(0),
      drop: new DockSpring(0),
      grow: new DockSpring(0),
      presence: new DockSpring(0),
      search: new DockSpring(0),
      press: new DockSpring(1), // 「下一节」按压（IosPressable 1.04）
      swipe: new DockSpring(0), // DockSwipe 上下拖的橡皮筋
    };
    const MORPH = ['narrow', 'across', 'drop', 'grow'];
    const squish = { sx: 1, sy: 1 };
    let accShown = false;
    let accDragging = false;
    let morphRaf = null;
    let lastTs = null;

    const kick = () => {
      if (morphRaf == null) {
        lastTs = null;
        morphRaf = requestAnimationFrame(tick);
      }
    };
    function tick(ts) {
      const dt = lastTs == null ? 1 / 60 : Math.min(0.05, (ts - lastTs) / 1000);
      lastTs = ts;
      Object.values(sp).forEach((s) => s.step(dt));
      layout();
      const moving = Object.values(sp).some((s) => s.active);
      morphRaf = moving ? requestAnimationFrame(tick) : null;
    }
    const spring = (key, target, tune, opts = {}) => {
      sp[key].to(target, tune, { ...opts, still });
      kick();
    };

    function layout() {
      const dp = env.dp();
      const px = (v) => `${(v * dp).toFixed(2)}px`;

      // 胶囊收成小圆：回弹时略缩过头；缩得快时被挤得略高，像一滴被捏扁的玻璃。
      const narrow = sp.narrow.value;
      const squeeze = still ? 0 : Math.min(0.06, (Math.abs(sp.narrow.velocity) * (FULL - H)) / 8000);
      capsule.style.width = px(clamp(FULL + (H - FULL) * narrow, H - 10, FULL + 12));
      capsule.style.transform = squeeze > 1e-4 ? `scale(${(1 - squeeze * 0.4).toFixed(4)}, ${(1 + squeeze).toFixed(4)})` : '';
      const isMini = stretched() || folded();
      const n = clamp(narrow, 0, 1);
      // 标签在 0.1～0.6 淡出，小圆图标在 0.45～0.75 接上。
      const icon = Math.round(clamp((n - 0.45) / 0.3, 0, 1) * 20) / 20;
      mini.style.visibility = isMini || n > 0.001 ? 'visible' : 'hidden';
      mini.style.pointerEvents = isMini && n > 0.98 ? 'auto' : 'none';
      mini.tabIndex = isMini ? 0 : -1;
      miniGlass?.setContentOpacity(icon);
      const miniIcon = mini.querySelector('.mini-icon');
      if (miniIcon) miniIcon.style.opacity = String(icon);
      tabsClip.style.opacity = String(clamp((0.6 - n) / 0.5, 0, 1));
      tabsClip.style.visibility = !isMini || n < 0.999 ? 'visible' : 'hidden';
      tabsClip.style.pointerEvents = isMini ? 'none' : '';
      dockTabs.forEach((t) => { t.tabIndex = isMini ? -1 : 0; });

      // 右侧同一块玻璃：平时是圆钮，AI 页向左拉长成输入框；拉得快时被拉得略扁。
      const s = sp.search.value;
      const stretch = still ? 0 : Math.min(0.05, (Math.abs(sp.search.velocity) * (FULL - H)) / 9000);
      actionHost.style.width = px(clamp(H + (FULL - H) * s, H - 6, FULL + 10));
      const sy = squish.sy * (1 - stretch);
      actionHost.style.transform = squish.sx !== 1 || Math.abs(sy - 1) > 1e-4
        ? `scale(${squish.sx.toFixed(4)}, ${sy.toFixed(4)})`
        : '';
      const iconOpacity = clamp(1 - s * 2.5, 0, 1);
      actionGlass?.setContentOpacity(iconOpacity);
      const actionIcon = actionHost.querySelector('.action-icon');
      if (actionIcon) actionIcon.style.opacity = String(iconOpacity);
      if (field) {
        const content = clamp((s - 0.35) / 0.4, 0, 1);
        field.style.opacity = String(content);
        field.style.visibility = content > 0 ? 'visible' : 'hidden';
      }

      // 「下一节」：收起时先收窄到两颗圆钮之间，再落进底栏、长到底栏的高度；出现时从底栏弹出来。
      if (accessory) {
        accessory.classList.toggle('is-shown', accShown);
        accessory.tabIndex = accShown && hasAccessory() ? 0 : -1;
        if (accShown) {
          const across = clamp(sp.across.value, -0.15, 1.1);
          const drop = clamp(sp.drop.value, -0.5, 1.3);
          const grow = clamp(sp.grow.value, -0.3, 1.2);
          const presence = clamp(sp.presence.value, 0, 1.1);
          const accStretch = still ? 0 : Math.min(0.07, (Math.abs(sp.drop.velocity) * LIFT) / 4200);
          const scale = (0.6 + 0.4 * presence) * sp.press.value;
          const sink = (1 - Math.min(1, presence)) * 22;
          accessory.style.left = px(INSET * across);
          accessory.style.right = px(INSET * across);
          accessory.style.top = px(-LIFT * (1 - drop) + sink);
          accessory.style.height = px(ACC_H + (H - ACC_H) * grow);
          accessory.style.opacity = String(clamp(presence * 1.4, 0, 1));
          accessory.style.transform = `scale(${((1 - accStretch * 0.5) * scale).toFixed(4)}, ${((1 + accStretch) * scale).toFixed(4)})`;
          accessory.style.pointerEvents = hasAccessory() ? '' : 'none';
          // 内容跟着 fold 形变：地点在前半程淡出，课名略放大，左边距多 2。
          const f = clamp(grow, 0, 1);
          const place = clamp(1 - f * 2, 0, 1);
          accessory.style.paddingLeft = px(14 + 2 * f);
          if (accName) accName.style.fontSize = px(14.5 + 0.5 * f);
          if (accDetail) {
            accDetail.style.opacity = String(place);
            accDetail.style.display = place > 0 ? '' : 'none';
          }
        }
      }

      // DockSwipe：整行带橡皮筋跟手，松手弹回。
      row.style.transform = Math.abs(sp.swipe.value) > 0.01 ? `translateY(${px(sp.swipe.value)})` : '';

      glasses().forEach((g) => g.invalidate());
    }

    /** didUpdateWidget：按当前状态给每根弹簧定终点。 */
    function syncDock() {
      if (!accDragging) {
        const fold = folded() ? 1 : 0;
        const narrow = stretched() || folded() ? 1 : 0;
        const tune = fold === 1 || narrow === 1 ? COLLAPSE : EXPAND;
        spring('narrow', narrow, tune.narrow);
        ['across', 'drop', 'grow'].forEach((k) => spring(k, fold, tune[k]));
      }
      const searching = stretched() ? 1 : 0;
      spring('search', searching, searching === 1 ? COLLAPSE.narrow : EXPAND.narrow);
      if (hasAccessory()) {
        accShown = true;
        spring('presence', 1, [0.46, 0.35]);
      } else if (accShown) {
        spring('presence', 0, [0.32, 0.25], {
          done: () => {
            if (!hasAccessory()) {
              accShown = false;
              layout();
            }
          },
        });
      }
      // 小圆显示当前标签。
      const tabIcon = TAB_ICONS[activeTab];
      if (miniGlass && miniGlass.items[0].icon !== tabIcon) miniGlass.setItems([{ icon: tabIcon, label: '' }]);
      const miniPath = mini.querySelector('.mini-icon path');
      if (miniPath && ICONS[tabIcon]) miniPath.setAttribute('d', ICONS[tabIcon]);
      mini.setAttribute('aria-label', `${TAB_NAMES[activeTab]}，展开标签栏`);
      // 小咕嘎坐在输入框上，输入框收回时跟着藏起来（PetPresence）。
      setPet(stretched() && !peekScreen);
      kick();
      layout();
    }

    let petHop = null;
    function setPet(visible) {
      if (!pet) return;
      const was = pet.classList.contains('is-shown');
      pet.classList.toggle('is-shown', visible);
      clearTimeout(petHop);
      if (visible && !was && !still) {
        pet.classList.remove('is-hop');
        // 出现后 200ms 蹦一下（GugaPet 的 initState）。
        petHop = setTimeout(() => {
          pet.classList.add('is-hop');
          pet.addEventListener('animationend', () => pet.classList.remove('is-hop'), { once: true });
        }, 200);
      }
    }

    let scrollTravel = 0;
    function foldDock(next) {
      scrollTravel = 0;
      if (next === collapsed) return;
      collapsed = next;
      syncDock();
      renderExtras();
    }

    function expandFromMini() {
      if (stretched()) {
        composerOpen = false;
        syncDock();
        updateAction(false);
        renderExtras();
      } else {
        foldDock(false);
      }
    }

    /* 往下滚收起、往回滚展开（schedule_page.dart dockScroll）：同一方向连续滚过 48 才收起，往回 28 就展开。
       截图画面不能真的滚，滚轮和触摸滑动在手机上照样算作滚动的方向；不拦截，网页照常滚。 */
    function feedScroll(deltaDp) {
      if (peekScreen || activeTab === 'ai' || deltaDp === 0) return;
      if (scrollTravel !== 0 && (deltaDp > 0) !== (scrollTravel > 0)) scrollTravel = 0;
      scrollTravel += deltaDp;
      if (scrollTravel >= 48) foldDock(true);
      else if (scrollTravel <= -28) foldDock(false);
    }
    /* 滚轮落在手机上只滚手机：网页不跟着走；画面是截图滚不动，就像滚到头那样带橡皮筋跟手、停下弹回。 */
    let pull = 0;
    let pullShown = 0;
    let pullVelocity = 0;
    let pullRaf = null;
    let pullIdle = null;
    let pullLast = null;
    const PULL_LIMIT = 26; // dp，最多被拽出这么远
    const showPull = () => {
      img.style.translate = Math.abs(pullShown) > 0.05 ? `0 ${(pullShown * env.dp()).toFixed(2)}px` : '';
    };
    const springBack = (ts) => {
      // 不过冲的弹簧（IosSpring.smooth：0.4s、回弹 0）把画面拉回原位。
      const dt = pullLast == null ? 1 / 60 : Math.min(0.05, (ts - pullLast) / 1000);
      pullLast = ts;
      const k = Math.pow((2 * Math.PI) / 0.4, 2);
      const c = (4 * Math.PI) / 0.4;
      for (let left = dt; left > 1e-9; left -= 1 / 480) {
        const h = Math.min(left, 1 / 480);
        pullVelocity += (-pullShown * k - pullVelocity * c) * h;
        pullShown += pullVelocity * h;
      }
      if (Math.abs(pullShown) < 0.05 && Math.abs(pullVelocity) < 0.5) {
        pullShown = 0;
        pullVelocity = 0;
        pullRaf = null;
      } else {
        pullRaf = requestAnimationFrame(springBack);
      }
      showPull();
    };
    phone.addEventListener('wheel', (e) => {
      if (revealing) return;
      e.preventDefault();
      const unit = e.deltaMode === 1 ? 16 : e.deltaMode === 2 ? phone.clientHeight : 1;
      const delta = (e.deltaY * unit) / env.dp();
      if (!e.target.closest('.inphone-dockrow')) feedScroll(delta);
      if (still) return;
      if (pullRaf != null) {
        cancelAnimationFrame(pullRaf);
        pullRaf = null;
        // 接着正在回弹的位置继续拽，不跳。
        const x = Math.abs(pullShown) / PULL_LIMIT;
        pull = Math.sign(pullShown) * (x < 1 ? (x / (1 - x)) * PULL_LIMIT / 0.55 : 0);
      }
      pull -= delta * 0.5;
      const r = (1 - 1 / ((Math.abs(pull) * 0.55) / PULL_LIMIT + 1)) * PULL_LIMIT;
      pullShown = Math.sign(pull) * r;
      pullVelocity = 0;
      showPull();
      clearTimeout(pullIdle);
      pullIdle = setTimeout(() => {
        pull = 0;
        pullLast = null;
        pullRaf = requestAnimationFrame(springBack);
      }, 90);
    }, { passive: false });
    let touchY = null;
    phone.addEventListener('touchstart', (e) => {
      touchY = e.target.closest('.inphone-dockrow') ? null : e.touches[0].clientY;
    }, { passive: true });
    phone.addEventListener('touchmove', (e) => {
      if (touchY == null) return;
      const y = e.touches[0].clientY;
      feedScroll((touchY - y) / env.dp());
      touchY = y;
    }, { passive: true });

    const velocityOf = (samples) => {
      if (samples.length < 2) return 0;
      const [t0, y0] = samples[0];
      const [t1, y1] = samples[samples.length - 1];
      return t1 > t0 ? (y1 - y0) / ((t1 - t0) / 1000) : 0;
    };

    /* 按住「下一节」上下拖：形变直接跟手，松手按位置和速度决定收起或展开；不拖只点就回到今天。 */
    const rubber = (x, limit) => (1 - 1 / ((x * 0.55) / limit + 1)) * limit;
    if (accessory) {
      let drag = null;
      accessory.addEventListener('pointerdown', (e) => {
        if (drag || !hasAccessory() || (e.pointerType === 'mouse' && e.button !== 0)) return;
        try { accessory.setPointerCapture(e.pointerId); } catch (_) { /* 合成事件没有真实指针 */ }
        drag = { id: e.pointerId, y: e.clientY, startY: e.clientY, moved: false, at: 0, samples: [] };
        spring('press', 1.04, [0.25, 0.15]);
      });
      accessory.addEventListener('pointermove', (e) => {
        if (!drag || e.pointerId !== drag.id) return;
        const dp = env.dp();
        if (!drag.moved) {
          if (Math.abs(e.clientY - drag.startY) / dp < 6) return;
          drag.moved = true;
          accDragging = true;
          drag.at = folded() ? 1 : 0;
          drag.y = e.clientY;
          MORPH.forEach((k) => { sp[k].active = false; sp[k].velocity = 0; });
        }
        drag.at += (e.clientY - drag.y) / dp / TRAVEL;
        drag.y = e.clientY;
        drag.samples.push([performance.now(), e.clientY / dp]);
        if (drag.samples.length > 6) drag.samples.shift();
        let f = drag.at;
        if (f < 0) f = -rubber(-f * TRAVEL, 22) / TRAVEL;
        if (f > 1) f = 1 + rubber((f - 1) * TRAVEL, 14) / TRAVEL;
        // 跟手时横向收窄比下落快，和弹簧走的先后一致。
        sp.across.value = f <= 0 || f >= 1 ? f : Math.min(1, f * 1.7);
        sp.drop.value = f;
        sp.grow.value = f;
        sp.narrow.value = f;
        MORPH.forEach((k) => { sp[k].target = null; });
        layout();
      });
      const end = (e, cancelled) => {
        if (!drag || e.pointerId !== drag.id) return;
        const d = drag;
        drag = null;
        spring('press', 1, [0.35, 0.25]);
        if (!d.moved) {
          if (!cancelled) selectTab('today');
          return;
        }
        accDragging = false;
        const velocity = velocityOf(d.samples) / TRAVEL;
        const projected = sp.drop.value + velocity * 0.16;
        const fold = projected > 0.5 ? 1 : 0;
        const tune = fold === 1 ? COLLAPSE : EXPAND;
        MORPH.forEach((k) => spring(k, fold, tune[k], { velocity }));
        if ((fold === 1) !== collapsed) {
          collapsed = fold === 1;
          scrollTravel = 0;
          renderExtras();
        }
      };
      accessory.addEventListener('pointerup', (e) => end(e, false));
      accessory.addEventListener('pointercancel', (e) => end(e, true));
      accessory.addEventListener('keydown', (e) => {
        if (e.key === 'Enter' || e.key === ' ') {
          e.preventDefault();
          selectTab('today');
        }
      });
    }

    /* 按住底栏上下拖（DockSwipe）：带 iOS 橡皮筋阻尼跟手，往上最多 36、往下只给 16，松手弹回；
       收起时往上拖过 24 或往上甩，就把底栏拉回来。AI 页拉长成输入框时不响应。 */
    {
      let swipe = null;
      const swipeRubber = (x) => {
        const limit = x < 0 ? 36 : 16;
        const r = (1 - 1 / ((Math.abs(x) * 0.55) / limit + 1)) * limit;
        return x < 0 ? -r : r;
      };
      row.addEventListener('pointerdown', (e) => {
        if (swipe || stretched() || e.target.closest('.inphone-accessory')) return;
        swipe = { id: e.pointerId, y: e.clientY, x: e.clientX, live: false, samples: [] };
      });
      row.addEventListener('pointermove', (e) => {
        if (!swipe || e.pointerId !== swipe.id) return;
        const dp = env.dp();
        const dy = (e.clientY - swipe.y) / dp;
        const dx = (e.clientX - swipe.x) / dp;
        if (!swipe.live) {
          if (Math.abs(dy) < 8 || Math.abs(dy) < Math.abs(dx)) return;
          swipe.live = true;
        }
        swipe.samples.push([performance.now(), e.clientY / dp]);
        if (swipe.samples.length > 6) swipe.samples.shift();
        if (!still) {
          sp.swipe.active = false;
          sp.swipe.value = swipeRubber(dy);
          sp.swipe.target = null;
          layout();
        }
        if (dy < -24 && collapsed) foldDock(false);
      });
      const end = (e) => {
        if (!swipe || e.pointerId !== swipe.id) return;
        const s = swipe;
        swipe = null;
        if (!s.live) return;
        if (velocityOf(s.samples) < -500 && collapsed) foldDock(false);
        spring('swipe', 0, [0.4, 0]);
      };
      row.addEventListener('pointerup', end);
      row.addEventListener('pointercancel', end);
    }

    /* ---------- 右下圆钮：换标签时先压扁、在最扁处换图标再回弹（_ActionButton.squish） ---------- */
    let shownAction = dockActionFor(activeTab, phoneTheme);
    let squishRaf = null;
    const actionPath = actionHost.querySelector('.action-icon path');
    function paintActionIcon(icon) {
      if (actionPath && ICONS[icon]) actionPath.setAttribute('d', ICONS[icon]);
      if (actionGlass && actionGlass.items[0].icon !== icon) actionGlass.setItems([{ icon, label: '' }]);
    }
    function updateAction(animate) {
      const next = dockActionFor(activeTab, phoneTheme);
      const from = shownAction.icon;
      shownAction = next;
      actionHost.setAttribute('aria-label', stretched() ? '输入消息（演示）' : next.label);
      if (activeTab === 'ai') actionHost.setAttribute('aria-expanded', String(stretched()));
      else actionHost.removeAttribute('aria-expanded');
      if (squishRaf != null) cancelAnimationFrame(squishRaf);
      squishRaf = null;
      if (!animate || still) {
        squish.sx = 1;
        squish.sy = 1;
        paintActionIcon(next.icon);
        layout();
        return;
      }
      const start = performance.now();
      const frame = (now) => {
        const t = Math.min(1, (now - start) / 460);
        if (t < 0.35) {
          const e = easeOut(t / 0.35);
          squish.sx = 1 - 0.16 * e;
          squish.sy = 1 + 0.08 * e;
        } else {
          const e = easeOutBack((t - 0.35) / 0.65);
          squish.sx = 0.84 + 0.16 * e;
          squish.sy = 1.08 - 0.08 * e;
        }
        if (t >= 1) {
          squish.sx = 1;
          squish.sy = 1;
        }
        paintActionIcon(t < 0.35 ? from : next.icon);
        layout();
        squishRaf = t < 1 ? requestAnimationFrame(frame) : null;
      };
      squishRaf = requestAnimationFrame(frame);
    }
    paintActionIcon(shownAction.icon);

    function runAction() {
      if (peekScreen) return;
      if (stretched()) {
        showToast('在 App 里，点这里就能问咕嘎 AI');
        return;
      }
      if (activeTab === 'ai') {
        composerOpen = true;
        syncDock();
        updateAction(false);
        renderExtras();
        return;
      }
      if (activeTab === 'settings') {
        revealTheme(phoneTheme === 'dark' ? 'light' : 'dark');
        return;
      }
      showToast(dockActionFor(activeTab, phoneTheme).toast);
    }
    actionHost.addEventListener('keydown', (e) => {
      if (e.key === 'Enter' || e.key === ' ') {
        e.preventDefault();
        runAction();
      }
    });
    mini.addEventListener('keydown', (e) => {
      if (e.key === 'Enter' || e.key === ' ') {
        e.preventDefault();
        expandFromMini();
      }
    });

    /* ---------- 换标签：新页面从切换方向滑进来（schedule_page.dart _TabEntrance，290ms easeOutCubic） ---------- */
    let entranceRaf = null;
    function playEntrance(direction) {
      if (entranceRaf != null) cancelAnimationFrame(entranceRaf);
      entranceRaf = null;
      if (still || !direction) {
        img.style.transform = '';
        return;
      }
      const start = performance.now();
      const frame = (now) => {
        const p = clamp((now - start) / 290, 0, 1);
        const t = Math.pow(1 - p, 3); // 1 - easeOutCubic(p)
        img.style.transform = t > 1e-4
          ? `translateX(${(direction * 38 * t * env.dp()).toFixed(2)}px) scale(${(1 - 0.025 * t).toFixed(4)})`
          : '';
        entranceRaf = p < 1 ? requestAnimationFrame(frame) : null;
      };
      frame(start);
    }

    /* ---------- 深浅色：从圆钮处揭开（lib/theme_reveal.dart，560ms easeInOutCubic） ---------- */
    async function revealTheme(next) {
      if (revealing || next === phoneTheme) return;
      if (still) {
        setPhoneTheme(next);
        return;
      }
      revealing = true;
      // 先定格旧画面：克隆整台手机盖在原位，玻璃画布换成同样内容的 2D 画布。
      const snap = phone.cloneNode(true);
      snap.removeAttribute('id');
      snap.querySelectorAll('[id]').forEach((el) => el.removeAttribute('id'));
      const live = phone.querySelectorAll('canvas');
      snap.querySelectorAll('canvas').forEach((c, i) => {
        const copy = document.createElement('canvas');
        copy.className = c.className;
        copy.width = live[i].width;
        copy.height = live[i].height;
        try { copy.getContext('2d').drawImage(live[i], 0, 0); } catch (_) { /* 画不出就留空 */ }
        c.replaceWith(copy);
      });
      snap.classList.add('theme-snapshot');
      snap.setAttribute('aria-hidden', 'true');
      Object.assign(snap.style, {
        position: 'absolute',
        left: `${phone.offsetLeft}px`,
        top: `${phone.offsetTop}px`,
        width: `${phone.offsetWidth}px`,
        height: `${phone.offsetHeight}px`,
        margin: '0',
        pointerEvents: 'none',
        zIndex: '20',
      });
      (phone.offsetParent || phone.parentElement).appendChild(snap);

      setPhoneTheme(next);
      try { await img.decode(); } catch (_) { /* 解码失败也照样揭开 */ }

      const [ax, ay] = env.offsetOf(actionHost);
      const cx = ax + actionHost.offsetWidth / 2;
      const cy = ay + actionHost.offsetHeight / 2;
      const w = phone.offsetWidth;
      const h = phone.offsetHeight;
      const far = Math.max(Math.hypot(cx, cy), Math.hypot(w - cx, cy), Math.hypot(cx, h - cy), Math.hypot(w - cx, h - cy));
      const start = performance.now();
      await new Promise((resolve) => {
        const frame = (now) => {
          const t = Math.min(1, (now - start) / 560);
          const r = far * easeInOutCubic(t);
          const mask = `radial-gradient(circle at ${cx}px ${cy}px, transparent ${r.toFixed(1)}px, #000 ${(r + 0.75).toFixed(1)}px)`;
          snap.style.webkitMaskImage = mask;
          snap.style.maskImage = mask;
          if (t < 1) requestAnimationFrame(frame);
          else resolve();
        };
        requestAnimationFrame(frame);
      });
      snap.remove();
      revealing = false;
    }

    function setPhoneTheme(next) {
      phoneTheme = next === 'dark' ? 'dark' : 'light';
      phone.setAttribute('data-phone-theme', phoneTheme);
      renderTheaterContent();
      updateAction(false);
    }

    /** 右侧说明区的按钮和提示（随底栏收展、AI 页状态变化）。 */
    function renderExtras() {
      if (extraActions) {
        extraActions.innerHTML = '';
        const ghost = (text, pressed, onClick) => {
          const btn = document.createElement('button');
          btn.type = 'button';
          btn.className = 'story-ghost-btn';
          if (pressed != null) btn.setAttribute('aria-pressed', String(pressed));
          btn.textContent = text;
          btn.addEventListener('click', onClick);
          extraActions.append(btn);
        };
        if (activeTab === 'ai') {
          const link = document.createElement('a');
          link.className = 'story-ghost-btn';
          link.href = '#learning';
          link.textContent = '看 AI 学习实例 ↓';
          extraActions.append(link);
        } else if (!peekScreen) {
          ghost(collapsed ? '展开底栏' : '收起底栏', collapsed, () => foldDock(!collapsed));
        }
        if (activeTab === 'week') {
          ghost(peekScreen === 'detail' ? '返回周课表' : '查看「课程详情」', peekScreen === 'detail', () => {
            peekScreen = peekScreen === 'detail' ? null : 'detail';
            renderTheaterContent();
            syncDock();
          });
        } else if (activeTab === 'settings') {
          ghost(phoneTheme === 'dark' ? '切回浅色' : '切换深色', null, () => revealTheme(phoneTheme === 'dark' ? 'light' : 'dark'));
        }
      }
      if (hint) {
        hint.textContent = activeTab !== 'ai' ? defaultHint : stretched()
          ? '点左侧 AI 圆钮，恢复四个标签'
          : '点右下角铅笔圆钮，展开输入框';
      }
      if (!note) return;
      if (peekScreen) {
        note.textContent = '当前在看课程详情，点底栏任意标签回到主页面。';
      } else if (activeTab === 'ai') {
        note.textContent = stretched()
          ? '这里演示输入框的展开和收起。在 App 里，点输入框的「＋」可以添加图片或课件。'
          : '切到 AI 后可以直接浏览对话，准备提问时再点右下角的铅笔。';
      } else if (collapsed) {
        note.textContent = '底栏已收起：点左边小圆、往回滚动，或把「下一节」往上拖都能展开。';
      } else if (activeTab === 'settings') {
        note.textContent = phoneTheme === 'dark'
          ? '点手机右下角的太阳圆钮，从圆钮处揭开浅色外观。'
          : '点手机右下角的月亮圆钮，从圆钮处揭开深色外观。';
      } else {
        note.textContent = '鼠标停在手机上往下滚动，底栏会收成小圆；往回滚就展开。';
      }
    }

    function renderTheaterContent() {
      const data = currentData();
      dockTabs.forEach((tab) => {
        const selected = tab.dataset.screen === activeTab;
        tab.setAttribute('aria-selected', String(selected));
        if (selected && panel) panel.setAttribute('aria-labelledby', tab.id);
      });

      const src = currentSrc();
      if (img.getAttribute('src') !== src) {
        img.src = src;
        img.addEventListener('load', refreshScene, { once: true });
      }
      img.alt = data.alt;
      phone.classList.toggle('is-peek', Boolean(peekScreen));
      phone.style.backgroundColor = PAGE_BG[activeTab][phoneTheme];
      refreshScene();

      if (heading) heading.textContent = data.heading;
      if (summary) summary.textContent = data.summary;
      if (points) {
        points.innerHTML = '';
        data.points.forEach(([title, desc]) => {
          const li = document.createElement('li');
          const strong = document.createElement('strong');
          strong.textContent = title;
          const span = document.createElement('span');
          span.textContent = desc;
          li.append(strong, span);
          points.append(li);
        });
      }
      renderExtras();
    }

    function selectTab(tabKey) {
      const idx = DOCK_SCREENS.indexOf(tabKey);
      if (idx < 0) return;
      const from = DOCK_SCREENS.indexOf(activeTab);
      if (tabKey === activeTab) {
        if (peekScreen) {
          peekScreen = null;
          renderTheaterContent();
          syncDock();
        }
        return;
      }
      activeTab = tabKey;
      peekScreen = null;
      collapsed = false;
      composerOpen = false;
      scrollTravel = 0;
      if (dockGlass) dockGlass.setSelected(idx);
      // 注意 LiquidGlassDynamics 里 tapTo 字段会盖住同名方法，这里用 releaseTo。
      else if (dockFluid) dockFluid.releaseTo(idx);
      renderTheaterContent();
      playEntrance(idx > from ? 1 : -1);
      syncDock();
      updateAction(true);
    }

    // 键盘：左右键在标签间移动。
    dockTabs.forEach((tab, idx) => {
      tab.addEventListener('keydown', (e) => {
        if (e.key === 'Enter' || e.key === ' ') {
          e.preventDefault();
          selectTab(tab.dataset.screen);
        } else if (e.key === 'ArrowRight' || e.key === 'ArrowLeft') {
          e.preventDefault();
          const step = e.key === 'ArrowRight' ? 1 : -1;
          const next = (idx + step + DOCK_SCREENS.length) % DOCK_SCREENS.length;
          dockTabs[next].focus();
          selectTab(DOCK_SCREENS[next]);
        }
      });
    });

    jumpToTheaterScreen = (screenKey) => {
      if (!DOCK_SCREENS.includes(screenKey)) return;
      selectTab(screenKey);
      const theaterEl = document.getElementById('theater');
      if (theaterEl) theaterEl.scrollIntoView({ behavior: still ? 'auto' : 'smooth' });
    };
    document.querySelectorAll('[data-jump-screen]').forEach((card) => {
      card.addEventListener('click', () => {
        const key = card.dataset.jumpScreen;
        if (key && jumpToTheaterScreen) jumpToTheaterScreen(key);
      });
    });

    setPhoneTheme('light');
    syncDock();
    dockFluid?.snapTo(0);
    window.addEventListener('resize', layout, { passive: true });
  }

  /* --------------------------------------------------------------------------
   * 4. Live 334-School Instant Search
   * -------------------------------------------------------------------------- */
  function initSchoolFinder() {
    const schools = Array.isArray(window.GUGA_SCHOOLS) ? window.GUGA_SCHOOLS : [];
    const input = document.getElementById('school-search-input');
    const filterBtns = Array.from(document.querySelectorAll('.filter-pill'));
    const listEl = document.getElementById('school-results');
    const hintEl = document.getElementById('school-count-hint');
    const statEl = document.getElementById('bento-school-count');
    if (!schools.length || !listEl) return;

    if (statEl) statEl.textContent = String(schools.length);

    let activeFamily = 'ALL';
    let query = '';

    function renderList() {
      const q = query.trim().toLowerCase();
      const matched = schools.filter((item) => {
        if (activeFamily !== 'ALL' && item.f !== activeFamily) return false;
        if (!q) return true;
        return (
          item.s.toLowerCase().includes(q) ||
          item.t.toLowerCase().includes(q) ||
          item.a.toLowerCase().includes(q) ||
          item.f.toLowerCase().includes(q)
        );
      });

      if (hintEl) {
        hintEl.textContent =
          q || activeFamily !== 'ALL'
            ? `找到 ${matched.length} 个匹配入口（共内置 ${schools.length} 个）`
            : `共内置 ${schools.length} 个学校教务入口`;
      }

      listEl.innerHTML = '';
      if (!matched.length) {
        const li = document.createElement('li');
        li.className = 'school-empty';
        li.textContent = `内置列表暂未收录「${query.trim()}」，别担心：在咕嘎里选择「用教务网址导入」，填入学校正方、强智、青果或乘方教务登录页同样可以直接导入。`;
        listEl.append(li);
        return;
      }

      const visible = matched.slice(0, 12);
      const frag = document.createDocumentFragment();
      visible.forEach((item) => {
        const li = document.createElement('li');
        li.className = 'school-item';

        const main = document.createElement('div');
        main.className = 'school-item-main';

        const name = document.createElement('span');
        name.className = 'school-item-name';
        name.textContent = item.s;

        const title = document.createElement('span');
        title.className = 'school-item-title';
        title.textContent = item.a ? `${item.t}（${item.a}）` : item.t;

        main.append(name, title);

        const tag = document.createElement('span');
        tag.className = 'school-family-tag';
        tag.textContent = item.f;

        li.append(main, tag);
        frag.append(li);
      });

      if (matched.length > visible.length) {
        const more = document.createElement('li');
        more.className = 'school-empty';
        more.textContent = `已展示前 ${visible.length} 项，输入更具体的学校名可快速定位。`;
        frag.append(more);
      }

      listEl.append(frag);
    }

    if (input) {
      input.addEventListener('input', () => {
        query = input.value;
        renderList();
      });
    }

    filterBtns.forEach((btn) => {
      btn.addEventListener('click', () => {
        activeFamily = btn.dataset.family || 'ALL';
        filterBtns.forEach((b) => b.setAttribute('aria-pressed', String(b === btn)));
        renderList();
      });
    });

    renderList();
  }

  /* --------------------------------------------------------------------------
   * 5. Auto-Fetch Latest Release & Split Download Button (Default Gitee + Dropdown)
   * -------------------------------------------------------------------------- */
  let currentMirror = 'https://ghfast.top/';
  let releaseFeeds = null;
  const releaseOptions = document.getElementById('release-options');

  function formatBytes(bytes) {
    if (typeof bytes !== 'number' || Number.isNaN(bytes) || bytes <= 0) return '';
    if (bytes < 1024) return `${bytes} B`;
    const kb = bytes / 1024;
    if (kb < 1024) return `${kb.toFixed(kb < 10 ? 1 : 0)} KB`;
    return `${(kb / 1024).toFixed(1)} MB`;
  }

  function formatDate(iso) {
    if (!iso) return '';
    const d = new Date(iso);
    if (Number.isNaN(d.getTime())) return '';
    const y = d.getFullYear();
    const m = String(d.getMonth() + 1).padStart(2, '0');
    const day = String(d.getDate()).padStart(2, '0');
    return `${y}-${m}-${day}`;
  }

  function normalizeMirrorPrefix(raw) {
    const trimmed = String(raw || '').trim();
    if (!trimmed) return '';
    return trimmed.endsWith('/') ? trimmed : `${trimmed}/`;
  }

  function mirrorDisplayName() {
    const clean = normalizeMirrorPrefix(currentMirror)
      .replace(/^https?:\/\//i, '')
      .replace(/\/$/, '');
    return clean || '自定义镜像';
  }

  function toMirrorUrl(githubUrl) {
    if (!githubUrl) return '';
    const prefix = normalizeMirrorPrefix(currentMirror);
    return prefix ? `${prefix}${githubUrl}` : githubUrl;
  }

  async function fetchJsonWithTimeout(url, headers = {}) {
    const controller = new AbortController();
    const timer = window.setTimeout(() => controller.abort(), CONFIG.timeoutMs);
    try {
      const res = await fetch(url, { headers, signal: controller.signal });
      if (!res.ok) throw new Error(`HTTP ${res.status}`);
      return await res.json();
    } finally {
      window.clearTimeout(timer);
    }
  }

  function closeAllSplitMenus(exceptMenu = null) {
    document.querySelectorAll('.split-menu').forEach((menu) => {
      if (menu !== exceptMenu) {
        menu.hidden = true;
        const toggle = menu.parentElement?.querySelector('.split-toggle');
        if (toggle) toggle.setAttribute('aria-expanded', 'false');
      }
    });
  }

  async function copyUrlToClipboard(url, label) {
    try {
      await navigator.clipboard.writeText(url);
      showToast(`已复制${label}`);
    } catch (_) {
      window.prompt('复制以下下载地址：', url);
    }
  }

  function buildSplitDownloadButton({ isPrimary, mainLabel, mainHref, menuItems }) {
    const wrap = document.createElement('div');
    wrap.className = 'split-wrap';

    const group = document.createElement('div');
    group.className = `split-group ${isPrimary ? 'split-group--primary' : 'split-group--secondary'}`;

    const mainLink = document.createElement('a');
    mainLink.className = 'split-main';
    mainLink.href = mainHref;
    mainLink.target = '_blank';
    mainLink.rel = 'noopener noreferrer';
    mainLink.textContent = mainLabel;

    const toggle = document.createElement('button');
    toggle.type = 'button';
    toggle.className = 'split-toggle';
    toggle.setAttribute('aria-haspopup', 'menu');
    toggle.setAttribute('aria-expanded', 'false');
    toggle.setAttribute('aria-label', '展开其他下载渠道');
    toggle.innerHTML =
      '<svg class="split-chevron" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.4" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="m6 9 6 6 6-6"></path></svg>';

    group.append(mainLink, toggle);

    const menu = document.createElement('div');
    menu.className = 'split-menu';
    menu.setAttribute('role', 'menu');
    menu.hidden = true;

    function setMenuText(element, item) {
      for (const key of ['title', 'sub']) {
        const span = document.createElement('span');
        span.className = 'split-menu-' + key;
        span.textContent = item[key];
        element.append(span);
      }
    }

    menuItems.forEach((item) => {
      if (item.divider) {
        const div = document.createElement('div');
        div.className = 'split-menu-divider';
        menu.append(div);
        return;
      }

      if (item.action === 'copy') {
        const btn = document.createElement('button');
        btn.type = 'button';
        btn.className = 'split-menu-item';
        btn.setAttribute('role', 'menuitem');
        setMenuText(btn, item);
        btn.addEventListener('click', () => {
          closeAllSplitMenus();
          copyUrlToClipboard(item.url, item.copyLabel || '下载链接');
        });
        menu.append(btn);
      } else {
        const a = document.createElement('a');
        a.className = 'split-menu-item';
        a.setAttribute('role', 'menuitem');
        a.href = item.href;
        a.target = '_blank';
        a.rel = 'noopener noreferrer';
        setMenuText(a, item);
        a.addEventListener('click', () => closeAllSplitMenus());
        menu.append(a);
      }
    });

    toggle.addEventListener('click', (e) => {
      e.stopPropagation();
      const willOpen = menu.hidden;
      closeAllSplitMenus(menu);
      menu.hidden = !willOpen;
      toggle.setAttribute('aria-expanded', String(willOpen));
    });

    wrap.append(group, menu);
    return wrap;
  }

  function renderDownloadState() {
    if (!releaseFeeds) return;
    const channel = releaseOptions.querySelector('input[name="channel"]:checked').value;
    const edition = releaseOptions.querySelector('input[name="edition"]:checked').value;
    const channelName = channel === 'preview' ? '预览版' : '正式版';
    const editionName = edition === 'full' ? '完整版' : '应用商店版';
    const state = selectGugaRelease(releaseFeeds, channel, edition);
    const label = channelName + ' · ' + editionName;
    const status = state ? label : Object.keys(releaseFeeds).length
      ? '暂未找到' + channelName + '，请查看发行页'
      : '版本查询失败，请查看发行页';
    const available = ['arm64', 'universal', 'ios'].some(key => state?.files[key]);
    document.getElementById('hero-version').textContent = state?.tag || channelName;
    document.getElementById('hero-release-status').textContent =
      state && !available ? label + '暂无安装包'
        : state ? '最新' + channelName + (state.date ? ' · ' + formatDate(state.date) : '') : status;
    document.getElementById('dl-version').textContent = state?.tag || channelName;
    document.getElementById('dl-date').textContent = state?.date ? '发布于 ' + formatDate(state.date) : '';
    document.getElementById('dl-source').textContent = state && !available
      ? label + '暂无安装包，请尝试其他组合或查看发行页。' : status;
    document.getElementById('release-notes-body').textContent = state?.notes || '请前往发行页查看更新说明。';
    document.getElementById('package-list').hidden = !available;
    document.querySelector('.mirror-settings').hidden = !available ||
      !Object.values(state.files).some(files => files.GitHub);

    for (const key of ['arm64', 'universal', 'ios', 'sums']) {
      const file = document.getElementById('file-' + key);
      const links = document.getElementById('links-' + key);
      links.replaceChildren();
      const { GitHub: github, Gitee: gitee } = state?.files[key] || {};
      const asset = gitee || github;
      const size = formatBytes(asset?.size);
      file.textContent = asset ? asset.name + (size ? ' (' + size + ')' : '') : '当前版本未提供此文件';
      if (!asset || !available) continue;

      const menuItems = [];
      if (gitee) {
        menuItems.push({ title: 'Gitee 下载', sub: 'Gitee 文件直链', href: gitee.browser_download_url });
      }
      if (github) {
        menuItems.push(
          { title: 'GitHub 官方原链', sub: '直接下载发布附件', href: github.browser_download_url },
          { title: 'GitHub 镜像（' + mirrorDisplayName() + '）', sub: '通过所选第三方镜像下载',
            href: toMirrorUrl(github.browser_download_url) }
        );
      }
      menuItems.push({ divider: true }, {
        action: 'copy', title: '复制下载直链', sub: '复制当前文件的原始地址',
        url: asset.browser_download_url, copyLabel: '下载直链',
      });
      links.append(buildSplitDownloadButton({
        isPrimary: key === 'arm64',
        mainLabel: gitee ? 'Gitee 下载' : 'GitHub 下载',
        mainHref: asset.browser_download_url,
        menuItems,
      }));
    }
  }

  async function loadLatestReleases(isManual = false) {
    const refreshBtn = document.getElementById('refresh-release-btn');
    const dlSource = document.getElementById('dl-source');
    if (refreshBtn) refreshBtn.disabled = true;
    if (dlSource) dlSource.textContent = '数据源：正在并发查询 Gitee 与 GitHub';

    const giteeUrl = `https://gitee.com/api/v5/repos/${CONFIG.giteeRepo}/releases?page=1&per_page=30&direction=desc`;
    const githubUrl = `https://api.github.com/repos/${CONFIG.githubRepo}/releases?per_page=30`;

    const [giteeRes, githubRes] = await Promise.allSettled([
      fetchJsonWithTimeout(giteeUrl, { Accept: 'application/json' }),
      fetchJsonWithTimeout(githubUrl, { Accept: 'application/vnd.github+json' }),
    ]);

    const feeds = {};
    if (githubRes.status === 'fulfilled' && Array.isArray(githubRes.value)) feeds.GitHub = githubRes.value;
    if (giteeRes.status === 'fulfilled' && Array.isArray(giteeRes.value)) feeds.Gitee = giteeRes.value;
    releaseFeeds = feeds;
    releaseOptions.hidden = false;
    renderDownloadState();
    if (isManual) showToast(Object.keys(feeds).length ? '已刷新发布信息' : '暂时无法获取发布信息');
    if (refreshBtn) refreshBtn.disabled = false;
  }

  function initMirrorControls() {
    const chips = Array.from(document.querySelectorAll('.mirror-chip'));
    const customInput = document.getElementById('custom-mirror-input');
    const refreshBtn = document.getElementById('refresh-release-btn');

    releaseOptions.addEventListener('change', renderDownloadState);

    chips.forEach((chip) => {
      chip.addEventListener('click', () => {
        currentMirror = chip.dataset.mirror || '';
        chips.forEach((c) => c.setAttribute('aria-pressed', String(c === chip)));
        if (customInput) customInput.value = '';
        renderDownloadState();
        showToast(`镜像已切换为 ${mirrorDisplayName()}`);
      });
    });

    if (customInput) {
      customInput.addEventListener('input', () => {
        const val = customInput.value.trim();
        const custom = val && customInput.validity.valid;
        currentMirror = custom ? val : chips[0].dataset.mirror;
        chips.forEach((c) => c.setAttribute('aria-pressed', String(!custom && c === chips[0])));
        renderDownloadState();
      });
    }

    if (refreshBtn) {
      refreshBtn.addEventListener('click', () => {
        loadLatestReleases(true);
      });
    }

    document.addEventListener('click', (e) => {
      if (!e.target.closest('.split-wrap')) {
        closeAllSplitMenus();
      }
    });

    document.addEventListener('keydown', (e) => {
      if (e.key === 'Escape') {
        closeAllSplitMenus();
      }
    });
  }

  /* --------------------------------------------------------------------------
   * 2b. Soft-Body Elastic Collision Color Orbs (Orb-to-Orb Bounce + Mouse Billiard Push)
   * -------------------------------------------------------------------------- */
  function createOrbField(section, orbSpecs, cursorEl) {
    if (!section || REDUCED_MOTION) return;

    const initRect = section.getBoundingClientRect();
    let width = Math.max(320, initRect.width || window.innerWidth);
    let height = Math.max(360, initRect.height || 680);

    const orbs = orbSpecs
      .map((spec) => {
        const el = section.querySelector(`[data-orb="${spec.id}"]`);
        if (!el) return null;
        const size = el.offsetWidth || spec.size || 420;
        const radius = size / 2;
        return {
          ...spec,
          el,
          size,
          radius,
          colR: radius * 0.62,
          mass: (radius / 200) * (radius / 200),
          x: width * spec.rx,
          y: height * spec.ry,
          vx: spec.vx,
          vy: spec.vy,
          squash: 0,
          squashAngle: 0,
        };
      })
      .filter(Boolean);

    if (!orbs.length) return;

    let pointerActive = false;
    let pointerX = width * 0.5;
    let pointerY = height * 0.5;
    let prevPointerX = pointerX;
    let prevPointerY = pointerY;
    let pointerVx = 0;
    let pointerVy = 0;
    let cursorX = pointerX;
    let cursorY = pointerY;
    let pulse = 0;
    let isVisible = true;
    let rafId = null;
    let lastTs = null;
    let time = 0;

    section.addEventListener('pointerenter', (e) => {
      const rect = section.getBoundingClientRect();
      pointerX = e.clientX - rect.left;
      pointerY = e.clientY - rect.top;
      prevPointerX = pointerX;
      prevPointerY = pointerY;
      if (!pointerActive) {
        cursorX = pointerX;
        cursorY = pointerY;
      }
      pointerActive = true;
      if (cursorEl) cursorEl.classList.add('is-active');
    });

    section.addEventListener('pointermove', (e) => {
      const rect = section.getBoundingClientRect();
      pointerX = e.clientX - rect.left;
      pointerY = e.clientY - rect.top;
      pointerActive = true;
      if (cursorEl) cursorEl.classList.add('is-active');
    });

    section.addEventListener('pointerleave', () => {
      pointerActive = false;
      pointerVx = 0;
      pointerVy = 0;
      if (cursorEl) cursorEl.classList.remove('is-active');
    });

    section.addEventListener('pointerdown', (e) => {
      const rect = section.getBoundingClientRect();
      const cx = e.clientX - rect.left;
      const cy = e.clientY - rect.top;
      pulse = 1;
      orbs.forEach((orb) => {
        const dx = orb.x - cx;
        const dy = orb.y - cy;
        const dist = Math.hypot(dx, dy) || 1;
        if (dist < 560) {
          const boost = (1 - dist / 560) * 260;
          orb.vx += (dx / dist) * boost;
          orb.vy += (dy / dist) * boost;
          orb.squash = Math.min(0.28, orb.squash + 0.16);
          orb.squashAngle = Math.atan2(dy, dx);
        }
      });
    });

    function tick(ts) {
      if (!isVisible) {
        rafId = null;
        lastTs = null;
        return;
      }
      const dt = lastTs == null ? 1 / 60 : Math.min(0.04, (ts - lastTs) / 1000);
      lastTs = ts;
      time += dt;
      pulse = Math.max(0, pulse - dt * 1.6);

      const rect = section.getBoundingClientRect();
      width = Math.max(320, rect.width);
      height = Math.max(360, rect.height);

      // Compute smoothed pointer velocity
      if (pointerActive && dt > 0.001) {
        const rawVx = (pointerX - prevPointerX) / dt;
        const rawVy = (pointerY - prevPointerY) / dt;
        pointerVx = pointerVx * 0.6 + Math.max(-1400, Math.min(1400, rawVx)) * 0.4;
        pointerVy = pointerVy * 0.6 + Math.max(-1400, Math.min(1400, rawVy)) * 0.4;
        prevPointerX = pointerX;
        prevPointerY = pointerY;
      }

      // Floating cursor aura orb
      if (cursorEl) {
        const ease = 1 - Math.exp(-9 * dt);
        cursorX += (pointerX - cursorX) * ease;
        cursorY += (pointerY - cursorY) * ease;
        const cSpeed = Math.hypot(pointerVx, pointerVy);
        const cAngle = Math.atan2(pointerVy, pointerVx);
        const cStretch = Math.min(0.24, cSpeed / 2400);
        const cw = cursorEl.offsetWidth || 300;
        const ch = cursorEl.offsetHeight || 300;
        const bloom = 1 + pulse * 0.24;
        cursorEl.style.transform = `translate3d(${(cursorX - cw / 2).toFixed(1)}px, ${(cursorY - ch / 2).toFixed(1)}px, 0) rotate(${cAngle.toFixed(3)}rad) scaleX(${((1 + cStretch) * bloom).toFixed(3)}) scaleY(${((1 - cStretch * 0.42) * bloom).toFixed(3)})`;
      }

      // 1) Integrate orb positions, gentle drag, cruising speed floor, wall bounce & mouse push
      const minSpeed = 52;
      const maxSpeed = 340;
      const pointerRadius = 155;

      orbs.forEach((orb) => {
        // Mouse elastic bumper interaction
        if (pointerActive) {
          const dx = orb.x - pointerX;
          const dy = orb.y - pointerY;
          const dist = Math.hypot(dx, dy) || 1;
          const touchDist = orb.colR + pointerRadius;
          if (dist < touchDist) {
            const nx = dx / dist;
            const ny = dy / dist;
            const overlap = (touchDist - dist) / touchDist;
            const push = (420 * overlap + Math.hypot(pointerVx, pointerVy) * 0.22) * dt;
            orb.vx += nx * push + pointerVx * overlap * 0.14 * dt * 8;
            orb.vy += ny * push + pointerVy * overlap * 0.14 * dt * 8;
            orb.squash = Math.min(0.26, Math.max(orb.squash, overlap * 0.24));
            orb.squashAngle = Math.atan2(ny, nx);
          }
        }

        // Gentle drag toward comfortable cruising speed
        const speed = Math.hypot(orb.vx, orb.vy) || 1;
        if (speed > 125) {
          const damp = Math.exp(-1.15 * dt);
          orb.vx *= damp;
          orb.vy *= damp;
        } else if (speed < minSpeed) {
          const boost = (minSpeed / speed - 1) * Math.min(1, dt * 2.4) + 1;
          orb.vx *= boost;
          orb.vy *= boost;
        }
        if (speed > maxSpeed) {
          orb.vx = (orb.vx / speed) * maxSpeed;
          orb.vy = (orb.vy / speed) * maxSpeed;
        }

        orb.x += orb.vx * dt;
        orb.y += orb.vy * dt;

        // Soft viewport wall bounce across full width & height
        const padX = orb.radius * 0.28;
        const padY = orb.radius * 0.22;
        if (orb.x < padX) {
          orb.x = padX;
          orb.vx = Math.abs(orb.vx) * 0.94;
          orb.squash = Math.min(0.22, orb.squash + 0.12);
          orb.squashAngle = 0;
        } else if (orb.x > width - padX) {
          orb.x = width - padX;
          orb.vx = -Math.abs(orb.vx) * 0.94;
          orb.squash = Math.min(0.22, orb.squash + 0.12);
          orb.squashAngle = 0;
        }

        if (orb.y < padY) {
          orb.y = padY;
          orb.vy = Math.abs(orb.vy) * 0.94;
          orb.squash = Math.min(0.22, orb.squash + 0.12);
          orb.squashAngle = Math.PI / 2;
        } else if (orb.y > height - padY) {
          orb.y = height - padY;
          orb.vy = -Math.abs(orb.vy) * 0.94;
          orb.squash = Math.min(0.22, orb.squash + 0.12);
          orb.squashAngle = Math.PI / 2;
        }

        // Relax squash smoothly
        orb.squash *= Math.exp(-5.2 * dt);
      });

      // 2) Pairwise Elastic Orb-to-Orb Collision (Kiss, Squash & Bounce Apart!)
      for (let i = 0; i < orbs.length; i += 1) {
        for (let j = i + 1; j < orbs.length; j += 1) {
          const a = orbs[i];
          const b = orbs[j];
          const dx = b.x - a.x;
          const dy = b.y - a.y;
          const dist = Math.hypot(dx, dy) || 0.001;
          const minDist = a.colR + b.colR;

          if (dist < minDist) {
            const nx = dx / dist;
            const ny = dy / dist;
            const overlap = minDist - dist;

            // Separate orbs proportional to inverse mass
            const totalInvMass = 1 / a.mass + 1 / b.mass;
            const sepA = (overlap * (1 / a.mass)) / totalInvMass;
            const sepB = (overlap * (1 / b.mass)) / totalInvMass;
            a.x -= nx * sepA * 0.55;
            a.y -= ny * sepA * 0.55;
            b.x += nx * sepB * 0.55;
            b.y += ny * sepB * 0.55;

            // Relative velocity along collision normal
            const rvx = b.vx - a.vx;
            const rvy = b.vy - a.vy;
            const velAlongNormal = rvx * nx + rvy * ny;

            if (velAlongNormal < 0) {
              const restitution = 0.96;
              const impulse = (-(1 + restitution) * velAlongNormal) / totalInvMass;
              a.vx -= (impulse / a.mass) * nx;
              a.vy -= (impulse / a.mass) * ny;
              b.vx += (impulse / b.mass) * nx;
              b.vy += (impulse / b.mass) * ny;

              // Trigger soft-body squash on both colliding orbs
              const impact = Math.min(0.26, Math.abs(velAlongNormal) / 360 + 0.1);
              const angle = Math.atan2(ny, nx);
              a.squash = Math.max(a.squash, impact);
              a.squashAngle = angle;
              b.squash = Math.max(b.squash, impact);
              b.squashAngle = angle;
            }
          }
        }
      }

      // 3) Render GPU transforms
      orbs.forEach((orb) => {
        const breath = 1 + Math.sin(time * orb.bs + orb.phase) * 0.05;
        const sx = breath * (1 - orb.squash * 0.55);
        const sy = breath * (1 + orb.squash * 0.45);
        const tx = orb.x - orb.radius;
        const ty = orb.y - orb.radius;
        orb.el.style.transform = `translate3d(${tx.toFixed(1)}px, ${ty.toFixed(1)}px, 0) rotate(${orb.squashAngle.toFixed(3)}rad) scaleX(${sx.toFixed(3)}) scaleY(${sy.toFixed(3)})`;
      });

      rafId = window.requestAnimationFrame(tick);
    }

    function start() {
      if (rafId == null && isVisible) {
        lastTs = null;
        rafId = window.requestAnimationFrame(tick);
      }
    }

    if ('IntersectionObserver' in window) {
      const io = new IntersectionObserver(
        (entries) => {
          isVisible = entries[0]?.isIntersecting ?? true;
          if (isVisible) start();
        },
        { rootMargin: '120px 0px' }
      );
      io.observe(section);
    }
    start();
  }

  function initAmbientOrbs() {
    createOrbField(
      document.getElementById('hero-section'),
      [
        { id: 'hero-rose', rx: 0.2, ry: 0.28, vx: 82, vy: 54, phase: 0.4, bs: 0.6 },
        { id: 'hero-azure', rx: 0.78, ry: 0.3, vx: -78, vy: 62, phase: 2.1, bs: 0.52 },
        { id: 'hero-peach', rx: 0.26, ry: 0.76, vx: 72, vy: -64, phase: 3.8, bs: 0.65 },
        { id: 'hero-mint', rx: 0.74, ry: 0.74, vx: -86, vy: -52, phase: 5.0, bs: 0.58 },
      ],
      document.querySelector('[data-cursor-orb="hero"]')
    );

    createOrbField(
      document.getElementById('theater'),
      [
        { id: 'dark-a', rx: 0.22, ry: 0.32, vx: 76, vy: 58, phase: 0.9, bs: 0.48 },
        { id: 'dark-b', rx: 0.78, ry: 0.68, vx: -84, vy: -54, phase: 2.6, bs: 0.55 },
        { id: 'dark-c', rx: 0.52, ry: 0.24, vx: -62, vy: 74, phase: 4.3, bs: 0.62 },
      ],
      document.querySelector('[data-cursor-orb="theater"]')
    );
  }

  /* --------------------------------------------------------------------------
   * 8. AI 场景与杠杆图解
   * -------------------------------------------------------------------------- */
  function initStudyScenes() {
    const picker = document.querySelector('.study-picker');
    if (!picker) return;
    const scenes = Array.from(document.querySelectorAll('#learning [data-scene]'));
    function loadSceneImages(scene) {
      // Hidden panels can leave native lazy images pending after a tab switch.
      scene.querySelectorAll('img').forEach((image) => { image.loading = 'eager'; });
    }
    function selectScene(selected) {
      loadSceneImages(selected);
      scenes.forEach((scene, index) => {
        scene.hidden = scene !== selected;
        picker.children[index].setAttribute('aria-pressed', String(!scene.hidden));
      });
    }
    scenes.forEach((scene) => {
      const button = document.createElement('button');
      button.type = 'button';
      button.textContent = scene.dataset.scene;
      button.setAttribute('aria-controls', scene.id);
      button.addEventListener('click', () => selectScene(scene));
      picker.append(button);
    });
    selectScene(scenes[0]);
    picker.hidden = false;

    // Start nearby panels before the user selects them, including on browsers
    // that do not resume native lazy loading when a hidden panel is revealed.
    if ('IntersectionObserver' in window) {
      const observer = new IntersectionObserver((entries) => {
        if (!entries.some((entry) => entry.isIntersecting)) return;
        scenes.forEach(loadSceneImages);
        observer.disconnect();
      }, { rootMargin: '800px 0px' });
      observer.observe(picker.closest('section'));
    } else {
      scenes.forEach(loadSceneImages);
    }
  }

  function initStudyDemo() {
    const f1Input = document.getElementById('demo-f1');
    const l1Input = document.getElementById('demo-l1');
    const l2Input = document.getElementById('demo-l2');
    if (!f1Input || !l1Input || !l2Input) return;

    const f1Val = document.getElementById('demo-f1-val');
    const l1Val = document.getElementById('demo-l1-val');
    const l2Val = document.getElementById('demo-l2-val');
    const torqueEl = document.getElementById('demo-torque');
    const f2El = document.getElementById('demo-f2');
    const explanation = document.getElementById('demo-explanation');
    const formulaEl = document.getElementById('demo-lever-formula');
    const leftStem = document.getElementById('demo-left-stem');
    const leftHead = document.getElementById('demo-left-head');
    const leftLabel = document.getElementById('demo-left-label');
    const rightStem = document.getElementById('demo-right-stem');
    const rightHead = document.getElementById('demo-right-head');
    const rightLabel = document.getElementById('demo-right-label');

    function sync() {
      const f1 = Number(f1Input.value);
      const l1 = Number(l1Input.value);
      const l2 = Number(l2Input.value);
      const torque = f1 * l1;
      const f2 = torque / l2;
      const relation = l2 === l1 ? '两边力臂相等，所以用力相同。'
        : l2 > l1 ? '右侧力臂更长，所以用力更小。' : '右侧力臂更短，所以要用更大的力。';
      explanation.textContent = `左侧力矩是 ${f1} × ${l1.toFixed(1)} = ${torque.toFixed(1)} N·m。要平衡，右侧力矩也得一样。除以右侧力臂 ${l2.toFixed(1)} m，得到约 ${f2.toFixed(1)} N。${relation}`;

      if (f1Val) f1Val.textContent = `${f1} N`;
      if (l1Val) l1Val.textContent = `${l1.toFixed(1)} m`;
      if (l2Val) l2Val.textContent = `${l2.toFixed(1)} m`;
      if (torqueEl) torqueEl.textContent = `${torque.toFixed(1)} N·m`;
      if (f2El) f2El.textContent = `${f2.toFixed(1)} N`;
      if (formulaEl) formulaEl.textContent = `F₂ = ${f1} × ${l1.toFixed(1)} / ${l2.toFixed(1)} = ${f2.toFixed(1)} N`;

      const lx = Math.round(170 - l1 * 32);
      const rx = Math.round(170 + l2 * 32);
      const ly1 = Math.max(18, Math.round(52 - f1 * 0.62));
      const ry1 = Math.max(18, Math.round(52 - Math.min(55, f2) * 0.62));

      if (leftStem) {
        leftStem.setAttribute('x1', String(lx));
        leftStem.setAttribute('x2', String(lx));
        leftStem.setAttribute('y1', String(ly1));
      }
      if (leftHead) leftHead.setAttribute('points', `${lx - 5},56 ${lx},66 ${lx + 5},56`);
      if (leftLabel) {
        leftLabel.setAttribute('x', String(lx));
        leftLabel.setAttribute('y', String(ly1 - 5));
        leftLabel.textContent = `${f1} N`;
      }

      if (rightStem) {
        rightStem.setAttribute('x1', String(rx));
        rightStem.setAttribute('x2', String(rx));
        rightStem.setAttribute('y1', String(ry1));
      }
      if (rightHead) rightHead.setAttribute('points', `${rx - 5},56 ${rx},66 ${rx + 5},56`);
      if (rightLabel) {
        rightLabel.setAttribute('x', String(rx));
        rightLabel.setAttribute('y', String(ry1 - 5));
        rightLabel.textContent = `${f2.toFixed(1)} N`;
      }
    }

    [f1Input, l1Input, l2Input].forEach((el) => el.addEventListener('input', sync));
    sync();
  }

  initScrollChoreography();
  initCollapsibleHeader();
  initHeroCardSwap();
  initPointerEffects();
  initAmbientOrbs();
  initSoftSnap();
  initTheater();
  initStudyScenes();
  initStudyDemo();
  initSchoolFinder();
  initMirrorControls();
  loadLatestReleases(false);
})();
