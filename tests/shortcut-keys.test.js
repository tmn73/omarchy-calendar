const test = require('node:test')
const assert = require('node:assert')
const { loadQmlJs } = require('./load-qml-js.js')

const Model = loadQmlJs('Model.js')

// XKB keycodes of the physical keys, as a US layout labels them.
const KEY = { w: 25, e: 26, t: 28, o: 32, bracketLeft: 34, bracketRight: 35, j: 44, k: 45, v: 55, n: 57, m: 58 }

test('a Latin layout keeps the character it types', () => {
  assert.strictEqual(Model.shortcutText('n', KEY.n, false), 'n')
  assert.strictEqual(Model.shortcutText('N', KEY.n, true), 'N')
  assert.strictEqual(Model.shortcutText('[', KEY.bracketLeft, false), '[')
})

test('a Latin layout that moves its letters is not read by position', () => {
  // AZERTY types "z" on the key a US layout labels "w".
  assert.strictEqual(Model.shortcutText('z', KEY.w, false), 'z')
  // German types "ü" on the key a US layout labels "[".
  assert.strictEqual(Model.shortcutText('ü', KEY.bracketLeft, false), 'ü')
})

test('a Cyrillic layout is read by the position of the key', () => {
  assert.strictEqual(Model.shortcutText('т', KEY.n, false), 'n')
  assert.strictEqual(Model.shortcutText('е', KEY.t, false), 't')
  assert.strictEqual(Model.shortcutText('у', KEY.e, false), 'e')
  assert.strictEqual(Model.shortcutText('о', KEY.j, false), 'j')
  assert.strictEqual(Model.shortcutText('л', KEY.k, false), 'k')
  assert.strictEqual(Model.shortcutText('ь', KEY.m, false), 'm')
  assert.strictEqual(Model.shortcutText('щ', KEY.o, false), 'o')
  assert.strictEqual(Model.shortcutText('м', KEY.v, false), 'v')
})

test('a capital letter gives the capital, as a Latin layout types it', () => {
  assert.strictEqual(Model.shortcutText('Т', KEY.n, true), 'N')
  // Caps Lock: a capital with no Shift.
  assert.strictEqual(Model.shortcutText('О', KEY.j, false), 'J')
})

test('a symbol typed with AltGr on a Latin layout is not a shortcut', () => {
  // German types the euro sign on the key a US layout labels "e".
  assert.strictEqual(Model.shortcutText('€', KEY.e, false), '€')
  assert.strictEqual(Model.shortcutText('…', KEY.v, false), '…')
})

test('the bracket keys follow Shift on a layout that types letters there', () => {
  assert.strictEqual(Model.shortcutText('х', KEY.bracketLeft, false), '[')
  assert.strictEqual(Model.shortcutText('ъ', KEY.bracketRight, false), ']')
  assert.strictEqual(Model.shortcutText('Х', KEY.bracketLeft, true), '{')
  assert.strictEqual(Model.shortcutText('Ъ', KEY.bracketRight, true), '}')
})

test('other scripts are read by position too', () => {
  assert.strictEqual(Model.shortcutText('ν', KEY.n, false), 'n') // Greek
  assert.strictEqual(Model.shortcutText('מ', KEY.n, false), 'n') // Hebrew
})

test('a key outside the letter rows, or no text at all, is left alone', () => {
  assert.strictEqual(Model.shortcutText('ё', 49, false), 'ё')
  assert.strictEqual(Model.shortcutText('', KEY.n, false), '')
  assert.strictEqual(Model.shortcutText(undefined, KEY.n, false), '')
})
