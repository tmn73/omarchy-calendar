const test = require('node:test')
const assert = require('node:assert')
const { loadQmlJs } = require('./load-qml-js.js')
const { localIso, localMs } = require('./local-time.js')

const Model = loadQmlJs('Model.js')

const item = (title, fromH, toH, toDay = 10) => ({
  title,
  startMs: localMs(2026, 7, 10, fromH, 0),
  endMs: localMs(2026, 7, toDay, toH, 0)
})

const shape = (blocks) => blocks.map((b) => [b.item.title, b.column, b.columns])

test('weekStartKey: the Monday or the Sunday the day belongs to', () => {
  assert.equal(Model.weekStartKey('2026-08-12', 1), '2026-08-10')
  assert.equal(Model.weekStartKey('2026-08-12', 0), '2026-08-09')
  assert.equal(Model.weekStartKey('2027-01-01', 1), '2026-12-28')
})

test('weekBlocks: overlapping events share the width, later ones get it back', () => {
  const blocks = Model.weekBlocks([item('a', 9, 11), item('b', 10, 12), item('c', 14, 15)], '2026-08-10')
  assert.deepEqual(shape(blocks), [['a', 0, 2], ['b', 1, 2], ['c', 0, 1]])
})

test('weekBlocks: an event over midnight is cut to each day', () => {
  const party = item('party', 22, 2, 11)
  const [evening] = Model.weekBlocks([party], '2026-08-10')
  assert.deepEqual([evening.top, evening.hours], [22, 2])
  const [morning] = Model.weekBlocks([party], '2026-08-11')
  assert.deepEqual([morning.top, morning.hours], [0, 2])
  assert.deepEqual(Model.weekBlocks([party], '2026-08-12'), [])
})

test('weekBlocks: a block sits on its clock hour on a DST day', () => {
  const tz = process.env.TZ
  process.env.TZ = 'Europe/Paris'
  try {
    const at = (h) => new Date(2027, 2, 28, h).getTime()
    const [spring] = Model.weekBlocks([{ title: 'm', startMs: at(10), endMs: at(11) }], '2027-03-28')
    assert.deepEqual([spring.top, spring.hours], [10, 1])
  } finally {
    if (tz === undefined) delete process.env.TZ
    else process.env.TZ = tz
  }
})

test('weekBlocks: past three columns the rest fold into one +N block', () => {
  const blocks = Model.weekBlocks(['a', 'b', 'c', 'd'].map((t) => item(t, 9, 10)), '2026-08-10')
  assert.deepEqual(shape(blocks.slice(0, 2)), [['a', 0, 3], ['b', 1, 3]])
  assert.deepEqual(blocks[2], { more: 2, column: 2, columns: 3, top: 9, hours: 1 })
})

test('weekBlocks: a caller with more room can show more columns', () => {
  const blocks = Model.weekBlocks(['a', 'b', 'c', 'd'].map((t) => item(t, 9, 10)), '2026-08-10', 6)
  assert.deepEqual(shape(blocks), [['a', 0, 4], ['b', 1, 4], ['c', 2, 4], ['d', 3, 4]])
})

test('calendarView: month, week, day in turn, and month for anything else', () => {
  assert.deepEqual(['month', 'week', 'day'].map(Model.nextCalendarView), ['week', 'day', 'month'])
  assert.equal(Model.calendarView('day'), 'day')
  assert.equal(Model.calendarView('year'), 'month')
  assert.equal(Model.calendarView(undefined), 'month')
})

test('weekBlocks: a pile of overlapping events stays linear', () => {
  const pile = Array.from({ length: 100000 }, (_, i) => item('e' + i, 9, 10))
  const began = Date.now()
  const blocks = Model.weekBlocks(pile, '2026-08-10')
  assert.ok(Date.now() - began < 500, 'took ' + (Date.now() - began) + ' ms')
  assert.deepEqual(blocks.map((b) => [b.more || b.item.title, b.column, b.columns]),
    [['e0', 0, 3], ['e1', 1, 3], [99998, 2, 3]])
})

const DAY = '2026-08-10'
const allDay = (title, extra = {}) => ({
  id: title, title, allDay: true, dateKey: DAY, start: DAY, end: '2026-08-11',
  calendarId: 'me', calendarName: 'Me', ...extra
})
const hidden = (events, shown = 2, nowMs = localMs(2026, 7, 10, 12, 0)) =>
  Model.hiddenAllDayPreview(Model.indexEventsByDate(events), DAY, shown, nowMs)

test('hiddenAllDayPreview: the all-day events past the ones the band shows', () => {
  const result = hidden([allDay('a'), allDay('b'), allDay('c'), allDay('d')])
  assert.deepEqual(result.rows.map((r) => [r.title, r.allDay]), [['c', true], ['d', true]])
  assert.equal(result.more, 0)
})

test('hiddenAllDayPreview: follows the band order, deadlines first and finished tasks last', () => {
  const events = [allDay('✓ Old task'), allDay('Retreat'), allDay('Deadline: Report'), allDay('Inbox', { calendarName: 'Todoist' })]
  const band = Model.sortedItems(Model.eventsForDateKey(Model.indexEventsByDate(events), DAY)).allDay
  assert.deepEqual(band.map((i) => i.displayTitle), ['Report', 'Retreat', 'Inbox', 'Old task'])
  assert.deepEqual(hidden(events).rows.map((r) => r.title), ['Inbox', 'Old task'])
})

test('hiddenAllDayPreview: nothing when the band has room, and never a timed event', () => {
  const timed = {
    id: 't', title: 'Standup', allDay: false, dateKey: DAY,
    start: localIso(2026, 7, 10, 9, 0), end: localIso(2026, 7, 10, 10, 0), calendarId: 'me', calendarName: 'Me'
  }
  assert.deepEqual(hidden([allDay('a'), allDay('b'), timed]).rows, [])
  assert.deepEqual(hidden([allDay('a'), allDay('b'), allDay('c'), timed]).rows.map((r) => r.title), ['c'])
})

test('hiddenAllDayPreview: keeps the color and the struck states', () => {
  const rows = hidden([
    allDay('a'), allDay('b'),
    allDay('Offsite', { color: '#4ea1d3', responseStatus: 'declined' }),
    allDay('✓ Send invoice')
  ]).rows
  assert.deepEqual(rows.map((r) => [r.title, r.color, r.done, r.declined, r.past]),
    [['Offsite', '#4ea1d3', false, true, false], ['Send invoice', '', true, false, false]])
})
