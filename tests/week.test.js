const test = require('node:test')
const assert = require('node:assert')
const { loadQmlJs } = require('./load-qml-js.js')
const { localMs } = require('./local-time.js')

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

test('weekBlocks: a pile of overlapping events stays linear', () => {
  const pile = Array.from({ length: 100000 }, (_, i) => item('e' + i, 9, 10))
  const began = Date.now()
  const blocks = Model.weekBlocks(pile, '2026-08-10')
  assert.ok(Date.now() - began < 500, 'took ' + (Date.now() - began) + ' ms')
  assert.deepEqual(blocks.map((b) => [b.more || b.item.title, b.column, b.columns]),
    [['e0', 0, 3], ['e1', 1, 3], [99998, 2, 3]])
})
