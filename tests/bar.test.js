const test = require('node:test')
const assert = require('node:assert')
const fs = require('node:fs')
const path = require('node:path')
const { loadQmlJs } = require('./load-qml-js.js')
const { localIso, localMs } = require('./local-time.js')

const Model = loadQmlJs('Model.js')

const MIN = 60 * 1000
const START = localMs(2026, 9, 6, 13, 0)
const meeting = (id, hour, minute, extra = {}) => ({
  id, title: extra.title || id, allDay: false, dateKey: '2026-10-06',
  start: localIso(2026, 9, 6, hour, minute), end: localIso(2026, 9, 6, hour, minute + 45),
  meetingUrl: 'https://meet.google.com/abc', ...extra
})
const EVENTS = [meeting('easy', 13, 0, { title: 'Revisão do projeto' })]

test('barState is idle far from any event', () => {
  assert.deepEqual(Model.barState(EVENTS, START - 60 * MIN, 30), { phase: 'idle', event: null, extra: 0, countdownMs: 0 })
})

test('barState is soon inside the lead time', () => {
  const state = Model.barState(EVENTS, START - 30 * MIN, 30)
  assert.equal(state.phase, 'soon')
  assert.equal(state.event.id, 'easy')
  assert.equal(state.countdownMs, 30 * MIN)
  assert.equal(state.extra, 0)
})

test('barState counts simultaneous events whose IDs overlap across calendars', () => {
  const events = [
    meeting('overlap', 13, 0, { calendarId: 'personal@example.com' }),
    meeting('overlap', 13, 0, { calendarId: 'gws:work%40example.com:work@example.com' }),
  ]
  assert.equal(Model.barState(events, START - MIN, 30).extra, 1)
})

test('barState is imminent in the last 10 minutes', () => {
  assert.equal(Model.barState(EVENTS, START - 10 * MIN, 30).phase, 'imminent')
  assert.equal(Model.barState(EVENTS, START - 10 * MIN - 1, 30).phase, 'soon')
  assert.equal(Model.barState(EVENTS, START - 1000, 30).phase, 'imminent')
})

test('barState with a lead under 10 minutes goes straight to imminent', () => {
  assert.equal(Model.barState(EVENTS, START - 5 * MIN, 5).phase, 'imminent')
  assert.equal(Model.barState(EVENTS, START - 6 * MIN, 5).phase, 'idle')
})

test('barState is live for the first 2 minutes after the start, then idle', () => {
  const live = Model.barState(EVENTS, START, 30)
  assert.equal(live.phase, 'live')
  assert.equal(live.countdownMs, 0)
  assert.equal(Model.barState(EVENTS, START + 2 * MIN, 30).phase, 'live')
  assert.equal(Model.barState(EVENTS, START + 2 * MIN, 30).countdownMs, -2 * MIN)
  assert.equal(Model.barState(EVENTS, START + 2 * MIN + 1, 30).phase, 'idle')
})

test('barState: a meeting that just started outranks the next one', () => {
  const events = [meeting('next', 13, 5), meeting('now', 13, 0)]
  const state = Model.barState(events, START + MIN, 30)
  assert.equal(state.phase, 'live')
  assert.equal(state.event.id, 'now')
})

test('barState picks the soonest upcoming event', () => {
  const events = [meeting('later', 13, 20), meeting('sooner', 13, 0)]
  assert.equal(Model.barState(events, START - 15 * MIN, 30).event.id, 'sooner')
})

test('barState counts the other events starting at the same moment', () => {
  const events = [meeting('a', 13, 0), meeting('b', 13, 0), meeting('c', 13, 0), meeting('d', 13, 30)]
  const state = Model.barState(events, START - 5 * MIN, 30)
  assert.equal(state.event.id, 'a')
  assert.equal(state.extra, 2)
  assert.equal(Model.barState(events, START + MIN, 30).extra, 2)
})

test('barState counts a multi-day event once, not once per day row', () => {
  const row = meeting('trip', 13, 0)
  const nextDayRow = { ...row, dateKey: '2026-10-07' }
  assert.equal(Model.barState([row, nextDayRow], START - 5 * MIN, 30).extra, 0)
})

test('barState ignores all-day, declined, finished and unreadable rows', () => {
  const events = [
    { id: 'allday', title: 'Holiday', allDay: true, dateKey: '2026-10-06', start: '2026-10-06', end: '2026-10-07' },
    meeting('declined', 13, 0, { responseStatus: 'declined' }),
    meeting('done', 13, 0, { title: '✓ Regar as plantas', calendarName: 'Todoist' }),
    { id: 'bad', title: 'Bad', allDay: false, start: 'nope' }
  ]
  assert.equal(Model.barState(events, START - 5 * MIN, 30).phase, 'idle')
})

test('barState with a lead of 0 or nonsense stays idle', () => {
  assert.equal(Model.barState(EVENTS, START - 5 * MIN, 0).phase, 'idle')
  assert.equal(Model.barState(EVENTS, START, 'never').phase, 'idle')
  assert.equal(Model.barState(null, START, 30).phase, 'idle')
})

test('barLabel words each phase in both languages', () => {
  const soon = Model.barState(EVENTS, START - 30 * MIN, 30)
  assert.equal(Model.barLabel(soon, 'pt'), 'Revisão do projeto em 30 min')
  assert.equal(Model.barLabel(soon, 'en'), 'Revisão do projeto in 30 min')
  const imminent = Model.barState(EVENTS, START - 8 * MIN + 20 * 1000, 30)
  assert.equal(Model.barLabel(imminent, 'pt'), 'Revisão do projeto em 8 min')
  const live = Model.barState(EVENTS, START + MIN, 30)
  assert.equal(Model.barLabel(live, 'pt'), 'Agora: Revisão do projeto')
  assert.equal(Model.barLabel(live, 'en'), 'Now: Revisão do projeto')
})

test('barLabel truncates, strips task markers and is empty when idle', () => {
  const long = [meeting('x', 13, 0, { title: 'PRAZO: ' + 'a'.repeat(40) })]
  assert.equal(Model.barLabel(Model.barState(long, START - 5 * MIN, 30), 'en', 10), 'aaaaaaaaa… in 5 min')
  assert.equal(Model.barLabel(Model.barState(EVENTS, START - 90 * MIN, 30), 'en'), '')
  assert.equal(Model.barLabel(null, 'en'), '')
})

test('barLabel says at least 1 min while the start is still ahead', () => {
  const state = Model.barState(EVENTS, START - 10 * 1000, 30)
  assert.equal(Model.barLabel(state, 'en'), 'Revisão do projeto in 1 min')
})

test('meetingToJoin prefers the announced meeting when it has a link', () => {
  const announced = meeting('later', 15, 0)
  assert.equal(Model.meetingToJoin([meeting('now', 12, 30, { end: localIso(2026, 9, 6, 13, 15) })], START, announced), announced)
})

test('meetingToJoin falls back to the latest meeting under way, then the next one today', () => {
  const early = meeting('early', 12, 0, { end: localIso(2026, 9, 6, 13, 30) })
  const late = meeting('late', 12, 45, { end: localIso(2026, 9, 6, 13, 30) })
  const next = meeting('next', 15, 0)
  const sooner = meeting('sooner', 14, 0)
  const noLink = meeting('noLink', 13, 0, { meetingUrl: '' })
  assert.equal(Model.meetingToJoin([early, late, next], START, null).id, 'late')
  assert.equal(Model.meetingToJoin([next, sooner, noLink], START, noLink).id, 'sooner')
})

test('meetingToJoin skips all-day rows, tomorrow and linkless events', () => {
  const tomorrow = { ...meeting('tomorrow', 9, 0), start: localIso(2026, 9, 7, 9, 0), end: localIso(2026, 9, 7, 10, 0) }
  const allDay = { id: 'a', allDay: true, start: '2026-10-06', end: '2026-10-07', meetingUrl: 'https://meet.google.com/x' }
  assert.equal(Model.meetingToJoin([tomorrow, allDay, meeting('x', 15, 0, { meetingUrl: '' })], START, null), null)
  assert.equal(Model.meetingToJoin(null, START, null), null)
})

test('barState until the end: live for the whole event, idle once it is over', () => {
  const options = { liveUntilEnd: true }
  assert.equal(Model.barState(EVENTS, START + 30 * MIN, 30, options).phase, 'live')
  assert.equal(Model.barState(EVENTS, START + 45 * MIN - 1, 30, options).phase, 'live')
  assert.equal(Model.barState(EVENTS, START + 45 * MIN, 30, options).phase, 'idle')
})

test('barState until the end: the next event takes over once it is announced', () => {
  const events = [meeting('now', 13, 0), meeting('next', 13, 30)]
  const options = { liveUntilEnd: true }
  assert.equal(Model.barState(events, START + 10 * MIN, 15, options).event.id, 'now')
  const state = Model.barState(events, START + 20 * MIN, 15, options)
  assert.equal(state.phase, 'imminent')
  assert.equal(state.event.id, 'next')
})

test('barState until the end: the first 2 minutes stay with the event that just started', () => {
  const events = [meeting('now', 13, 0), meeting('next', 13, 5)]
  const state = Model.barState(events, START + MIN, 30, { liveUntilEnd: true })
  assert.equal(state.phase, 'live')
  assert.equal(state.event.id, 'now')
})

test('barState keeping the current event: live until its end, next one or not', () => {
  const events = [meeting('now', 13, 0), meeting('next', 13, 30)]
  const state = Model.barState(events, START + 20 * MIN, 15, { liveUntilEnd: true, keepCurrent: true })
  assert.equal(state.phase, 'live')
  assert.equal(state.event.id, 'now')
})

const PRESETS = Model.clockFormats(false)

test('clockFormatRing keeps the custom format after the presets, whatever is current', () => {
  const ring = Model.clockFormatRing('HH:mm', '', PRESETS, 'dddd d MMM HH:mm')
  assert.equal(ring.length, PRESETS.length + 1)
  assert.equal(ring[PRESETS.length], 'dddd d MMM HH:mm')
  assert.deepEqual(Model.clockFormatRing('dddd d MMM HH:mm', '', PRESETS, 'dddd d MMM HH:mm'), ring)
})

test('right click walks off the custom format and comes back to it', () => {
  const custom = 'dddd d MMM HH:mm'
  let current = custom
  const seen = []
  for (let i = 0; i <= PRESETS.length; i++) {
    current = Model.nextClockFormat(Model.clockFormatRing(current, '', PRESETS, custom), current)
    seen.push(current)
  }
  assert.equal(seen[0], PRESETS[0])
  assert.equal(seen[seen.length - 1], custom)
})

test('presetClockFormat finds a preset typed with extra spaces, and nothing else', () => {
  assert.equal(Model.presetClockFormat('  dddd   HH:mm ', PRESETS), 'dddd HH:mm')
  assert.equal(Model.presetClockFormat('dddd d MMM HH:mm', PRESETS), '')
  assert.equal(Model.presetClockFormat('', PRESETS), '')
})

test('addClockFormatValues appends a cleaned horizontal format and makes it active', () => {
  const first = Model.addClockFormatValues('  dddd   d MMM HH:mm  ', PRESETS)
  assert.deepEqual(first, {
    formats: PRESETS.concat(['dddd d MMM HH:mm']),
    custom: undefined,
    format: 'dddd d MMM HH:mm'
  })
  const second = Model.addClockFormatValues('yyyy-MM-dd HH:mm:ss', first.formats)
  assert.deepEqual(second, {
    formats: PRESETS.concat(['dddd d MMM HH:mm', 'yyyy-MM-dd HH:mm:ss']),
    custom: undefined,
    format: 'yyyy-MM-dd HH:mm:ss'
  })
})

test('addClockFormatValues returns null for blank input or existing formats', () => {
  assert.equal(Model.addClockFormatValues('', PRESETS), null)
  assert.equal(Model.addClockFormatValues('   \n  ', PRESETS), null)
  assert.equal(Model.addClockFormatValues('  dddd   HH:mm ', PRESETS), null)
})

const VERTICAL = Model.clockFormats(true)

test('cleanClockFormat trims each line and keeps the line breaks', () => {
  assert.equal(Model.cleanClockFormat('  dddd   d MMM  '), 'dddd d MMM')
  assert.equal(Model.cleanClockFormat('\n ddd \nHH\n  mm \n\n'), 'ddd\nHH\nmm')
})

test('presetClockFormat tells a vertical preset from the same tokens on one line', () => {
  assert.equal(Model.presetClockFormat('HH\n—\nmm\n', VERTICAL), 'HH\n—\nmm')
  assert.equal(Model.presetClockFormat('HH — mm', VERTICAL), '')
})

test('addClockFormatValues appends a vertical format with its line breaks', () => {
  assert.deepEqual(Model.addClockFormatValues('ddd\nHH\nmm\n', VERTICAL), {
    formats: VERTICAL.concat(['ddd\nHH\nmm']),
    custom: undefined,
    format: 'ddd\nHH\nmm'
  })
})

test('removeClockFormatValues removes a non-active entry and keeps the active format', () => {
  assert.deepEqual(Model.removeClockFormatValues('HH:mm', ['dddd HH:mm', 'HH:mm', 'h:mm AP'], 'dddd HH:mm'), {
    formats: ['dddd HH:mm', 'h:mm AP'],
    custom: undefined,
    format: 'dddd HH:mm'
  })
})

test('removeClockFormatValues advances the active format when removing it', () => {
  assert.deepEqual(Model.removeClockFormatValues('HH:mm', ['dddd HH:mm', 'HH:mm', 'h:mm AP'], 'HH:mm'), {
    formats: ['dddd HH:mm', 'h:mm AP'],
    custom: undefined,
    format: 'h:mm AP'
  })
  assert.deepEqual(Model.removeClockFormatValues('h:mm AP', ['dddd HH:mm', 'HH:mm', 'h:mm AP'], 'h:mm AP'), {
    formats: ['dddd HH:mm', 'HH:mm'],
    custom: undefined,
    format: 'HH:mm'
  })
  assert.deepEqual(Model.removeClockFormatValues(' HH:mm ', ['dddd HH:mm', 'HH:mm'], ' HH:mm '), {
    formats: ['dddd HH:mm'],
    custom: undefined,
    format: 'dddd HH:mm'
  })
})

test('removeClockFormatValues returns null for missing entries or a single-entry list', () => {
  assert.equal(Model.removeClockFormatValues('yyyy-MM-dd', ['dddd HH:mm', 'HH:mm'], 'HH:mm'), null)
  assert.equal(Model.removeClockFormatValues('HH:mm', ['HH:mm'], 'HH:mm'), null)
})

test('resetClockFormatsValues keeps a built-in format and falls back otherwise', () => {
  assert.deepEqual(Model.resetClockFormatsValues('  HH:mm  ', PRESETS, 'dddd HH:mm'), {
    formats: undefined,
    custom: undefined,
    alt: undefined,
    format: 'HH:mm'
  })
  assert.deepEqual(Model.resetClockFormatsValues('dddd d MMM HH:mm', PRESETS, 'dddd HH:mm'), {
    formats: undefined,
    custom: undefined,
    alt: undefined,
    format: 'dddd HH:mm'
  })
})

test('moveClockFormatValues moves a format earlier and later while keeping the active format', () => {
  const ring = ['dddd HH:mm', 'HH:mm', 'h:mm AP', 'yyyy-MM-dd']
  assert.deepEqual(Model.moveClockFormatValues(ring, 2, 0, 'HH:mm'), {
    formats: ['h:mm AP', 'dddd HH:mm', 'HH:mm', 'yyyy-MM-dd'],
    custom: undefined,
    format: 'HH:mm'
  })
  assert.deepEqual(Model.moveClockFormatValues(ring, 0, 3, 'h:mm AP'), {
    formats: ['HH:mm', 'h:mm AP', 'yyyy-MM-dd', 'dddd HH:mm'],
    custom: undefined,
    format: 'h:mm AP'
  })
  assert.deepEqual(Model.moveClockFormatValues(['HH:mm', 'h:mm AP'], 0, 1, 'HH:mm'), {
    formats: ['h:mm AP', 'HH:mm'],
    custom: undefined,
    format: 'HH:mm'
  })
})

test('moveClockFormatValues returns null for invalid indices, unchanged positions, or one item', () => {
  const ring = ['dddd HH:mm', 'HH:mm']
  assert.equal(Model.moveClockFormatValues(ring, 0, 0, 'HH:mm'), null)
  assert.equal(Model.moveClockFormatValues(ring, -1, 1, 'HH:mm'), null)
  assert.equal(Model.moveClockFormatValues(ring, 0, 2, 'HH:mm'), null)
  assert.equal(Model.moveClockFormatValues(ring, 0.5, 1, 'HH:mm'), null)
  assert.equal(Model.moveClockFormatValues(ring, 0, '1', 'HH:mm'), null)
  assert.equal(Model.moveClockFormatValues(ring, NaN, 1, 'HH:mm'), null)
  assert.equal(Model.moveClockFormatValues(['HH:mm'], 0, 0, 'HH:mm'), null)
  assert.equal(Model.moveClockFormatValues([], 0, 0, 'HH:mm'), null)
})

test('clockFormatDropTarget computes single-row drop positions', () => {
  const row = [
    { x: 0, y: 0, width: 100, height: 24 },
    { x: 106, y: 0, width: 100, height: 24 },
    { x: 212, y: 0, width: 100, height: 24 }
  ]
  assert.deepEqual(Model.clockFormatDropTarget(row, 2, 10, 12), { toIndex: 0, anchorIndex: 0, after: false })
  assert.deepEqual(Model.clockFormatDropTarget(row, 2, 90, 12), { toIndex: 1, anchorIndex: 1, after: false })
  assert.deepEqual(Model.clockFormatDropTarget(row, 1, 120, 12), { toIndex: 1, anchorIndex: 1, after: false })
  assert.deepEqual(Model.clockFormatDropTarget(row, 1, 200, 12), { toIndex: 1, anchorIndex: 2, after: false })
  assert.deepEqual(Model.clockFormatDropTarget(row, 0, 400, 12), { toIndex: 2, anchorIndex: 2, after: true })
})

test('clockFormatDropTarget swaps a two-item list in both directions', () => {
  const pair = [
    { x: 0, y: 0, width: 80, height: 24 },
    { x: 86, y: 0, width: 80, height: 24 }
  ]
  assert.deepEqual(Model.clockFormatDropTarget(pair, 0, 160, 12), { toIndex: 1, anchorIndex: 1, after: true })
  assert.deepEqual(Model.clockFormatDropTarget(pair, 1, 10, 12), { toIndex: 0, anchorIndex: 0, after: false })
})

test('clockFormatDropTarget separates wrapped rows and keeps adjacent row boundary stationary', () => {
  const wrapped = [
    { x: 0, y: 0, width: 100, height: 24 },
    { x: 106, y: 0, width: 100, height: 24 },
    { x: 212, y: 0, width: 100, height: 24 },
    { x: 0, y: 30, width: 100, height: 24 },
    { x: 106, y: 30, width: 100, height: 24 }
  ]
  assert.deepEqual(Model.clockFormatDropTarget(wrapped, 0, 320, 12), { toIndex: 2, anchorIndex: 2, after: true })
  assert.deepEqual(Model.clockFormatDropTarget(wrapped, 0, 10, 42), { toIndex: 2, anchorIndex: 3, after: false })
  assert.deepEqual(Model.clockFormatDropTarget(wrapped, 2, 10, 42), { toIndex: 2, anchorIndex: 3, after: false })
  assert.deepEqual(Model.clockFormatDropTarget(wrapped, 3, 300, 12), { toIndex: 3, anchorIndex: 2, after: true })
})

test('clockFormatDropTarget picks one row at the midpoint between wrapped rows', () => {
  const wrapped = [
    { x: 0, y: 0, width: 100, height: 24 },
    { x: 106, y: 0, width: 100, height: 24 },
    { x: 0, y: 30, width: 100, height: 24 },
    { x: 106, y: 30, width: 100, height: 24 }
  ]
  assert.deepEqual(Model.clockFormatDropTarget(wrapped, 3, 200, 27), { toIndex: 2, anchorIndex: 1, after: true })
})

test('clockFormatDropTarget keeps mixed-height chips on one row', () => {
  const mixed = [
    { x: 0, y: 0, width: 60, height: 56 },
    { x: 66, y: 0, width: 60, height: 28 },
    { x: 132, y: 0, width: 60, height: 28 }
  ]
  assert.deepEqual(Model.clockFormatDropTarget(mixed, 2, 200, 40), { toIndex: 2, anchorIndex: 2, after: true })
  assert.deepEqual(Model.clockFormatDropTarget(mixed, 0, 200, 40), { toIndex: 2, anchorIndex: 2, after: true })
})

test('clockFormatDropTarget returns null for invalid or short box lists', () => {
  const one = [{ x: 0, y: 0, width: 100, height: 24 }]
  const two = one.concat([{ x: 106, y: 0, width: 100, height: 24 }])
  assert.equal(Model.clockFormatDropTarget(null, 0, 10, 10), null)
  assert.equal(Model.clockFormatDropTarget(one, 0, 10, 10), null)
  assert.equal(Model.clockFormatDropTarget(two, -1, 10, 10), null)
  assert.equal(Model.clockFormatDropTarget(two, 2, 10, 10), null)
  assert.equal(Model.clockFormatDropTarget(two, 0.5, 10, 10), null)
})

test('clockNeedsSeconds is true only for a format that prints seconds', () => {
  assert.equal(Model.clockNeedsSeconds('dddd, MMMM dd, yyyy hh:mm:ss a'), true)
  assert.equal(Model.clockNeedsSeconds('HH:mm:s'), true)
  for (const preset of PRESETS.concat(VERTICAL)) assert.equal(Model.clockNeedsSeconds(preset), false)
  assert.equal(Model.clockNeedsSeconds("HH:mm 'hrs'"), false)
  assert.equal(Model.clockNeedsSeconds("'it''s' HH:mm"), false)
  assert.equal(Model.clockNeedsSeconds("HH:mm 'secs"), false)
  assert.equal(Model.clockNeedsSeconds(''), false)
})

test('adoptedCustomFormat keeps a hand-written format that right click is about to leave', () => {
  const alt = "d MMMM 'W'ww yyyy"
  assert.equal(Model.adoptedCustomFormat('HH:mm:ss', '', alt, PRESETS), 'HH:mm:ss')
  assert.equal(Model.adoptedCustomFormat('HH:mm:ss', 'ddd HH:mm', alt, PRESETS), 'ddd HH:mm')
  assert.equal(Model.adoptedCustomFormat('dddd HH:mm', '', alt, PRESETS), '')
  assert.equal(Model.adoptedCustomFormat(alt, '', alt, PRESETS), '')
  assert.equal(Model.adoptedCustomFormat('', '', alt, PRESETS), '')
})

test('configuredClockFormats cleans string entries in order and ignores non-arrays', () => {
  assert.deepEqual(
    Model.configuredClockFormats(['  dddd   HH:mm ', '', '   ', 42, null, 'dddd HH:mm', 'ddd\n HH \nmm\n', 'ddd\nHH\nmm']),
    ['dddd HH:mm', 'ddd\nHH\nmm']
  )
  assert.deepEqual(Model.configuredClockFormats('["dddd HH:mm"]'), [])
  assert.deepEqual(Model.configuredClockFormats(['', '   ']), [])
  assert.deepEqual(Model.configuredClockFormats(undefined), [])
})

test('clockFormatRing uses only the configured list whatever is current', () => {
  const customList = [' dddd HH:mm ', 'dddd HH:mm:ss', 'dddd HH:mm', 123]
  const expected = ['dddd HH:mm', 'dddd HH:mm:ss']
  assert.deepEqual(Model.clockFormatRing('HH:mm', 'yyyy-MM-dd', PRESETS, 'ddd HH:mm', customList), expected)
  assert.deepEqual(Model.clockFormatRing('dddd HH:mm:ss', 'yyyy-MM-dd', PRESETS, 'ddd HH:mm', customList), expected)
  assert.deepEqual(Model.clockFormatRing('HH:mm', '', PRESETS, '', []), Model.clockFormatRing('HH:mm', '', PRESETS, ''))
  assert.deepEqual(Model.clockFormatRing('HH:mm', '', PRESETS, '', 'invalid'), Model.clockFormatRing('HH:mm', '', PRESETS, ''))
})

test('nextClockFormat cycles through only the configured list', () => {
  const ring = Model.clockFormatRing('dddd HH:mm', '', PRESETS, '', ['dddd HH:mm', 'dddd HH:mm:ss'])
  assert.equal(Model.nextClockFormat(ring, 'dddd HH:mm'), 'dddd HH:mm:ss')
  assert.equal(Model.nextClockFormat(ring, 'dddd HH:mm:ss'), 'dddd HH:mm')
  assert.equal(Model.nextClockFormat(ring, 'HH:mm'), 'dddd HH:mm')
  const single = Model.clockFormatRing('HH:mm', '', PRESETS, '', ['HH:mm:ss'])
  assert.equal(Model.nextClockFormat(single, 'HH:mm:ss'), 'HH:mm:ss')
})

test('defaultClockFormat returns the first configured format when the list has entries', () => {
  assert.equal(Model.defaultClockFormat(false, ['  HH:mm:ss  ', 'HH:mm']), 'HH:mm:ss')
  assert.equal(Model.defaultClockFormat(true, ['ddd\nHH\nmm\n']), 'ddd\nHH\nmm')
  assert.equal(Model.defaultClockFormat(false, ['', 9]), 'dddd HH:mm')
  assert.equal(Model.defaultClockFormat(true, 'invalid'), "HH\n—\nmm")
})

test('adoptedCustomFormat keeps the existing custom format when a format list has entries', () => {
  const alt = "d MMMM 'W'ww yyyy"
  assert.equal(Model.adoptedCustomFormat('HH:mm:ss', '', alt, PRESETS, ['dddd HH:mm', 'dddd HH:mm:ss']), '')
  assert.equal(Model.adoptedCustomFormat('HH:mm:ss', 'ddd HH:mm', alt, PRESETS, ['dddd HH:mm', 'dddd HH:mm:ss']), 'ddd HH:mm')
})

test('the default and alternate formats are presets of their orientation', () => {
  for (const vertical of [false, true]) {
    const presets = Model.clockFormats(vertical)
    assert.ok(presets.includes(Model.defaultClockFormat(vertical)))
    assert.ok(presets.includes(Model.defaultAltClockFormat(vertical)))
  }
  assert.equal(Model.defaultClockFormat(false), 'dddd HH:mm')
  assert.equal(Model.defaultAltClockFormat(true), "dd\nMMM\n'W'ww\n''yy")
})

test('clickAction keeps a known action and falls back to the button default', () => {
  assert.equal(Model.clickAction('right', 'join'), 'join')
  assert.equal(Model.clickAction('left', ' format '), 'format')
  assert.equal(Model.clickAction('right', 'nonsense'), 'format')
  assert.equal(Model.clickAction('middle', undefined), 'join')
  assert.equal(Model.clickAction('left', null), 'panel')
})

test('clickTooltip words every button in order, in both languages', () => {
  assert.equal(Model.clickTooltip({}, 'en'),
    'Click: open the panel · Middle click: join the next meeting · Right click: change the format')
  assert.equal(Model.clickTooltip({ right: 'join' }, 'en'),
    'Click: open the panel · Middle click: join the next meeting · Right click: join the next meeting')
  assert.equal(Model.clickTooltip({ left: 'join', middle: 'panel', right: 'bogus' }, 'pt'),
    'Clique: entra na próxima reunião · Clique do meio: abre o painel · Clique direito: alterna o formato')
})

test('clickActions keeps one button on the panel', () => {
  assert.deepEqual(Model.clickActions('join', 'format', 'panel'), { left: 'join', middle: 'format', right: 'panel' })
  assert.deepEqual(Model.clickActions('join', 'join', 'format'), { left: 'panel', middle: 'join', right: 'format' })
  assert.deepEqual(Model.clickActions(undefined, undefined, undefined), { left: 'panel', middle: 'join', right: 'format' })
})

test('clickLocked holds only the last button on the panel', () => {
  const one = { left: 'join', middle: 'panel', right: 'format' }
  assert.equal(Model.clickLocked(one, 'middle'), true)
  assert.equal(Model.clickLocked(one, 'left'), false)
  assert.equal(Model.clickLocked({ left: 'panel', middle: 'panel', right: 'join' }, 'left'), false)
})

test('formatButton names the first button that cycles the format', () => {
  assert.equal(Model.formatButton({ left: 'panel', middle: 'join', right: 'format' }), 'right')
  assert.equal(Model.formatButton({ left: 'panel', middle: 'format', right: 'format' }), 'middle')
  assert.equal(Model.formatButton({ left: 'panel', middle: 'join', right: 'join' }), '')
})

test('announceTitleLimit keeps 8 to 60 characters and defaults the rest', () => {
  assert.equal(Model.announceTitleLimit(16), 16)
  assert.equal(Model.announceTitleLimit('33'), 33)
  assert.equal(Model.announceTitleLimit(7), 28)
  assert.equal(Model.announceTitleLimit(61), 28)
  assert.equal(Model.announceTitleLimit(null), 28)
  assert.equal(Model.announceTitleLimit('nonsense'), 28)
})

test('titleLimitChoices adds a hand-written length in its place', () => {
  assert.deepEqual(Model.titleLimitChoices(16), [12, 16, 20, 28, 40])
  assert.deepEqual(Model.titleLimitChoices(33), [12, 16, 20, 28, 33, 40])
  assert.deepEqual(Model.titleLimitChoices(8), [8, 12, 16, 20, 28, 40])
})

test('eventProgress: how far through the event, minutes left rounded up, and the end', () => {
  const event = EVENTS[0]  // 13:00 to 13:45
  assert.deepEqual(Model.eventProgress(event, START + 15 * MIN), { done: 1 / 3, leftMinutes: 30, endMs: START + 45 * MIN })
  assert.equal(Model.eventProgress(event, START + 44 * MIN + 30000).leftMinutes, 1)
  assert.equal(Model.eventProgress(event, START - 5 * MIN).done, 0)
  assert.equal(Model.eventProgress(event, START + 60 * MIN).done, 1)
  assert.equal(Model.eventProgress({ ...event, end: event.start }, START).done, 0)
})

test('clockFormatRing cleans and deduplicates fallback candidates without configuredList', () => {
  const ring = Model.clockFormatRing('  HH:mm  ', '  HH:mm:ss  ', PRESETS, '  dddd   HH:mm  ')
  assert.equal(ring.filter(f => f === 'dddd HH:mm').length, 1)
  assert.equal(ring.filter(f => f === 'HH:mm').length, 1)
  assert.equal(ring[ring.length - 1], 'HH:mm:ss')
  assert.equal(ring.length, PRESETS.length + 1)

  const vRing = Model.clockFormatRing('HH\nmm\n', ' ddd\n HH \nmm ', VERTICAL, '\nHH\n—\nmm\n')
  assert.equal(vRing.filter(f => f === 'HH\n—\nmm').length, 1)
  assert.equal(vRing.filter(f => f === 'HH\nmm').length, 1)
  assert.equal(vRing[vRing.length - 1], 'ddd\nHH\nmm')
  assert.equal(vRing.length, VERTICAL.length + 1)

  assert.deepEqual(Model.clockFormatRing('', '   ', [], '\n\t'), ['HH:mm'])
  assert.deepEqual(Model.clockFormatRing(null, 123, null, undefined), ['HH:mm'])
})

test('clockFormatRing with uncleaned custom and alt aligns move and remove indices', () => {
  const ring = Model.clockFormatRing('dddd  HH:mm', 'HH:mm:ss', PRESETS, 'dddd  HH:mm')
  assert.equal(ring.length, PRESETS.length + 1)
  const altIndex = ring.indexOf('HH:mm:ss')
  assert.equal(altIndex, PRESETS.length)

  const moved = Model.moveClockFormatValues(ring, altIndex, 0, 'dddd  HH:mm')
  assert.ok(moved)
  assert.equal(moved.formats[0], 'HH:mm:ss')
  assert.equal(moved.format, 'dddd HH:mm')

  const removed = Model.removeClockFormatValues('HH:mm:ss', ring, 'dddd  HH:mm')
  assert.ok(removed)
  assert.equal(removed.formats.length, ring.length - 1)
  assert.equal(removed.formats.indexOf('HH:mm:ss'), -1)
  assert.equal(removed.format, 'dddd HH:mm')
})

test('nextClockFormat handles dirty current, unknown current, single/empty/null rings, and full cycles', () => {
  const hRing = ['dddd HH:mm', 'HH:mm', 'HH:mm:ss']
  assert.equal(Model.nextClockFormat(hRing, '  dddd   HH:mm  '), 'HH:mm')
  assert.equal(Model.nextClockFormat(hRing, '  HH:mm\n'), 'HH:mm:ss')
  assert.equal(Model.nextClockFormat(hRing, 'external-fmt'), 'dddd HH:mm')
  assert.equal(Model.nextClockFormat(['HH:mm'], 'HH:mm'), 'HH:mm')
  assert.equal(Model.nextClockFormat(['HH:mm'], '  HH:mm  '), 'HH:mm')
  assert.equal(Model.nextClockFormat([], 'HH:mm'), '')
  assert.equal(Model.nextClockFormat(null, 'HH:mm'), '')

  let hCur = hRing[0]
  const hSeen = []
  for (let i = 0; i < hRing.length; i++) {
    hCur = Model.nextClockFormat(hRing, hCur)
    hSeen.push(hCur)
  }
  assert.deepEqual(hSeen, ['HH:mm', 'HH:mm:ss', 'dddd HH:mm'])

  const vRing = VERTICAL.slice()
  let vCur = vRing[0]
  const vSeen = []
  for (let i = 0; i < vRing.length; i++) {
    vCur = Model.nextClockFormat(vRing, vCur)
    vSeen.push(vCur)
  }
  assert.deepEqual(vSeen, vRing.slice(1).concat([vRing[0]]))
  assert.equal(Model.nextClockFormat(vRing, '  HH\n—\nmm\n'), vRing[1])
})

test('configuredClockFormats handles non-arrays, non-strings, CRLF, tabs, blank lines, unicode, quotes, and markup', () => {
  assert.deepEqual(Model.configuredClockFormats(null), [])
  assert.deepEqual(Model.configuredClockFormats({}), [])
  assert.deepEqual(Model.configuredClockFormats(123), [])
  assert.deepEqual(Model.configuredClockFormats(true), [])
  assert.deepEqual(
    Model.configuredClockFormats([
      true,
      false,
      { a: 1 },
      ['HH:mm'],
      'HH\r\nmm\r\n',
      '\tHH:mm\t  ss ',
      '\nHH\n\nmm\n',
      'HH\n—\nmm',
      "'it''s' HH:mm",
      "'<b>' HH:mm"
    ]),
    ['HH\nmm', 'HH:mm ss', 'HH\n\nmm', 'HH\n—\nmm', "'it''s' HH:mm", "'<b>' HH:mm"]
  )
})

test('addClockFormatValues cleans dirty rings, vertical whitespace, rejects invalid/duplicates, preserves markup', () => {
  const dirtyRing = ['  dddd   HH:mm ', '', 99, 'HH:mm']
  assert.deepEqual(Model.addClockFormatValues('\n  HH\n  mm  \n', dirtyRing), {
    formats: ['dddd HH:mm', 'HH:mm', 'HH\nmm'],
    custom: undefined,
    format: 'HH\nmm'
  })
  assert.equal(Model.addClockFormatValues('  dddd   HH:mm  ', dirtyRing), null)
  assert.equal(Model.addClockFormatValues(null, dirtyRing), null)
  assert.equal(Model.addClockFormatValues(undefined, dirtyRing), null)
  assert.equal(Model.addClockFormatValues('  \r\n\t  ', dirtyRing), null)
  assert.deepEqual(Model.addClockFormatValues("'<b>' HH:mm", ['HH:mm']), {
    formats: ['HH:mm', "'<b>' HH:mm"],
    custom: undefined,
    format: "'<b>' HH:mm"
  })
})

test('removeClockFormatValues covers boundary indices, normalization, external current, invalid rings, and vertical targets', () => {
  const ring = ['dddd HH:mm', 'HH:mm', 'h:mm AP']
  assert.deepEqual(Model.removeClockFormatValues('dddd HH:mm', ring, 'dddd HH:mm'), {
    formats: ['HH:mm', 'h:mm AP'],
    custom: undefined,
    format: 'HH:mm'
  })
  assert.deepEqual(Model.removeClockFormatValues('h:mm AP', ring, 'h:mm AP'), {
    formats: ['dddd HH:mm', 'HH:mm'],
    custom: undefined,
    format: 'HH:mm'
  })
  assert.deepEqual(Model.removeClockFormatValues('h:mm AP', ring, '  dddd   HH:mm  '), {
    formats: ['dddd HH:mm', 'HH:mm'],
    custom: undefined,
    format: 'dddd HH:mm'
  })
  assert.deepEqual(Model.removeClockFormatValues('h:mm AP', ring, 'external  fmt'), {
    formats: ['dddd HH:mm', 'HH:mm'],
    custom: undefined,
    format: 'external  fmt'
  })
  const downToOne = Model.removeClockFormatValues('HH:mm', ['dddd HH:mm', 'HH:mm'], 'dddd HH:mm')
  assert.deepEqual(downToOne, { formats: ['dddd HH:mm'], custom: undefined, format: 'dddd HH:mm' })
  assert.equal(Model.removeClockFormatValues('dddd HH:mm', downToOne.formats, downToOne.format), null)
  assert.equal(Model.removeClockFormatValues('HH:mm', [], 'HH:mm'), null)
  assert.equal(Model.removeClockFormatValues('HH:mm', 'not-an-array', 'HH:mm'), null)
  assert.deepEqual(Model.removeClockFormatValues('HH\nmm\n', ['HH\n—\nmm', 'HH\nmm'], 'HH\n—\nmm'), {
    formats: ['HH\n—\nmm'],
    custom: undefined,
    format: 'HH\n—\nmm'
  })
})

test('resetClockFormatsValues clears alt and handles vertical presets and empty/custom current', () => {
  assert.deepEqual(Model.resetClockFormatsValues('  HH\n—\nmm\n', VERTICAL, "HH\n—\nmm"), {
    formats: undefined,
    custom: undefined,
    alt: undefined,
    format: 'HH\n—\nmm'
  })
  assert.deepEqual(Model.resetClockFormatsValues('custom\nfmt', VERTICAL, "HH\n—\nmm"), {
    formats: undefined,
    custom: undefined,
    alt: undefined,
    format: 'HH\n—\nmm'
  })
  assert.deepEqual(Model.resetClockFormatsValues('', PRESETS, 'dddd HH:mm'), {
    formats: undefined,
    custom: undefined,
    alt: undefined,
    format: 'dddd HH:mm'
  })
})

test('moveClockFormatValues normalizes kept current, preserves external current, and rejects invalid inputs', () => {
  const ring = ['dddd HH:mm', 'HH:mm', 'h:mm AP']
  assert.deepEqual(Model.moveClockFormatValues(ring, 0, 2, '  HH:mm  '), {
    formats: ['HH:mm', 'h:mm AP', 'dddd HH:mm'],
    custom: undefined,
    format: 'HH:mm'
  })
  assert.deepEqual(Model.moveClockFormatValues(ring, 0, 2, 'external  fmt'), {
    formats: ['HH:mm', 'h:mm AP', 'dddd HH:mm'],
    custom: undefined,
    format: 'external  fmt'
  })
  assert.equal(Model.moveClockFormatValues(ring, Infinity, 1, 'HH:mm'), null)
  assert.equal(Model.moveClockFormatValues(ring, -Infinity, 1, 'HH:mm'), null)
  assert.equal(Model.moveClockFormatValues(ring, null, 1, 'HH:mm'), null)
  assert.equal(Model.moveClockFormatValues(ring, 0, undefined, 'HH:mm'), null)
  assert.equal(Model.moveClockFormatValues('not-an-array', 0, 1, 'HH:mm'), null)
})

test('clockFormatDropTarget handles bounds, midpoints, row jitter, 3+ mixed-height rows, invalid fromIndex, and no-op slots', () => {
  const row = [
    { x: 0, y: 0, width: 100, height: 24 },
    { x: 106, y: 1, width: 100, height: 24 },
    { x: 212, y: 0, width: 100, height: 24 }
  ]
  assert.deepEqual(Model.clockFormatDropTarget(row, 2, -20, -10), { toIndex: 0, anchorIndex: 0, after: false })
  // Exact midpoint of chip 1 (106 + 100 / 2 = 156): < 156 selects slot 1, == 156 selects slot 2.
  assert.deepEqual(Model.clockFormatDropTarget(row, 0, 155, 12), { toIndex: 0, anchorIndex: 1, after: false })
  assert.deepEqual(Model.clockFormatDropTarget(row, 0, 156, 12), { toIndex: 1, anchorIndex: 2, after: false })
  // Adjacent no-op slots around fromIndex = 1 (slot 1 and slot 2).
  assert.deepEqual(Model.clockFormatDropTarget(row, 1, 155, 12), { toIndex: 1, anchorIndex: 1, after: false })
  assert.deepEqual(Model.clockFormatDropTarget(row, 1, 156, 12), { toIndex: 1, anchorIndex: 2, after: false })

  // 2px y delta creates a new row.
  const twoPxRows = [
    { x: 0, y: 0, width: 100, height: 24 },
    { x: 106, y: 2, width: 100, height: 24 }
  ]
  assert.deepEqual(Model.clockFormatDropTarget(twoPxRows, 0, 5, 25), { toIndex: 0, anchorIndex: 1, after: false })
  assert.deepEqual(Model.clockFormatDropTarget(twoPxRows, 0, 200, 25), { toIndex: 1, anchorIndex: 1, after: true })

  // 3 rows of mixed-height vertical chips.
  const threeRows = [
    { x: 0, y: 0, width: 60, height: 60 },
    { x: 66, y: 0, width: 60, height: 32 },
    { x: 0, y: 66, width: 60, height: 40 },
    { x: 66, y: 66, width: 60, height: 70 },
    { x: 0, y: 142, width: 60, height: 28 },
    { x: 66, y: 142, width: 60, height: 50 }
  ]
  assert.deepEqual(Model.clockFormatDropTarget(threeRows, 0, 10, 150), { toIndex: 3, anchorIndex: 4, after: false })
  assert.deepEqual(Model.clockFormatDropTarget(threeRows, 0, 200, 300), { toIndex: 5, anchorIndex: 5, after: true })
  assert.deepEqual(Model.clockFormatDropTarget(threeRows, 5, 50, 90), { toIndex: 3, anchorIndex: 3, after: false })

  assert.equal(Model.clockFormatDropTarget(row, '0', 10, 10), null)
  assert.equal(Model.clockFormatDropTarget(row, NaN, 10, 10), null)
  assert.equal(Model.clockFormatDropTarget(row, Infinity, 10, 10), null)
})

test('clockNeedsSeconds handles escaped quotes, vertical lines, and trailing quoted s', () => {
  assert.equal(Model.clockNeedsSeconds("'a''s' HH:mm"), false)
  assert.equal(Model.clockNeedsSeconds("''ss"), true)
  assert.equal(Model.clockNeedsSeconds('ddd\nHH\nmm\nss'), true)
  assert.equal(Model.clockNeedsSeconds("HH:mm 's'"), false)
})

test('adoptedCustomFormat and defaultClockFormat handle dirty and invalid configured lists', () => {
  const hAlt = Model.defaultAltClockFormat(false)
  const vAlt = Model.defaultAltClockFormat(true)
  assert.equal(Model.defaultClockFormat(false, [null, '  ', true, '  HH:mm  ss  ']), 'HH:mm ss')
  assert.equal(Model.defaultClockFormat(true, [false, {}, '\nHH\nmm\n']), 'HH\nmm')
  assert.equal(Model.defaultClockFormat(false, [null, '   ']), Model.defaultClockFormat(false))
  assert.equal(Model.defaultClockFormat(true, {}), Model.defaultClockFormat(true))

  assert.equal(Model.adoptedCustomFormat('HH:mm:ss', '', hAlt, PRESETS, [null, '  dddd HH:mm  ']), '')
  assert.equal(Model.adoptedCustomFormat('HH:mm:ss', 'custom', hAlt, PRESETS, [42, 'HH:mm']), 'custom')
  assert.equal(Model.adoptedCustomFormat('HH:mm:ss', '', hAlt, PRESETS, [null, '  ']), 'HH:mm:ss')
  assert.equal(Model.adoptedCustomFormat('ddd\nHH\nmm', '', vAlt, VERTICAL, [false, 'HH\nmm\n']), '')
  assert.equal(Model.adoptedCustomFormat('ddd\nHH\nmm', '', vAlt, VERTICAL, {}), 'ddd\nHH\nmm')
})

test('selectClockFormatValues keeps a hand-written format when the user picks another one', () => {
  const alt = Model.defaultAltClockFormat(false)
  const mine = 'ddd d MMM HH:mm:ss'
  const values = Model.selectClockFormatValues('HH:mm', mine, '', alt, PRESETS, [])
  assert.deepEqual(values, { format: 'HH:mm', custom: mine })
  assert.ok(Model.clockFormatRing(values.format, alt, PRESETS, values.custom, []).includes(mine))
})

test('selectClockFormatValues stores only the format when there is nothing to keep', () => {
  const alt = Model.defaultAltClockFormat(false)
  assert.deepEqual(Model.selectClockFormatValues('HH:mm', 'dddd HH:mm', '', alt, PRESETS, []), { format: 'HH:mm' })
  assert.deepEqual(Model.selectClockFormatValues('HH:mm', 'HH:mm:ss', 'HH:mm:ss', alt, PRESETS, []), { format: 'HH:mm' })
  assert.deepEqual(Model.selectClockFormatValues('HH:mm', 'HH:mm:ss', '', alt, PRESETS, ['HH:mm', 'dddd HH:mm']), { format: 'HH:mm' })
})

test('dynamic clock format text sinks stay PlainText in QML files', () => {
  const root = path.join(__dirname, '..')
  const barSettings = fs.readFileSync(path.join(root, 'BarSettings.qml'), 'utf8')
  const formatList = fs.readFileSync(path.join(root, 'ClockFormatList.qml'), 'utf8')
  const barWidget = fs.readFileSync(path.join(root, 'BarWidget.qml'), 'utf8')

  // Return the exact `{ ... }` block for the first match of openPattern, so
  // assertions cannot pass by matching text in a different element.
  const qmlBlock = (source, openPattern) => {
    const match = openPattern.exec(source)
    assert.ok(match, `missing QML block for ${openPattern}`)
    const start = source.indexOf('{', match.index)
    assert.notEqual(start, -1, `missing opening brace for ${openPattern}`)
    let i = start
    let depth = 0
    let quote = ''
    while (i < source.length) {
      const ch = source[i]
      const next = source[i + 1]
      if (quote) {
        if (ch === '\\') { i += 2; continue }
        if (ch === quote) quote = ''
        i++
        continue
      }
      if (ch === '/' && next === '/') {
        const nl = source.indexOf('\n', i)
        i = nl === -1 ? source.length : nl + 1
        continue
      }
      if (ch === '/' && next === '*') {
        const end = source.indexOf('*/', i + 2)
        i = end === -1 ? source.length : end + 2
        continue
      }
      if (ch === '"' || ch === "'" || ch === '`') { quote = ch; i++; continue }
      if (ch === '{') depth++
      else if (ch === '}') {
        depth--
        if (depth === 0) return source.slice(start, i + 1)
      }
      i++
    }
    assert.fail(`unclosed QML block for ${openPattern}`)
  }

  const typedPreview = qmlBlock(barSettings, /Text\s*\{(?=[^{}]*text:\s*"→ "\s*\+\s*root\.render\(root\.typed\))/s)
  assert.match(typedPreview, /textFormat:\s*Text\.PlainText/)

  const stackField = qmlBlock(barSettings, /TextEdit\s*\{\s*id:\s*stackField\b/)
  assert.match(stackField, /textFormat:\s*TextEdit\.PlainText/)

  const typedLines = qmlBlock(barSettings, /Repeater\s*\{\s*model:\s*root\.vertical\s*\?\s*root\.render\(root\.typed\)\.split\("\\n"\)\s*:\s*\[\]/)
  assert.match(qmlBlock(typedLines, /Text\s*\{/), /textFormat:\s*Text\.PlainText/)

  const sampleFormats = qmlBlock(barSettings, /Text\s*\{(?=[^{}]*text:\s*\(root\.vertical\b)/s)
  assert.match(sampleFormats, /textFormat:\s*Text\.PlainText/)
  assert.match(sampleFormats, /root\.render\(format\)/)

  const chipLine = qmlBlock(formatList, /Text\s*\{\s*id:\s*chipLine\b/)
  assert.match(chipLine, /textFormat:\s*Text\.PlainText/)
  assert.match(chipLine, /text:\s*root\.render\(chip\.formatValue\)/)

  const chipLines = qmlBlock(formatList, /Repeater\s*\{\s*model:\s*root\.vertical\s*\?\s*root\.render\(chip\.formatValue\)\.split\("\\n"\)\s*:\s*\[\]/)
  assert.match(qmlBlock(chipLines, /Text\s*\{/), /textFormat:\s*Text\.PlainText/)

  const dragGhostText = qmlBlock(formatList, /Text\s*\{(?=[^{}]*text:\s*root\.dragFrom\s*>=\s*0\s*\?\s*root\.render\(root\.dragFormat\)\s*:\s*"")/s)
  assert.match(dragGhostText, /textFormat:\s*Text\.PlainText/)

  const dragGhostLines = qmlBlock(formatList, /Repeater\s*\{\s*model:\s*root\.vertical\s*&&\s*root\.dragFrom\s*>=\s*0\s*\?\s*root\.render\(root\.dragFormat\)\.split\("\\n"\)\s*:\s*\[\]/)
  assert.match(qmlBlock(dragGhostLines, /Text\s*\{/), /textFormat:\s*Text\.PlainText/)

  const barText = qmlBlock(barWidget, /component\s+BarText:\s*Text\s*\{/)
  assert.match(barText, /textFormat:\s*Text\.PlainText/)

  const chipLabel = qmlBlock(barWidget, /Text\s*\{\s*id:\s*chipLabel\b/)
  assert.match(chipLabel, /textFormat:\s*Text\.PlainText/)
})
