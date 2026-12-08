const test = require('node:test')
const assert = require('node:assert')
const { loadQmlJs } = require('./load-qml-js.js')
const { localIso } = require('./local-time.js')

const Model = loadQmlJs('Model.js')

const DAY = '2026-12-08'
const clock = (ms) => {
  const d = new Date(ms)
  return String(d.getHours()).padStart(2, '0') + ':' + String(d.getMinutes()).padStart(2, '0')
}

const allDay = (title) => ({
  id: title, title, allDay: true, dateKey: DAY, start: DAY, end: '2026-12-09',
  calendarId: 'me', calendarName: 'Me'
})
const timed = (title, startHour, endHour, startDay = 8) => ({
  id: title, title, allDay: false, dateKey: DAY,
  start: localIso(2026, 11, startDay, startHour, 0), end: localIso(2026, 11, 8, endHour, 0),
  calendarId: 'me', calendarName: 'Me'
})

const NOON = new Date(2026, 11, 8, 12, 0).getTime()
const preview = (events, limit = 5) => Model.dayPreview(Model.indexEventsByDate(events), DAY, limit, NOON)
const shape = (result) => ({
  rows: result.rows.map((r) => [r.title, r.allDay, r.startMs === null ? null : clock(r.startMs), r.past]),
  more: result.more
})

test('dayPreview: all-day events first, then timed ones by start time', () => {
  const result = preview([timed('Review', 14, 15), allDay('Retreat'), timed('Standup', 10, 11)])
  assert.deepEqual(shape(result), {
    rows: [['Retreat', true, null, false], ['Standup', false, '10:00', true], ['Review', false, '14:00', false]],
    more: 0
  })
})

test('dayPreview: cuts the list at the limit and counts the rest', () => {
  const events = [timed('a', 13, 14), timed('b', 14, 15), timed('c', 15, 16), timed('d', 16, 17)]
  assert.deepEqual(shape(preview(events, 2)), { rows: [['a', false, '13:00', false], ['b', false, '14:00', false]], more: 2 })
})

test('dayPreview: an event that started the day before has no start time', () => {
  assert.deepEqual(shape(preview([timed('Night shift', 22, 6, 7)])).rows, [['Night shift', false, null, true]])
})

test('dayPreview: keeps the calendar color of each event', () => {
  const [row] = preview([{ ...timed('Standup', 10, 11), color: '#4ea1d3' }]).rows
  assert.equal(row.color, '#4ea1d3')
})

test('dayPreview: a day without events gives no rows', () => {
  assert.deepEqual(preview([]), { rows: [], more: 0 })
})

test('dayPreview: marks the event that runs now', () => {
  const rows = preview([timed('Lunch', 11, 13), timed('Review', 14, 15)]).rows
  assert.deepEqual(rows.map((r) => [r.title, r.current]), [['Lunch', true], ['Review', false]])
})

test('dayPreview: an all-day event is never past, as in the agenda', () => {
  const nextDay = new Date(2026, 11, 9, 12, 0).getTime()
  const [row] = Model.dayPreview(Model.indexEventsByDate([allDay('Retreat')]), DAY, 5, nextDay).rows
  assert.equal(row.past, false)
})

test('dayPreview: flags a finished task and a declined event', () => {
  const rows = preview([
    { ...timed('✓ Send invoice', 9, 10) },
    { ...timed('Offsite', 14, 15), responseStatus: 'declined' },
    timed('Review', 16, 17)
  ]).rows
  assert.deepEqual(rows.map((r) => [r.title, r.done, r.declined]),
    [['Send invoice', true, false], ['Offsite', false, true], ['Review', false, false]])
})
