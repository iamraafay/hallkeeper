'use strict'
const $ = id => document.getElementById(id)
const sleep = ms => new Promise(done => setTimeout(done, ms))

let mac = null        // What the Mac last said.
let lastSeen = null   // When it said so.
let chosen = null     // The simulator on screen.
let mode = 'opening'  // 'opening', 'pair', 'lost' or 'ready'
let note = null       // The answer to the last button.

// Asking the Mac

class Unpaired extends Error {}

/** `patience` is how long to wait for an answer, in milliseconds. */
async function ask(what, body, patience) {
  const answer = await fetch('/hallkeeper/' + what, {
    method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(body),
    signal: patience ? AbortSignal.timeout(patience) : undefined, cache: 'no-store',
  })
  if (answer.status === 401) { unpaired(); throw new Unpaired() }
  return answer
}

/** For everything that changes something. Returns what went wrong, or null. */
async function act(what, body, patience) {
  // After a rest, such as in the background, the Mac would call the page's last look at it too old.
  if (Date.now() - lastSeen > 4000) await refresh()
  try { return (await (await ask(what, { beat: mac?.beat, ...body }, patience)).json()).problem ?? null } catch (error) {
    return error instanceof Unpaired ? null : 'Your Mac didn’t answer, so this may not have been done.'
  }
}

let refreshing = null
function refresh(isFirst) {
  return refreshing ??= (async () => {
    try {
      const answer = await ask('state', isFirst ? {} : { beat: 0 }, 3000)
      if (!answer.ok) throw new Error('no answer')
      mac = await answer.json()
      lastSeen = new Date()
      misses = 0
      if (mode !== 'pair') ready()
    } catch (error) {
      // One miss can be a slow moment. Two in a row take at most 8 seconds.
      if (!(error instanceof Unpaired) && ++misses >= 2) lost()
    } finally { refreshing = null }
  })()
}
let misses = 0

async function keepUp() {
  await refresh(true)
  for (;;) {
    await sleep(1000)
    if (!document.hidden && mode !== 'pair') await refresh(mac === null)
  }
}
document.addEventListener('visibilitychange', () => { letGo(); if (!document.hidden && mode !== 'pair') refresh() })

// What the page shows

function message(title, text, more = '') {
  letGo(); stopTyping()
  if ($('question').open) $('question').close()
  $('message-title').textContent = title; $('message-text').textContent = text; $('message-more').textContent = more
  $('message').hidden = false; $('app').hidden = true
}
function ready() { mode = 'ready'; $('message').hidden = true; $('app').hidden = false; draw() }
function lost() {
  if (mode === 'lost' || mode === 'pair') return
  mode = 'lost'; queue.length = 0
  const when = lastSeen && lastSeen.toLocaleString([], lastSeen.toDateString() === new Date().toDateString() ? { timeStyle: 'medium' } : { dateStyle: 'medium', timeStyle: 'short' })
  message('Your Mac isn’t reachable', when ? `Last seen at ${when}.` : 'It hasn’t answered yet.',
    'Check that it is awake, and that Tailscale is on there and here. This page comes back by itself.')
}
function unpaired(problem) {
  mode = 'pair'; mac = null; chosen = null; queue.length = 0
  for (const canvas of document.querySelectorAll('canvas')) canvas.width = canvas.height = 0
  for (const part of ['running', 'free', 'building', 'waiting', 'name', 'status', 'sentence']) $(part).replaceChildren()
  message('Pair this device', problem ?? 'On your Mac, click the key in the menu bar and open Settings. Under Phones and iPads, press Pair a Device.',
    problem ? '' : 'Then scan the code with this device’s Camera.')
}

/** Changes only what is different, so a button never goes away under a finger. */
function put(element, text) { if (element.textContent !== text) element.textContent = text }
function fill(parent, items, make, update) {
  const old = new Map([...parent.children].map(child => [child.dataset.id, child]))
  items.forEach((item, index) => {
    let child = old.get(item.id)
    old.delete(item.id)
    if (!child) { child = make(item); child.dataset.id = item.id }
    if (parent.children[index] !== child) parent.insertBefore(child, parent.children[index] ?? null)
    update(child, item, index)
  })
  for (const child of old.values()) child.remove()
}
const copy = html => { const box = document.createElement('template'); box.innerHTML = html; return box.content.firstElementChild }
/** A line may break after a dot, never before one, and not inside "41 min left". */
const tidy = text => text.replaceAll(' · ', '\u00a0· ').replace(/(\d+) min left/, '$1\u00a0min\u00a0left')
const words = row => tidy([row.title, row.detail].filter(Boolean).join(' · '))

function draw() {
  if (!mac) return
  const { rows, building, waiting } = mac
  const isOn = row => row.isRunning || row.isBusy || !['free', 'ci'].includes(row.status)
  $('list-problem').hidden = !(mac.problem ?? listNote); put($('list-problem'), mac.problem ?? listNote ?? '')
  $('empty').hidden = !mac.empty; put($('empty'), mac.empty ?? '')

  fill($('running'), rows.filter(isOn), row => {
    const card = copy('<div class="card"><div class="shot"><canvas aria-hidden="true" width="1" height="2"></canvas></div><button><strong></strong><span class="status"></span></button></div>')
    card.lastElementChild.onclick = () => open(row.id)
    return card
  }, (card, row) => {
    const button = card.lastElementChild, [name, status] = button.children
    put(name, row.name); put(status, words(row)); status.className = 'status ' + row.status
    button.ariaCurrent = row.id === chosen
  })
  const free = rows.filter(row => !isOn(row))
  $('free-part').hidden = !free.length
  fill($('free'), free, row => {
    const line = copy('<li><div><strong></strong><p class="status"></p></div><button>Start</button></li>')
    line.lastElementChild.onclick = () => start(row.id)
    return line
  }, (line, row) => {
    const [name, status] = line.firstElementChild.children
    put(name, row.name); put(status, row.status === 'ci' ? tidy(`Kept for CI · ${row.detail}`) : words(row)); status.className = 'status ' + row.status
    line.lastElementChild.hidden = !row.canStart; line.lastElementChild.ariaLabel = `Start ${row.name}`
  })
  $('building-part').hidden = !building.length
  fill($('building'), building, () => copy('<li><div><strong></strong></div></li>'), (line, turn) => put(line.querySelector('strong'), tidy(turn.detail)))
  $('waiting-part').hidden = !waiting.length
  fill($('waiting'), waiting, request => {
    const line = copy('<li><span></span><div><strong></strong><p></p></div><button>Move to Front</button></li>')
    line.lastElementChild.onclick = async () => { listNote = await act('front', { id: request.id }, 5000); await refresh() }
    return line
  }, (line, request, index) => {
    put(line.children[0], `${index + 1}.`); put(line.children[1].children[0], request.title); put(line.children[1].children[1], request.detail)
    line.children[2].hidden = index === 0; line.children[2].ariaLabel = `Move ${request.title} to the front`
  })

  const row = rows.find(row => row.id === chosen)
  if (chosen && !row) { chosen = null; listNote = 'That simulator is no longer running.' }
  const isWide = matchMedia('(min-width: 740px) and (min-height: 481px)').matches && !document.body.classList.contains('short')
  $('app').classList.toggle('beside', !!row && isWide)
  $('one').hidden = !row; $('list').hidden = !!row && !isWide
  if (row) drawOne(row)
}
let listNote = null

const canControl = () => { const row = mac?.rows.find(row => row.id === chosen); return mode === 'ready' && row?.status === 'yours' && row.isRunning && !row.isBusy }

let asking = null // The turn the open question is about.

function drawOne(row) {
  if ($('question').open && row.question?.turn !== asking) {
    // The turn ended, or it was taken over from the Mac. Then the question is answered.
    $('question').close()
    note = row.status === 'yours' ? null : 'That turn has already ended, so nothing was changed.'
  }
  const isYours = row.status === 'yours', can = canControl()
  put($('name'), row.name); put($('status'), words(row)); $('status').className = 'status ' + row.status
  put($('sentence'), row.sentence)
  const problem = row.problem ?? note ?? mac.problem
  $('problem').hidden = !problem; put($('problem'), problem ?? '')
  const shown = isYours ? (row.isRunning || row.isBusy ? ['home', 'keyboard', 'rotate', 'screenshot', 'done'] : row.canStart ? ['start', 'done'] : ['done'])
    : row.canStart ? ['start'] : row.question ? ['take'] : []
  for (const button of $('buttons').children) {
    button.hidden = !shown.includes(button.dataset.do)
    button.disabled = row.isBusy || (['home', 'keyboard', 'rotate', 'screenshot'].includes(button.dataset.do) && !(can && picture && !isBehind()))
  }
  if (!can) { letGo(); stopTyping() }
  $('screen').ariaLabel = `Live screen of ${row.name}`
  $('screen').hidden = !row.isRunning || !picture
  $('behind').hidden = !row.isRunning || !(isBehind() || turning && can && picture)
  put($('behind'), isBehind() ? 'The picture is behind. Taps do nothing until it catches up.' : 'Turning…')
  put($('no-picture'), row.isRunning && picture ? '' : row.isBusy ? (row.detail ?? '') + '…' : row.isRunning ? 'Getting the picture…' : 'Shut down')
  if (!row.isRunning) picture = null
}

// Buttons

function open(id) { if (chosen === id) return; letGo(); stopTyping(); chosen = id; note = listNote = picture = null; turning = false; sureUntil = 0; draw(); scrollTo(0, 0); watch() }
$('back').onclick = () => { letGo(); stopTyping(); chosen = null; draw() }
async function start(id) {
  open(id)
  const before = id
  const asking = act('start', { id })
  await sleep(150); await refresh()
  const problem = await asking
  if (chosen === before) note = problem
  await refresh()
}
const answers = {
  start: () => start(chosen),
  home: () => send({ kind: 'home' }),
  rotate: () => { send({ kind: 'rotate' }); turns(true); sureUntil = Date.now() + 1500 },
  async screenshot() { const id = chosen, problem = await act('screenshot', { id }, 10000); if (chosen === id) { note = problem ?? 'Saved to your Mac’s Desktop.'; draw() } },
  async done() {
    const id = chosen, asking = act('done', { id })
    await sleep(150); await refresh()
    const problem = await asking
    if (chosen === id) { note = problem; if (!problem) chosen = null }
    await refresh()
  },
  take() {
    const row = mac.rows.find(row => row.id === chosen)
    if (!row?.question) return
    const { turn, title, message } = row.question
    asking = turn
    put($('question-title'), title); put($('question-text'), message)
    $('question-yes').onclick = async () => { $('question').close(); const id = row.id, problem = await act('take', { id, turn }, 5000); if (chosen === id) note = problem; await refresh() }
    $('question').showModal()
  },
  keyboard() { document.body.classList.add('typing'); $('typing').hidden = false; $('type').focus(); place() },
}
$('question-no').onclick = () => $('question').close()
$('buttons').onclick = event => { const what = event.target.dataset.do; if (what) { note = null; answers[what]() ; draw() } }

// Pictures

let picture = null // The one on screen: its number, how it is turned, its corners, and when it was last known to be the newest.

/** Too old to tap on. What is under the finger may be somewhere else by now. 2 seconds is the limit, and saying so takes a moment. */
const isBehind = () => !!picture && Date.now() - picture.asOf > 1500
/** It is turning, and takes no taps until it has. The Mac says so, and for a button pressed here the page knows it first. */
let turning = false, sureUntil = 0
function turns(now) {
  if (now) sureUntil = 0
  else if (Date.now() < sureUntil) return
  if (now === turning) return
  turning = now
  if (now) letGo()
  draw()
}
let wasBehind = false
setInterval(() => {
  const now = mode === 'ready' && !!chosen && isBehind()
  if (now === wasBehind) return
  wasBehind = now
  if (now) letGo()
  draw()
}, 100)

/** Smaller pictures, when full ones take too long to get here and onto the screen. */
const sizes = [[1, 0.7], [0.75, 0.6], [0.5, 0.5], [0.35, 0.4]]
let size = 1, slow = 0, quick = 0
function pace(age) {
  slow = age > 800 ? 3 : age > 400 ? slow + 1 : 0
  quick = age < 200 ? quick + 1 : 0
  if (slow >= 3 && size < sizes.length - 1) { size += 1; slow = quick = 0 }
  if (quick >= 30 && size > 0) { size -= 1; quick = 0 }
}

async function paint(answer, canvas) {
  const image = await createImageBitmap(await answer.blob())
  const isNew = canvas.width !== image.width || canvas.height !== image.height
  if (isNew) { canvas.width = image.width; canvas.height = image.height }
  canvas.getContext('2d').drawImage(image, 0, 0)
  image.close()
  const head = name => +answer.headers.get(name)
  const got = { number: head('X-Picture'), turns: head('X-Turns'), corner: head('X-Corner') }
  round(canvas, got)
  return got
}
/**
 * Waits until what was painted is really on the screen. Safari only notes down what to paint and lets another process
 * do it. Without waiting for that one, more and more pictures line up there, and what is seen gets older and older.
 */
async function shown(canvases) {
  for (const canvas of canvases) canvas.getContext('2d').getImageData(0, 0, 1, 1) // Only the finished picture can answer this.
  for (let frame = 0; frame < 2; frame++) await new Promise(requestAnimationFrame)
}
/** Round like the device. The corner is a part of the device's own width, and percentages follow any size. */
function round(canvas, { turns, corner }) {
  const size = corner * (turns % 2 ? canvas.height : canvas.width)
  canvas.style.setProperty('--shape', canvas.width / canvas.height)
  canvas.style.borderRadius = `${size / canvas.width * 100}% / ${size / canvas.height * 100}%`
}

let watching = 0
/** Asks for the next picture as soon as the last one is here, so a slow connection gets fewer, not later ones. */
async function watch() {
  const me = ++watching, id = chosen
  while (me === watching && chosen === id) {
    const row = mac?.rows.find(row => row.id === id)
    if (mode !== 'ready' || document.hidden || !row?.isRunning) { await sleep(200); continue }
    try {
      const [part, quality] = sizes[size], width = Math.round(Math.min($('stage').clientWidth * devicePixelRatio, 1400) * part)
      const asked = Date.now()
      const answer = await ask('frame', { id, width, quality, after: picture?.number ?? 0, wait: true, turning }, 8000)
      if (me !== watching || chosen !== id) return
      turns(answer.headers.get('X-Turning') === '1')
      // The Mac says how long it held the question. So at this time, its answer was the newest.
      const waited = answer.headers.get('X-Waited'), asOf = asked + Number(waited)
      if (answer.status !== 200) {
        if (picture && waited !== null) picture.asOf = asOf
        else await sleep(200)
        continue
      }
      const [box, old] = [$('screen'), picture]
      const next = await paint(answer, box)
      await shown([box])
      if (me !== watching || chosen !== id) return
      picture = { ...next, asOf }
      pace(Date.now() - asOf)
      if (!old || old.turns !== next.turns) { letGo(); draw() }
      place()
    } catch { await sleep(500) }
  }
}

let wasShort = false
/** As large as fits. Also keeps everything above the phone's keyboard. */
function place() {
  const room = visualViewport
  document.documentElement.style.setProperty('--room', `${room.height}px`)
  const isTyping = document.body.classList.contains('typing')
  if (isTyping && (scrollY || room.offsetTop)) scrollTo(0, 0)
  // On its side, the keyboard leaves a low strip. The picture gets all of its height, with only the field beside it.
  const isShort = isTyping && room.height < 520 && innerWidth > room.height
  if (document.body.classList.toggle('short', isShort) !== wasShort) { wasShort = isShort; draw() }
  const box = $('screen'), stage = $('stage')
  if (!picture || !box.width) return
  const scale = Math.min(stage.clientWidth / box.width, stage.clientHeight / box.height)
  const width = box.width * scale, height = box.height * scale
  Object.assign(box.style, { width: `${width}px`, height: `${height}px` })
}
visualViewport.addEventListener('resize', place)
visualViewport.addEventListener('scroll', place) // Safari moves the page to show the field, which would hide the screen.
new ResizeObserver(place).observe($('stage'))
addEventListener('resize', () => { draw(); place() })

/** The small pictures in the list. The next round begins when this one is on the screen. One that gets too old turns pale. */
async function watchCards() {
  const numbers = new Map(), times = new Map()
  let width = 400
  setInterval(() => { for (const card of $('running').children) card.querySelector('canvas').classList.toggle('old', Date.now() - times.get(card.dataset.id) > 1500) }, 100)
  for (;;) {
    await sleep(250)
    if (mode !== 'ready' || document.hidden || $('list').hidden) continue
    const began = Date.now(), cards = [...$('running').children], painted = new Map()
    // Two at a time. Safari has few connections to one Mac, and taps need one too.
    const work = async () => {
      for (let card; (card = cards.shift());) {
        const id = card.dataset.id, canvas = card.querySelector('canvas')
        if (!mac?.rows.find(row => row.id === id)?.isRunning) { if (numbers.delete(id)) { canvas.width = canvas.height = 1; canvas.removeAttribute('style') } continue }
        if (canvas.width <= 1) numbers.delete(id)
        const asked = Date.now()
        const answer = await ask('frame', { id, width, after: numbers.get(id) ?? 0 }, 4000)
        if (answer.status === 200) { numbers.set(id, (await paint(answer, canvas)).number); painted.set(canvas, [id, asked]) }
        else if (answer.headers.get('X-Waited') !== null) times.set(id, asked)
      }
    }
    await Promise.allSettled([work(), work()])
    await shown(painted.keys())
    for (const [id, asked] of painted.values()) times.set(id, asked)
    const took = Date.now() - began
    if (took > 600) width = Math.max(width * 0.7, 160)
    else if (took < 250) width = Math.min(width * 1.1, 400)
  }
}

// Fingers and keys

const queue = []
let isSending = false
/** Keeps the order, and sends whatever gathered while the last bunch was on its way. */
async function send(event) {
  // A finger must always be able to leave.
  if (!canControl() || (isBehind() && event.kind !== 'up')) return
  queue.push({ id: chosen, at: performance.now(), ...event })
  if (isSending) return
  isSending = true
  while (queue.length && mode === 'ready') {
    const id = queue[0].id, other = queue.findIndex(event => event.id !== id)
    const problem = await act('input', { id, events: queue.splice(0, other < 0 ? queue.length : other) }, 5000)
    if (problem && chosen === id) { note = problem; draw() }
  }
  queue.length = 0
  isSending = false
}

let finger = null, last = null // The finger that is down, and its newest place.
const where = event => {
  const box = $('screen').getBoundingClientRect(), part = value => Math.min(Math.max(value, 0), 1)
  return { x: part((event.clientX - box.left) / box.width), y: part((event.clientY - box.top) / box.height), turns: picture.turns }
}
const screen_ = $('screen')
screen_.addEventListener('pointerdown', event => {
  if (finger !== null || !canControl() || !picture || isBehind() || event.button > 0) return
  if (turning) { note = 'It was still turning, so that tap did nothing. Tap again.'; draw(); return }
  finger = event.pointerId
  try { screen_.setPointerCapture(finger) } catch { /* The finger is already gone. */ }
  last = where(event)
  if (note) { note = null; draw() }
  send({ kind: 'down', ...last })
})
screen_.addEventListener('pointermove', event => {
  if (event.pointerId !== finger) return
  last = where(event)
  send({ kind: 'move', ...last })
})
const lift = event => { if (event.pointerId === finger) { last = where(event); letGo() } }
screen_.addEventListener('pointerup', lift)
screen_.addEventListener('pointercancel', lift)
// The Mac lifts a finger it hasn't heard from for 3 seconds, so say that this one is still there.
setInterval(() => { if (finger !== null) send({ kind: 'move', ...last }) }, 1000)
function letGo() { if (finger === null) return; finger = null; send({ kind: 'up', ...last }) }
// Otherwise Safari scrolls, selects, or goes back a page.
for (const kind of ['touchstart', 'touchmove', 'contextmenu']) screen_.addEventListener(kind, event => event.preventDefault(), { passive: false })

const field = $('type')
const named = ['Backspace', 'Enter', 'Tab', 'Escape', 'Delete', 'ArrowLeft', 'ArrowRight', 'ArrowUp', 'ArrowDown']
field.addEventListener('keydown', event => {
  if (event.isComposing || !named.includes(event.key)) return
  event.preventDefault()
  send({ kind: 'key', text: event.key })
})
field.addEventListener('beforeinput', event => {
  if (event.isComposing || !event.inputType.startsWith('insert')) return
  const text = event.data ?? event.dataTransfer?.getData('text/plain')
  if (!text) return
  event.preventDefault()
  send({ kind: 'text', text })
})
// Keyboards that build a letter from several keys can't be stopped halfway, so send what they made.
field.addEventListener('compositionend', event => { if (event.data) send({ kind: 'text', text: event.data }); field.value = '' })
field.addEventListener('input', event => { if (!event.isComposing) field.value = '' })
$('typing').onsubmit = event => event.preventDefault()
function stopTyping() { if ($('typing').hidden) return; document.body.classList.remove('typing'); $('typing').hidden = true; field.blur(); place() }
$('stop-typing').onclick = stopTyping

// Beginning

async function begin() {
  const code = location.hash.slice(1)
  if (code) {
    // The code works once. Take it out of the address, so it isn't in a bookmark or the history.
    history.replaceState(null, '', '/')
    message('Pairing…', '')
    const kind = /iPhone/.test(navigator.userAgent) ? 'iPhone' : /iPad/.test(navigator.userAgent) || navigator.maxTouchPoints > 1 ? 'iPad' : 'Device'
    try {
      const { problem } = await (await ask('pair', { code, kind }, 10000)).json()
      // Scanning again on a device that is already in changes nothing.
      if (problem && !(await ask('state', {}, 5000).catch(() => null))?.ok) return unpaired(problem)
    } catch (error) { if (mode === 'pair') return; lost() }
  } else message('Hallkeeper', 'Looking for your Mac…')
  keepUp(); watchCards()
}
addEventListener('hashchange', () => location.reload())
// Safari shows a page as loading for as long as anything asked for before this is under way.
addEventListener('load', () => setTimeout(begin, 0))
