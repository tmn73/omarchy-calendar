const test = require('node:test')
const assert = require('node:assert/strict')
const { loadQmlJs } = require('./load-qml-js.js')

const Model = loadQmlJs('Model.js')

test('sanitizeHexInput normalizes leading hashes and whitespace', () => {
  assert.equal(Model.sanitizeHexInput(''), '')
  assert.equal(Model.sanitizeHexInput('   '), '')

  assert.equal(Model.sanitizeHexInput('#'), '#')
  assert.equal(Model.sanitizeHexInput('##'), '#')
  assert.equal(Model.sanitizeHexInput('##123456'), '#123456')
  assert.equal(Model.sanitizeHexInput('# #123456 '), '#123456')
  assert.equal(Model.sanitizeHexInput('###abcdef'), '#abcdef')

  assert.equal(Model.sanitizeHexInput('123456'), '#123456')
  assert.equal(Model.sanitizeHexInput(' 123456 '), '#123456')
  assert.equal(Model.sanitizeHexInput('f0a'), '#f0a')
  assert.equal(Model.sanitizeHexInput('a'), '#a')

  assert.equal(Model.sanitizeHexInput('#123456'), '#123456')
})

test('normalizeHexColor validates 6-digit and optional 3-digit hex colours', () => {
  assert.equal(Model.normalizeHexColor('#E78A4E'), '#e78a4e')
  assert.equal(Model.normalizeHexColor('  e78a4e  '), '#e78a4e')
  assert.equal(Model.normalizeHexColor('#E78A4E', false), '#e78a4e')
  assert.equal(Model.normalizeHexColor('#abc'), '#aabbcc')
  assert.equal(Model.normalizeHexColor('F0A', true), '#ff00aa')
  assert.equal(Model.normalizeHexColor('#abc', false), '')
  assert.equal(Model.normalizeHexColor(''), '')
  assert.equal(Model.normalizeHexColor('#12345'), '')
  assert.equal(Model.normalizeHexColor('#1234567'), '')
  assert.equal(Model.normalizeHexColor('#gggggg'), '')
  assert.equal(Model.normalizeHexColor(null), '')
})

test('normalizeCalendarColorSpec, calendarColorMap, sameColorMap and setCalendarColor', () => {
  assert.equal(Model.normalizeCalendarColorSpec('theme:accent'), 'theme:accent')
  assert.equal(Model.normalizeCalendarColorSpec(' theme:accent '), 'theme:accent')
  assert.equal(Model.normalizeCalendarColorSpec('theme: accent'), '')
  assert.equal(Model.normalizeCalendarColorSpec('  THEME:Blue  '), 'theme:blue')
  assert.equal(Model.normalizeCalendarColorSpec('theme:notacolor'), '')
  assert.equal(Model.normalizeCalendarColorSpec('#F0A'), '#ff00aa')
  assert.equal(Model.normalizeCalendarColorSpec('invalid'), '')

  const raw = {
    'gws:alice%40example.com:work@group.calendar.google.com': 'theme:cyan',
    'personal': '#ABCDEF',
    'bad': 'theme:bogus',
    '': '#123456',
    'empty': ''
  }
  const map = Model.calendarColorMap(raw)
  assert.deepEqual(map, {
    'work@group.calendar.google.com': 'theme:cyan',
    'personal': '#abcdef'
  })

  assert.deepEqual(Model.calendarColorMap(null), {})
  assert.deepEqual(Model.calendarColorMap([]), {})
  assert.equal(Model.sameColorMap(map, { personal: '#abcdef', 'work@group.calendar.google.com': 'theme:cyan' }), true)
  assert.equal(Model.sameColorMap(map, { personal: '#abcdef' }), false)
  assert.equal(Model.sameColorMap(null, undefined), true)
  assert.equal(Model.sameColorMap(map, { ...map, personal: '#000000' }), false)

  const updated = Model.setCalendarColor(map, 'gws:alice%40example.com:work@group.calendar.google.com', 'THEME:red')
  assert.equal(updated['work@group.calendar.google.com'], 'theme:red')
  assert.equal(map['work@group.calendar.google.com'], 'theme:cyan')

  const overwritten = Model.setCalendarColor(updated, 'personal', '#334455')
  assert.equal(overwritten.personal, '#334455')
  assert.equal(updated.personal, '#abcdef')

  const reset = Model.setCalendarColor(updated, 'work@group.calendar.google.com', '')
  assert.equal('work@group.calendar.google.com' in reset, false)
  assert.equal(reset.personal, '#abcdef')

  const cleared = Model.setCalendarColor(reset, 'personal', '')
  assert.deepEqual(cleared, {})

  const unchanged = Model.setCalendarColor(reset, '', '#112233')
  assert.deepEqual(unchanged, reset)
})

test('parseThemeColorsToml handles quotes, CRLF, comments, rejects mismatched quotes and non-hex values', () => {
  const toml = [
    'accent = #112233',
    "red = '#445566'",
    'green = "#778899" # inline comment',
    'blue = "#AABBCC"   ',
    'mismatched1 = "#112233\'',
    "mismatched2 = '#112233\"",
    'short_hex = "#abc"',
    'not_hex = "hello"',
    'mode = "dark"',
    'number = 42',
    'trailing_garbage = "#112233" extra'
  ].join('\r\n')

  const parsed = Model.parseThemeColorsToml(toml)
  assert.deepEqual(parsed, {
    accent: '#112233',
    red: '#445566',
    green: '#778899',
    blue: '#aabbcc'
  })
})

test('themeColorPalette handles dark, light, ANSI-only, monochrome and empty themes', () => {
  const catppuccin = `
mode = "dark"
accent = "#89b4fa"
red = "#f38ba8"
orange = "#fab387"
yellow = "#f9e2af"
green = "#a6e3a1"
cyan = "#94e2d5"
blue = "#89b4fa"
magenta = "#cba6f7"
brown = "#6e4c3e"
muted = "#6c7086"
`
  const darkPalette = Model.themeColorPalette(catppuccin)
  assert.equal(darkPalette.accent, '#89b4fa')
  assert.equal(darkPalette.magenta, '#cba6f7')
  assert.equal(darkPalette.brown, '#6e4c3e')

  const latte = `
mode = "light"
accent = "#1e66f5"
red = "#d20f39"
yellow = "#df8e1d"
green = "#40a02b"
cyan = "#179299"
blue = "#1e66f5"
magenta = "#8839ef"
muted = "#8c8fa1"
`
  const lightPalette = Model.themeColorPalette(latte)
  assert.equal(lightPalette.red, '#d20f39')
  assert.equal(lightPalette.blue, '#1e66f5')
  assert.equal(lightPalette.orange, Model.mixHexColors('#d20f39', '#df8e1d', 0.5))

  const white = `
mode = "light"
foreground = "#000000"
background = "#ffffff"
accent = "#0055aa"
red = "#cc0000"
`
  const whitePalette = Model.themeColorPalette(white, { warning: '#bb8800', muted: '#777777' })
  assert.equal(whitePalette.accent, '#0055aa')
  assert.equal(whitePalette.red, '#cc0000')
  assert.equal(whitePalette.yellow, '#bb8800')
  assert.equal(whitePalette.muted, '#777777')

  const solitude = `
foreground = "#d0d0d0"
background = "#121212"
color8 = "#666666"
`
  const monoPalette = Model.themeColorPalette(solitude, {
    accent: '#888888',
    urgent: '#aaaaaa',
    warning: '#999999',
    muted: '#555555'
  })
  assert.equal(monoPalette.accent, '#888888')
  assert.equal(monoPalette.red, '#aaaaaa')
  assert.equal(monoPalette.yellow, '#999999')
  assert.equal(monoPalette.muted, '#666666')

  const fallbackOnly = Model.themeColorPalette('', {
    accent: '#123456',
    urgent: '#aa1122',
    warning: '#ccaa11',
    muted: '#444444'
  })
  assert.equal(fallbackOnly.accent, '#123456')
  assert.equal(fallbackOnly.red, '#aa1122')
  assert.equal(fallbackOnly.yellow, '#ccaa11')
  assert.equal(fallbackOnly.muted, '#444444')
})

test('mixHexColors handles missing colors and clamps out-of-range or NaN weights', () => {
  assert.equal(Model.mixHexColors('', ''), '#808080')
  assert.equal(Model.mixHexColors('#112233', ''), '#112233')
  assert.equal(Model.mixHexColors('', '#445566'), '#445566')
  assert.equal(Model.mixHexColors('#000000', '#ffffff', -0.5), '#000000')
  assert.equal(Model.mixHexColors('#000000', '#ffffff', 1.5), '#ffffff')
  assert.equal(Model.mixHexColors('#000000', '#ffffff', NaN), '#808080')
})

test('parseThemeColorsToml and themeColorPalette handle named, ANSI and empty themes', () => {
  const gruvbox = `
mode = "dark"
accent = "#e78a4e" # inline comment
red = '#ea6962'
yellow = "#d8a657"
orange = "#e78a4e"
green = "#a9b665"
cyan = "#89b482"
blue = "#7daea3"
magenta = "#d3869b"
brown = "#744527"
muted = "#928374"
`
  const parsed = Model.parseThemeColorsToml(gruvbox)
  assert.equal(parsed.accent, '#e78a4e')
  assert.equal(parsed.red, '#ea6962')
  assert.equal(parsed.brown, '#744527')
  assert.equal(parsed.mode, undefined)

  const palette = Model.themeColorPalette(gruvbox)
  assert.equal(palette.accent, '#e78a4e')
  assert.equal(palette.orange, '#e78a4e')
  assert.equal(palette.brown, '#744527')
  assert.equal(palette.blue, '#7daea3')

  const flexoki = `
color1 = "#D14D41"
color2 = "#879A39"
color3 = "#D0A215"
color4 = "#4385BE"
color5 = "#CE5D97"
color6 = "#3AA99F"
color8 = "#6F6E69"
`
  const ansiPalette = Model.themeColorPalette(flexoki, { accent: '#4385be' })
  assert.equal(ansiPalette.red, '#d14d41')
  assert.equal(ansiPalette.green, '#879a39')
  assert.equal(ansiPalette.yellow, '#d0a215')
  assert.equal(ansiPalette.blue, '#4385be')
  assert.equal(ansiPalette.magenta, '#ce5d97')
  assert.equal(ansiPalette.cyan, '#3aa99f')
  assert.equal(ansiPalette.muted, '#6f6e69')
  assert.equal(ansiPalette.accent, '#4385be')
  assert.equal(ansiPalette.orange, Model.mixHexColors('#d14d41', '#d0a215', 0.5))
  assert.equal(ansiPalette.brown, Model.mixHexColors(ansiPalette.orange, '#6f6e69', 0.45))

  const empty = Model.themeColorPalette('')
  assert.equal(empty.red, '#ea6962')
  assert.equal(empty.accent, '#7daea3')
  assert.equal(empty.muted, '#928374')
})

test('resolveCalendarColor, applyCalendarColors and calendarsWithColors preserve rawDoc', () => {
  const paletteA = Model.themeColorPalette({ accent: '#112233', green: '#22aa44' })
  const paletteB = Model.themeColorPalette({ accent: '#445566', green: '#88cc99' })

  assert.equal(Model.resolveCalendarColor('theme:green', paletteA, '#999999'), '#22aa44')
  assert.equal(Model.resolveCalendarColor('theme:green', paletteB, '#999999'), '#88cc99')
  assert.equal(Model.resolveCalendarColor('theme:magenta', { accent: '#123456' }, '#999999'), '#123456')
  assert.equal(Model.resolveCalendarColor('theme:magenta', {}, '#999999'), '#999999')
  assert.equal(Model.resolveCalendarColor('#fed', paletteA, '#999999'), '#ffeedd')
  assert.equal(Model.resolveCalendarColor('', paletteA, '#ABCDEF'), '#abcdef')

  const rawDoc = {
    version: 1,
    events: [
      { id: '1', calendarId: 'gws:alice%40example.com:work', calendarName: 'Work', color: '#111111' },
      { id: '2', calendarId: 'home', calendarName: 'Home', color: '#222222' },
      { id: '3', calendarId: 'other', calendarName: 'Other', color: '#333333' }
    ],
    writableCalendars: [
      { id: 'gws:alice%40example.com:work', name: 'Work', color: '#111111' },
      { id: 'other', name: 'Other', color: '#333333' }
    ]
  }

  assert.equal(Model.applyCalendarColors(rawDoc, {}, paletteA), rawDoc)
  assert.equal(Model.applyCalendarColors(null, { work: '#ff0000' }, paletteA), null)

  const colorMap = { work: 'theme:green', home: '#123456' }
  const docA = Model.applyCalendarColors(rawDoc, colorMap, paletteA)
  assert.notEqual(docA, rawDoc)
  assert.equal(rawDoc.events[0].color, '#111111')
  assert.equal(rawDoc.writableCalendars[0].color, '#111111')
  assert.equal(docA.events[0].color, '#22aa44')
  assert.equal(docA.events[1].color, '#123456')
  assert.equal(docA.events[2].color, '#333333')
  assert.equal(docA.events[2], rawDoc.events[2])
  assert.equal(docA.writableCalendars[0].color, '#22aa44')
  assert.equal(docA.writableCalendars[1].color, '#333333')

  const docB = Model.applyCalendarColors(rawDoc, colorMap, paletteB)
  assert.equal(docB.events[0].color, '#88cc99')
  assert.equal(docB.events[1].color, '#123456')

  const cals = Model.calendarsWithColors(rawDoc, colorMap, paletteA)
  assert.deepEqual(cals, [
    { id: 'home', name: 'Home', defaultColor: '#222222', colorSpec: '#123456', color: '#123456' },
    { id: 'other', name: 'Other', defaultColor: '#333333', colorSpec: '', color: '#333333' },
    { id: 'work', name: 'Work', defaultColor: '#111111', colorSpec: 'theme:green', color: '#22aa44' }
  ])

  assert.deepEqual(Model.calendarsWithColors(null, colorMap, paletteA), [])

  const emptyColorDoc = {
    events: [
      { id: '10', calendarId: 'no-color', calendarName: 'NoColor', color: '' }
    ]
  }
  assert.deepEqual(Model.calendarsWithColors(emptyColorDoc, {}, paletteA), [
    { id: 'no-color', name: 'NoColor', defaultColor: '', colorSpec: '', color: '' }
  ])
  assert.deepEqual(Model.calendarsWithColors(emptyColorDoc, { 'no-color': '#abcdef' }, paletteA), [
    { id: 'no-color', name: 'NoColor', defaultColor: '', colorSpec: '#abcdef', color: '#abcdef' }
  ])
})

test('applyCalendarColors handles edge cases without mutating input', () => {
  const palette1 = Model.themeColorPalette({ accent: '#111111', blue: '#224488' })
  const palette2 = Model.themeColorPalette({ accent: '#999999', blue: '#4488cc' })

  const doc = {
    events: [
      null,
      { id: '1', calendarId: 'empty-color', calendarName: 'Empty', color: '' },
      { id: '2', calendarId: 'upper', calendarName: 'Upper', color: '#ABCDEF' },
      { id: '3', calendarId: 'gws:user%40example.com:team@group.calendar.google.com', calendarName: 'Team', color: '#000000' },
      { id: '4', calendarId: 'local-1', calendarName: 'Local', color: '#121212' }
    ],
    writableCalendars: 'not-an-array'
  }
  const map = {
    'empty-color': 'theme:blue',
    'upper': '#abcdef',
    'team@group.calendar.google.com': 'theme:blue',
    'local-1': '#334455'
  }
  const snapshot = JSON.stringify(doc)
  const applied1 = Model.applyCalendarColors(doc, map, palette1)
  assert.equal(JSON.stringify(doc), snapshot)
  assert.equal(applied1.events[0], null)
  assert.equal(applied1.events[1].color, '#224488')
  assert.equal(applied1.events[2].color, '#abcdef')
  assert.equal(applied1.events[3].color, '#224488')
  assert.equal(applied1.events[4].color, '#334455')
  assert.equal(applied1.writableCalendars, 'not-an-array')

  const applied2 = Model.applyCalendarColors(doc, map, palette2)
  assert.equal(applied2.events[3].color, '#4488cc')
  assert.equal(applied2.events[4].color, '#334455')

  const docWithNullWritable = {
    events: [],
    writableCalendars: [
      null,
      { id: 'gws:user%40example.com:team@group.calendar.google.com', name: 'Team', color: '' }
    ]
  }
  const appliedNull = Model.applyCalendarColors(docWithNullWritable, map, palette1)
  assert.equal(appliedNull.writableCalendars[0], null)
  assert.equal(appliedNull.writableCalendars[1].color, '#224488')
  assert.equal(docWithNullWritable.writableCalendars[1].color, '')

  const docMissingWritable = {
    events: [{ id: '1', calendarId: 'local-1', calendarName: 'Local', color: '#121212' }]
  }
  const appliedMissing = Model.applyCalendarColors(docMissingWritable, map, palette1)
  assert.equal(appliedMissing.events[0].color, '#334455')
  assert.equal('writableCalendars' in appliedMissing, false)
})

test('hexToHsv and hsvToHex handle primaries, neutrals, h=1 wrap and round-trips', () => {
  assert.deepEqual(Model.hexToHsv('#000000'), { h: 0, s: 0, v: 0 })
  assert.deepEqual(Model.hexToHsv('#ffffff'), { h: 0, s: 0, v: 1 })
  const gray = Model.hexToHsv('#808080')
  assert.equal(gray.s, 0)
  assert.ok(Math.abs(gray.v - 128 / 255) < 1e-6)

  assert.equal(Model.hsvToHex(0, 1, 1), '#ff0000')
  assert.equal(Model.hsvToHex(1, 1, 1), '#ff0000')
  assert.equal(Model.hsvToHex(1 / 3, 1, 1), '#00ff00')
  assert.equal(Model.hsvToHex(2 / 3, 1, 1), '#0000ff')
  assert.equal(Model.hsvToHex(0.5, 0, 0), '#000000')
  assert.equal(Model.hsvToHex(0.5, 0, 1), '#ffffff')

  const samples = ['#ff0000', '#00ff00', '#0000ff', '#ffff00', '#00ffff', '#ff00ff', '#e78a4e', '#7daea3', '#744527', '#808080', '#000000', '#ffffff']
  for (const hex of samples) {
    const hsv = Model.hexToHsv(hex)
    const back = Model.hsvToHex(hsv.h, hsv.s, hsv.v)
    for (let offset = 1; offset <= 5; offset += 2) {
      const a = parseInt(hex.slice(offset, offset + 2), 16)
      const b = parseInt(back.slice(offset, offset + 2), 16)
      assert.ok(Math.abs(a - b) <= 1, `${hex} -> ${back}`)
    }
  }
})
