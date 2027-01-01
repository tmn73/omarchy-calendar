.pragma library
.import "Strings.js" as Strings
.import "Lunar.js" as Lunar

// Pure date, event and text logic for the calendar widget, its panel and its
// bar label. Nothing here reads the clock or touches Qt: every caller passes
// "now" in, so the whole file runs under node (tests/load-qml-js.js) as well
// as in QML. Day and month names for display come from Qt.locale() in the
// QML; the few phrases built here come from Strings.js.
//
// Sections: text and clock helpers · day keys · week start · ISO week and
// progress bars · bar clock formats · month grid · events and calendars ·
// links · event times · agenda · relative time · bar label · reminders ·
// reminder notifications · sync state · writing. Quick add lives in
// QuickAddParser.js.

var MINUTE_MS = 60 * 1000
var HOUR_MS = 60 * MINUTE_MS
var DAY_MS = 24 * HOUR_MS

// ---- Text and clock helpers

function text(value) {
  return String(value === undefined || value === null ? "" : value)
}

function pad2(value) {
  var n = Number(value)
  return (n < 10 ? "0" : "") + n
}

// Minutes since midnight as "HH:mm". 24:00 wraps to "00:00", which the
// event form reads as that midnight.
function clockText(minutes) {
  return pad2(Math.floor(minutes / 60) % 24) + ":" + pad2(minutes % 60)
}

function minutesOf(clock) {
  var parts = text(clock || "00:00").split(":")
  return Number(parts[0]) * 60 + Number(parts[1])
}

// ---- Day keys. A day is a "yyyy-MM-dd" string, so a grid cell can be
//      compared against today without dragging Date objects through
//      bindings. All the arithmetic is on local calendar dates, never on
//      milliseconds, so a 23- or 25-hour DST day cannot shift a key.

function dateKey(year, month, day) {
  return year + "-" + pad2(Number(month) + 1) + "-" + pad2(day)
}

function keyForDate(date) {
  return dateKey(date.getFullYear(), date.getMonth(), date.getDate())
}

function keyForMs(ms) {
  return keyForDate(new Date(ms))
}

function partsOfKey(key) {
  var parts = text(key).split("-")
  return { year: Number(parts[0]), month: Number(parts[1]) - 1, day: Number(parts[2]) }
}

// Built field by field rather than parsed from the string, because
// new Date("2026-08-10") is UTC midnight and lands on the previous day for
// anyone west of Greenwich.
function dateFromKey(key, fallback) {
  var parts = text(key).split("-")
  if (parts.length !== 3) return fallback

  var year = parseInt(parts[0], 10)
  var month = parseInt(parts[1], 10)
  var day = parseInt(parts[2], 10)
  if (isNaN(year) || isNaN(month) || isNaN(day)) return fallback

  return new Date(year, month - 1, day)
}

function addDays(key, days) {
  var p = partsOfKey(key)
  return keyForDate(new Date(p.year, p.month, p.day + Number(days)))
}

function daysBetween(fromKey, toKey) {
  var a = partsOfKey(fromKey)
  var b = partsOfKey(toKey)
  return Math.round((Date.UTC(b.year, b.month, b.day) - Date.UTC(a.year, a.month, a.day)) / DAY_MS)
}

function dayStartMs(key) {
  var p = partsOfKey(key)
  return new Date(p.year, p.month, p.day).getTime()
}

function weekStartKey(key, weekStart) {
  var p = partsOfKey(key)
  var weekday = new Date(p.year, p.month, p.day).getDay()
  return addDays(key, -((weekday - normalizedWeekStart(weekStart, 1) + 7) % 7))
}

var CALENDAR_VIEWS = ["month", "week", "day"]

function calendarView(value) {
  return CALENDAR_VIEWS.indexOf(String(value)) < 0 ? "month" : String(value)
}

function nextCalendarView(value) {
  return CALENDAR_VIEWS[(CALENDAR_VIEWS.indexOf(calendarView(value)) + 1) % CALENDAR_VIEWS.length]
}

var WEEK_MIN_BLOCK_MS = 20 * 60000
var WEEK_MAX_COLUMNS = 3
// A single day has the width for more events side by side.
var DAY_MAX_COLUMNS = 6

function hourOfDay(ms) {
  var d = new Date(ms)
  return d.getHours() + d.getMinutes() / 60 + d.getSeconds() / 3600
}

function weekBlocks(timed, dayKey, maxColumns) {
  var limit = maxColumns || WEEK_MAX_COLUMNS
  var start = dayStartMs(dayKey)
  var end = dayStartMs(addDays(dayKey, 1))
  var out = []
  var run = []
  var columnEnds = []
  var runEnd = -1
  var flush = function() {
    var columns = Math.min(columnEnds.length, limit)
    var more = null
    for (var c = 0; c < run.length; c++) {
      var block = run[c]
      block.columns = columns
      if (columnEnds.length <= limit || block.column < columns - 1) {
        out.push(block)
      } else if (!more) {
        more = { more: 1, column: columns - 1, columns: columns, top: block.top, hours: block.hours }
        out.push(more)
      } else {
        more.more++
        more.hours = Math.max(more.top + more.hours, block.top + block.hours) - more.top
      }
    }
    run = []
    columnEnds = []
  }
  for (var i = 0; i < timed.length; i++) {
    var item = timed[i]
    if (isNaN(item.startMs) || item.endMs <= start || item.startMs >= end) continue
    var from = Math.max(start, item.startMs)
    var to = Math.min(end, Math.max(item.endMs, from + WEEK_MIN_BLOCK_MS))
    if (run.length > 0 && from >= runEnd) flush()
    // Past the drawn columns every event goes to the "+N" block, so one
    // spare column is enough. Searching every column made a pile of
    // overlapping events quadratic.
    var column = 0
    while (column < limit && column < columnEnds.length && columnEnds[column] > from) column++
    columnEnds[column] = column < limit ? to : Math.max(columnEnds[column] || 0, to)
    runEnd = run.length === 0 ? to : Math.max(runEnd, to)
    run.push({
      item: item,
      column: column,
      top: hourOfDay(from),
      hours: (to >= end ? 24 : hourOfDay(to)) - hourOfDay(from)
    })
  }
  flush()
  return out
}

function stepMonth(year, month, delta) {
  var target = new Date(year, Number(month) + Number(delta), 1)
  return { year: target.getFullYear(), month: target.getMonth() }
}

// ---- Week start. Indices match both JS Date.getDay() and QML's
//      Locale.Sunday…Locale.Saturday, so a locale's firstDayOfWeek can be
//      passed straight in. The names are what shell.json stores, never
//      display text.

var WEEKDAY_SETTING_NAMES = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]

function coerceWeekStart(value) {
  if (value === undefined || value === null) return null
  if (typeof value === "number")
    return isFinite(value) ? ((Math.round(value) % 7) + 7) % 7 : null

  var name = text(value).trim().toLowerCase()
  if (name === "") return null

  for (var i = 0; i < WEEKDAY_SETTING_NAMES.length; i++)
    if (WEEKDAY_SETTING_NAMES[i] === name || WEEKDAY_SETTING_NAMES[i].substr(0, 3) === name) return i

  var parsed = parseInt(name, 10)
  return isFinite(parsed) ? ((parsed % 7) + 7) % 7 : null
}

// Configured week start, falling back to the locale's own first day when
// the setting is missing or nonsense.
function normalizedWeekStart(value, fallback) {
  var configured = coerceWeekStart(value)
  if (configured !== null) return configured
  var fallbackStart = coerceWeekStart(fallback)
  return fallbackStart === null ? 1 : fallbackStart
}

function weekStartSettingName(index) {
  return WEEKDAY_SETTING_NAMES[normalizedWeekStart(index, 1)]
}

// The toggle flips between the two conventions people actually switch
// between. A calendar configured to any other start (Saturday, say) is
// shown as-is and lands on Monday the first time it is toggled.
function toggledWeekStart(index) {
  return normalizedWeekStart(index, 1) === 1 ? 0 : 1
}

function weekdayOrder(weekStart) {
  var start = normalizedWeekStart(weekStart, 1)
  var out = []
  for (var i = 0; i < 7; i++) out.push((start + i) % 7)
  return out
}

// ---- ISO week and the progress bars

// ISO-8601 week number: the week owning the Thursday of that date's
// Monday-based week.
function isoWeek(year, month, day) {
  var date = new Date(Date.UTC(year, month, day))
  var weekday = date.getUTCDay() || 7
  date.setUTCDate(date.getUTCDate() + 4 - weekday)
  var yearStart = new Date(Date.UTC(date.getUTCFullYear(), 0, 1))
  return Math.ceil(((date.getTime() - yearStart.getTime()) / DAY_MS + 1) / 7)
}

// Two-digit ISO week, substituted into a format's 'ww' token before Qt
// formats it -- Qt has no ISO week specifier of its own.
function isoWeekLiteral(year, month, day) {
  return pad2(isoWeek(year, month, day))
}

function dayOfYear(year, month, day) {
  return Math.round((Date.UTC(year, month, day) - Date.UTC(year, 0, 1)) / DAY_MS) + 1
}

function daysInYear(year) {
  return dayOfYear(year, 11, 31)
}

// Share of the year already behind you: whole days completed over days in
// the year, so January 1 reads 0% and December 31 reads 100%.
function yearProgress(year, month, day) {
  var total = daysInYear(year)
  if (total <= 0) return 0
  return Math.max(0, Math.min(1, (dayOfYear(year, month, day) - 1) / total))
}

function yearProgressPercent(year, month, day) {
  return Math.round(yearProgress(year, month, day) * 100)
}

// Memento mori. The default span is a round number rather than anything from
// an actuarial table: the point of the bar is the reminder, not the
// arithmetic, and whoever wants a different number can say so.
var DEFAULT_LIFE_EXPECTANCY = 90

// Whole positive numbers up to `max`, else 0.
function boundedWholeNumber(value, max) {
  var digits = text(value).trim()
  if (!/^\d+$/.test(digits)) return 0
  var n = parseInt(digits, 10)
  return n > 0 && n <= max ? n : 0
}

// A birth year rather than an age, so the bar keeps counting on its own
// instead of going stale the moment it is entered. 0 means "not set", which
// is also what a blank, malformed, future, or implausibly distant year means.
function parseBirthYear(value, currentYear) {
  var now = Math.round(Number(currentYear))
  if (!isFinite(now)) return 0
  var digits = text(value).trim()
  if (!/^\d{4}$/.test(digits)) return 0
  var year = parseInt(digits, 10)
  return year > now || year < now - 120 ? 0 : year
}

// Whole years, the way people say their age: born in 1979 makes you 47 for
// all of 2026, whichever side of your birthday today falls.
function ageFromBirthYear(birthYear, currentYear) {
  var born = parseBirthYear(birthYear, currentYear)
  return born > 0 ? Math.round(Number(currentYear)) - born : 0
}

// 0 means "not set", which is also what a blank, negative, fractional, or
// absurd entry means -- the life bar simply stays hidden.
function parseAge(value) {
  return boundedWholeNumber(value, 120)
}

// Unset or nonsense falls back to the default rather than to zero, so the
// bar always has something to measure against.
function parseLifeExpectancy(value) {
  return boundedWholeNumber(value, 150) || DEFAULT_LIFE_EXPECTANCY
}

function lifeProgress(age, expectancy) {
  var years = parseAge(age)
  if (years <= 0) return 0
  return Math.max(0, Math.min(1, years / parseLifeExpectancy(expectancy)))
}

function lifeProgressPercent(age, expectancy) {
  return Math.round(lifeProgress(age, expectancy) * 100)
}

// ---- Bar clock formats. The format button walks these in order and
//      writes the result back to shell.json, so the label the bar shows and
//      the format the config stores are always the same thing.
//
// The locale-shaped time presets are each followed by their 12-hour twin, so
// the walk from a 24-hour label to the same label in AM/PM is a single right
// click rather than a lap of the ring. The ISO preset is deliberately left
// without one: ISO 8601 writes time on a 24-hour clock, so an AM/PM variant
// would contradict the only thing that format is for.
var CLOCK_FORMATS = [
  "dddd HH:mm",
  "dddd h:mm AP",
  "HH:mm",
  "h:mm AP",
  "ddd d MMM HH:mm",
  "ddd d MMM h:mm AP",
  "d MMMM 'W'ww yyyy",
  "yyyy-MM-dd HH:mm"
]

// Vertical bars have room for a few stacked lines and nothing else, so the
// ring stays short. AM/PM costs a fourth line, which is why only the plain
// time carries it here.
var VERTICAL_CLOCK_FORMATS = [
  "HH\n—\nmm",
  "h\n—\nmm\nAP",
  "dd\nMMM\n'W'ww\n''yy",
  "HH\nmm"
]

function clockFormats(vertical) {
  return vertical ? VERTICAL_CLOCK_FORMATS.slice() : CLOCK_FORMATS.slice()
}

// The `formats` or `verticalFormats` list from shell.json: unique, cleaned
// strings in order, blanks and other types dropped, or [] when not an array.
function configuredClockFormats(list) {
  if (!Array.isArray(list)) return []
  var result = []
  for (var i = 0; i < list.length; i++) {
    if (typeof list[i] !== "string") continue
    var format = cleanClockFormat(list[i])
    if (format === "" || result.indexOf(format) !== -1) continue
    result.push(format)
  }
  return result
}

// The label a bar shows before anything is set, and the one its alternate
// slot starts on. Both are presets, though a format list in shell.json
// overrides the first.
function defaultClockFormat(vertical, configuredList) {
  var explicit = configuredClockFormats(configuredList)
  if (explicit.length > 0) return explicit[0]
  return vertical ? VERTICAL_CLOCK_FORMATS[0] : CLOCK_FORMATS[0]
}

function defaultAltClockFormat(vertical) {
  return vertical ? VERTICAL_CLOCK_FORMATS[2] : CLOCK_FORMATS[6]
}

// The presets in a fixed order, then the user's own format, the configured
// alternate and the current format when they are something else. The order
// must not depend on which entry is current: cycling writes the result back
// to shell.json, and a ring that reshuffled itself around the current value
// would bounce between two entries instead of walking. When `configuredList`
// has entries from shell.json, the ring is only that list.
function clockFormatRing(configured, configuredAlt, presets, custom, configuredList) {
  var explicit = configuredClockFormats(configuredList)
  if (explicit.length > 0) return explicit
  var ring = configuredClockFormats((presets || []).concat([custom, configuredAlt, configured]))
  return ring.length > 0 ? ring : ["HH:mm"]
}

// Next entry after `current`. An unknown current format (a hand-written one
// that is not in the ring) starts the walk at the top.
function nextClockFormat(ring, current) {
  if (!ring || ring.length === 0) return ""
  var index = ring.indexOf(text(current))
  if (index === -1) {
    var cleaned = cleanClockFormat(current)
    if (cleaned !== "") index = ring.indexOf(cleaned)
  }
  return ring[(index + 1) % ring.length]
}

// A typed format as it is stored: each line trimmed with its runs of spaces
// made one, and blank lines at either end dropped. Line breaks stay, since a
// vertical bar draws one line of the clock per line of the format.
function cleanClockFormat(format) {
  return text(format).split("\n").map(function(line) {
    return line.trim().replace(/\s+/g, " ")
  }).join("\n").replace(/^\n+|\n+$/g, "")
}

// The preset that `format` already is, or "". Compared cleaned, so
// "dddd  HH:mm" typed by hand still finds "dddd HH:mm".
function presetClockFormat(format, presets) {
  var wanted = cleanClockFormat(format)
  if (wanted === "") return ""
  for (var i = 0; i < (presets || []).length; i++)
    if (cleanClockFormat(presets[i]) === wanted) return presets[i]
  return ""
}

// What to store when the user adds `typed` to the current format ring.
// Returns null when the cleaned input is empty or already in the ring.
function addClockFormatValues(typed, ring) {
  var format = cleanClockFormat(typed)
  var list = configuredClockFormats(ring)
  if (format === "" || presetClockFormat(format, list) !== "") return null
  return { formats: list.concat([format]), custom: undefined, format: format }
}

// What to store when the user removes `target` from the current format ring.
// Keeps at least one entry, shifting `format` to a neighbour if the active
// one is removed; returns null when `target` is missing or the only entry.
function removeClockFormatValues(target, ring, currentFormat) {
  var list = configuredClockFormats(ring)
  var index = list.indexOf(cleanClockFormat(target))
  if (index === -1 || list.length <= 1) return null
  var next = list.slice(0, index).concat(list.slice(index + 1))
  var cleanedCurrent = cleanClockFormat(currentFormat)
  var active
  if (cleanedCurrent === list[index] || text(currentFormat) === list[index])
    active = next[Math.min(index, next.length - 1)]
  else
    active = cleanedCurrent !== "" && next.indexOf(cleanedCurrent) !== -1 ? cleanedCurrent : text(currentFormat)
  return { formats: next, custom: undefined, format: active }
}

// What to store when the user restores the built-in clock formats.
// Clears the stored list, custom and alternate entries, keeping `currentFormat`
// when it matches a preset.
function resetClockFormatsValues(currentFormat, presets, defaultFormat) {
  var matched = presetClockFormat(currentFormat, presets)
  var active = matched !== "" ? matched : text(defaultFormat)
  return { formats: undefined, custom: undefined, alt: undefined, format: active }
}

// What to store when moving a clock format to a new index, or null for a
// no-op or invalid index.
function moveClockFormatValues(ring, fromIndex, toIndex, currentFormat) {
  var list = configuredClockFormats(ring)
  if (list.length <= 1) return null
  if (typeof fromIndex !== "number" || Math.floor(fromIndex) !== fromIndex) return null
  if (typeof toIndex !== "number" || Math.floor(toIndex) !== toIndex) return null
  if (fromIndex < 0 || fromIndex >= list.length) return null
  if (toIndex < 0 || toIndex >= list.length) return null
  if (fromIndex === toIndex) return null
  var next = list.slice()
  var moved = next.splice(fromIndex, 1)[0]
  next.splice(toIndex, 0, moved)
  var cleanedCurrent = cleanClockFormat(currentFormat)
  var active = cleanedCurrent !== "" && next.indexOf(cleanedCurrent) !== -1 ? cleanedCurrent : text(currentFormat)
  return { formats: next, custom: undefined, format: active }
}

// Drop index and insertion bar anchor for a pointer over a wrapping Flow
// of chip boxes, or null when there is nothing to reorder or `fromIndex`
// is invalid.
function clockFormatDropTarget(boxes, fromIndex, pointerX, pointerY) {
  if (!Array.isArray(boxes) || boxes.length <= 1) return null
  if (typeof fromIndex !== "number" || Math.floor(fromIndex) !== fromIndex) return null
  if (fromIndex < 0 || fromIndex >= boxes.length) return null

  var bestDy = Infinity
  var rowStart = 0
  var rowEnd = 0
  var i = 0
  while (i < boxes.length) {
    var top = boxes[i].y
    var bottom = top + boxes[i].height
    var end = i
    while (end + 1 < boxes.length && Math.abs(boxes[end + 1].y - top) <= 1) {
      end++
      bottom = Math.max(bottom, boxes[end].y + boxes[end].height)
    }
    var dy = 0
    if (pointerY < top) dy = top - pointerY
    else if (pointerY > bottom) dy = pointerY - bottom
    if (dy < bestDy) {
      bestDy = dy
      rowStart = i
      rowEnd = end
    }
    i = end + 1
  }

  var slot = rowEnd + 1
  for (var j = rowStart; j <= rowEnd; j++) {
    if (pointerX < boxes[j].x + boxes[j].width / 2) {
      slot = j
      break
    }
  }

  var anchorIndex = slot <= rowEnd ? slot : rowEnd
  var after = slot > rowEnd
  var toIndex
  if (slot === fromIndex || slot === fromIndex + 1) toIndex = fromIndex
  else if (slot < fromIndex) toIndex = slot
  else toIndex = slot - 1

  return { toIndex: toIndex, anchorIndex: anchorIndex, after: after }
}

// The custom format to keep when the format button leaves `current`. A format
// written by hand in shell.json, before there was a custom key, would be
// lost on that click, so it becomes the custom format instead. One already
// set, a preset or the alternate format is left alone. When `configuredList`
// has entries, `custom` stays unchanged.
function adoptedCustomFormat(current, custom, alt, presets, configuredList) {
  if (configuredClockFormats(configuredList).length > 0) return text(custom)
  if (text(custom) !== "") return text(custom)
  if (text(current) === "" || text(current) === text(alt)) return ""
  return presetClockFormat(current, presets) === "" ? text(current) : ""
}

// What to store when the user switches from `current` to `next`, by a click on
// the bar or in Settings. `custom` is there only when it changes.
function selectClockFormatValues(next, current, custom, alt, presets, configuredList) {
  var values = { format: next }
  var kept = adoptedCustomFormat(current, custom, alt, presets, configuredList)
  if (kept !== text(custom)) values.custom = kept
  return values
}

// True when a Qt date format prints seconds. Text in single quotes is literal
// and does not count: 'hrs' has an "s" but shows no seconds.
function clockNeedsSeconds(format) {
  return /s/.test(text(format).replace(/'[^']*'?/g, ""))
}

// ---- Month grid

function lunarDateText(key, lang, calendar) {
  var parts = partsOfKey(key)
  var date = Lunar.fromGregorian(parts.year, parts.month + 1, parts.day, calendar)
  return date ? Strings.tr(lang, date.leap ? "lunar.dateLeap" : "lunar.date",
    [date.day, date.month, date.year]) : ""
}

// Always six rows of seven days. A fixed grid keeps the popup exactly the
// same height in every month, so stepping through the year never makes the
// panel jump under the pointer.
function monthGrid(year, month, weekStart, todayKey, eventIndex, showLunarDates, lunarCalendar) {
  var start = normalizedWeekStart(weekStart, 1)
  var leading = (new Date(year, month, 1).getDay() - start + 7) % 7
  var cursor = new Date(year, month, 1 - leading)
  var today = text(todayKey)
  var weeks = []

  for (var w = 0; w < 6; w++) {
    var days = []
    var thursday = null
    for (var d = 0; d < 7; d++) {
      var cellYear = cursor.getFullYear()
      var cellMonth = cursor.getMonth()
      var cellDay = cursor.getDate()
      var weekday = cursor.getDay()
      var key = dateKey(cellYear, cellMonth, cellDay)
      if (weekday === 4) thursday = { year: cellYear, month: cellMonth, day: cellDay }
      var cell = {
        key: key,
        year: cellYear,
        month: cellMonth,
        day: cellDay,
        weekday: weekday,
        inMonth: cellMonth === month && cellYear === year,
        weekend: weekday === 0 || weekday === 6,
        today: key === today,
        hasEvent: eventIndex ? !!eventIndex[key] : false,
        dots: eventIndex ? eventColors(eventIndex, key, 3) : []
      }
      if (showLunarDates === true) {
        cell.lunar = Lunar.fromGregorian(cellYear, cellMonth + 1, cellDay, lunarCalendar)
        cell.lunarLabel = Lunar.dayLabel(cell.lunar)
      }
      days.push(cell)
      cursor.setDate(cursor.getDate() + 1)
    }
    // Number every row by the ISO week owning its Thursday. That is the
    // definition itself for Monday-start weeks, and the only answer that
    // stays stable for the other starts, where a row straddles two ISO
    // weeks but shares all of Monday through Thursday with one of them.
    var anchor = thursday || days[0]
    weeks.push({ week: isoWeek(anchor.year, anchor.month, anchor.day), days: days })
  }
  return weeks
}

// ---- Events and calendars. The widget renders whatever the sync wrote;
//      none of this knows where the events came from. A multi-day event is
//      one row per day it covers. The event shares a calendar ID and event
//      ID across rows, and each row has its own dateKey.

// The events file as text, read into { doc, mismatch }. `doc` is the parsed
// document, or null when there is nothing to show: no file, text that is not
// JSON, or a version this widget does not read. `mismatch` says it was that
// last one, a file written by a newer sync, so the panel can say so rather
// than draw an empty month that reads as a quiet week. `doc.events` is always
// a list.
//
// The last answer is kept, with the text it came from to compare against.
// The bar has one widget per monitor and each reads the same file, so they
// all get the one parsed document instead of a copy each. Nothing may change
// a document or its rows in place.
var lastEventsText = null
var lastEventsDocument = null

function parseEventsDocument(raw) {
  var source = text(raw)
  if (lastEventsDocument !== null && source === lastEventsText) return lastEventsDocument

  var result = { doc: null, mismatch: false }
  if (source !== "") {
    try {
      var parsed = JSON.parse(source)
      if (parsed && parsed.version === 1) {
        if (!Array.isArray(parsed.events)) parsed.events = []
        result.doc = parsed
      } else if (parsed && parsed.version !== undefined) {
        result.mismatch = true
      }
    } catch (error) {}
  }
  lastEventsText = source
  lastEventsDocument = result
  return result
}

// The optional file of events kept beside the sync, written by hand or by a
// script, read into { events, problem }. The bundled sync writes clean rows
// and the rest of the widget trusts them, so a row it could not use is left
// out here: one bad row must not take the synced events down with it.
// `problem` says what was wrong with the file, or is "".
//
// It does not go through parseEventsDocument, which keeps only the last file
// it read: two files would evict each other from it.
var LOCAL_TEXT_FIELDS = ["id", "calendarId", "calendarName", "color", "start", "end", "title", "location",
  "description", "meetingUrl", "eventUrl", "eventType", "responseStatus", "googleAccount"]

function readLocalEvents(raw) {
  var source = text(raw)
  if (source.trim() === "") return { events: [], problem: "" }

  var parsed = null
  try {
    parsed = JSON.parse(source)
  } catch (error) {
    return { events: [], problem: "not valid JSON: " + error.message }
  }
  if (!parsed || parsed.version !== 1) return { events: [], problem: "it needs \"version\": 1" }
  if (!Array.isArray(parsed.events)) return { events: [], problem: "it needs an \"events\" list" }

  var events = []
  var seen = {}
  var skipped = 0
  var first = ""
  for (var i = 0; i < parsed.events.length; i++) {
    var row = parsed.events[i]
    var reason = localRowProblem(row)
    if (!reason) {
      var event = localEvent(row)
      var key = eventIdentity(event) + event.dateKey
      if (!seen[key]) {
        seen[key] = true
        events.push(event)
        continue
      }
      reason = "another event of that day has the same \"id\""
    }
    skipped++
    if (!first) first = "event " + (i + 1) + (row && row.title ? " (" + text(row.title) + ")" : "") + ": " + reason
  }
  return {
    events: events,
    problem: skipped === 0 ? "" : skipped + " of " + parsed.events.length + " events left out, first " + first
  }
}

// What stops a row from being shown and announced on the day it says, or ""
// for a good one. Each of these would otherwise go wrong in silence: an event
// at the wrong hour, or a reminder that never comes.
function localRowProblem(row) {
  if (!row || typeof row !== "object") return "not an event"
  if (text(row.id) === "") return "it needs an \"id\" of its own"
  if (row.allDay !== undefined && typeof row.allDay !== "boolean") return "\"allDay\" must be true or false, without quotes"
  if (!isDayKey(row.dateKey)) return "\"dateKey\" must be a real day, as YYYY-MM-DD"

  var allDay = isLocalAllDay(row)
  if (allDay && !isDayKey(text(row.start).substr(0, 10))) return "\"start\" is not a date"
  var range = timeRange({ start: row.start, end: row.end, allDay: allDay })
  if (isNaN(range.start)) return "\"start\" is not a date"
  // A multi-day event has one row per day, so a later day is fine. The day
  // counts both as written and as it falls here: they differ for a start in
  // UTC, and for any fixed offset once the computer is in another time zone.
  var written = [row.start, row.end].map(function(value) { return text(value).substr(0, 10) }).filter(isDayKey)
  var days = written.concat([keyForMs(range.start), keyForMs(range.end)]).sort()
  if (row.dateKey < days[0] || row.dateKey > days[days.length - 1])
    return "\"dateKey\" is not a day between \"start\" and \"end\""
  return ""
}

function isDayKey(value) {
  var key = text(value)
  return /^\d{4}-\d{2}-\d{2}$/.test(key) && keyForDate(dateFromKey(key)) === key
}

// A start with no time is an all-day event, whether the row says so or not.
function isLocalAllDay(row) {
  return row.allDay === true || /^\d{4}-\d{2}-\d{2}$/.test(text(row.start))
}

// A clean copy of a good row. `local` marks it as one the event command
// knows nothing about.
function localEvent(row) {
  var event = Object.assign({}, row, { allDay: isLocalAllDay(row), local: true })
  LOCAL_TEXT_FIELDS.forEach(function(field) {
    if (event[field] !== undefined) event[field] = text(event[field])
  })
  return event
}

// The synced document with the local events added. Everything else in it
// (syncedAt, writableCalendars) stays the sync's own. Without local events
// it is the same document, so nothing is copied for those who have none.
function withLocalEvents(doc, localEvents) {
  if (!localEvents || localEvents.length === 0) return doc
  return Object.assign({}, doc, { events: ((doc && doc.events) || []).concat(localEvents) })
}

function indexEventsByDate(events) {
  var index = {}
  if (!events || !events.length) return index
  for (var i = 0; i < events.length; i++) {
    var key = events[i] && events[i].dateKey
    if (!key) continue
    if (!index[key]) index[key] = []
    index[key].push(events[i])
  }
  return index
}

function eventsForDateKey(index, key) {
  if (!index || !key) return []
  return index[key] || []
}

function eventColors(index, key, limit) {
  var events = eventsForDateKey(index, key)
  var colors = []
  for (var i = 0; i < events.length; i++) {
    var color = events[i].color
    if (!color || colors.indexOf(color) !== -1) continue
    colors.push(color)
    if (limit > 0 && colors.length >= limit) break
  }
  return colors
}

// The calendars present in a synced document, in display order, each with
// the colour the sync resolved for it. Derived from the events themselves so
// the widget needs no separate calendar list and no configuration file: it
// can only ever offer you calendars you actually have events in.
function calendarsInDocument(doc) {
  var events = (doc && doc.events) || []
  var byId = {}
  var ordered = []

  for (var i = 0; i < events.length; i++) {
    var event = events[i]
    var id = calendarIdentity(event && event.calendarId)
    if (!id || byId[id]) continue
    byId[id] = true
    ordered.push({ id: id, name: event.calendarName || id, color: event.color || "" })
  }

  ordered.sort(function(a, b) { return a.name.localeCompare(b.name) })
  return ordered
}

// Events per calendar id, hidden calendars included, for Settings. Counted
// by event id: a multi-day event is one row per day.
function calendarEventCounts(doc) {
  var events = (doc && doc.events) || []
  var seen = {}
  var counts = {}
  for (var i = 0; i < events.length; i++) {
    var event = events[i]
    if (!event) continue
    var key = eventIdentity(event)
    if (seen[key]) continue
    seen[key] = true
    var calendar = calendarIdentity(event.calendarId)
    counts[calendar] = (counts[calendar] || 0) + 1
  }
  return counts
}

// ---- Calendar colours. A stored colour is "theme:<key>" or "#rrggbb".

var THEME_COLOR_PRESETS = [
  { key: "accent", labelKey: "color.preset.accent" },
  { key: "red", labelKey: "color.preset.red" },
  { key: "orange", labelKey: "color.preset.orange" },
  { key: "yellow", labelKey: "color.preset.yellow" },
  { key: "green", labelKey: "color.preset.green" },
  { key: "cyan", labelKey: "color.preset.cyan" },
  { key: "blue", labelKey: "color.preset.blue" },
  { key: "magenta", labelKey: "color.preset.magenta" },
  { key: "brown", labelKey: "color.preset.brown" },
  { key: "muted", labelKey: "color.preset.muted" }
]

function sanitizeHexInput(value) {
  var trimmed = text(value).trim()
  if (!trimmed) return ""
  return "#" + trimmed.replace(/^[#\s]+/, "")
}

function normalizeHexColor(value, allowShort) {
  var raw = text(value).trim().replace(/^#/, "")
  if (/^[0-9a-fA-F]{6}$/.test(raw)) return "#" + raw.toLowerCase()
  if (allowShort !== false && /^[0-9a-fA-F]{3}$/.test(raw)) {
    var lo = raw.toLowerCase()
    return "#" + lo.charAt(0) + lo.charAt(0) + lo.charAt(1) + lo.charAt(1) + lo.charAt(2) + lo.charAt(2)
  }
  return ""
}

function isThemeColorKey(key) {
  var k = text(key)
  for (var i = 0; i < THEME_COLOR_PRESETS.length; i++)
    if (THEME_COLOR_PRESETS[i].key === k) return true
  return false
}

function normalizeCalendarColorSpec(value) {
  var trimmed = text(value).trim()
  if (trimmed.toLowerCase().indexOf("theme:") === 0) {
    var key = trimmed.substring(6).toLowerCase()
    return isThemeColorKey(key) ? "theme:" + key : ""
  }
  return normalizeHexColor(trimmed, true)
}

function calendarColorMap(raw) {
  if (!raw || typeof raw !== "object" || Array.isArray(raw)) return {}
  var out = {}
  var keys = Object.keys(raw)
  for (var i = 0; i < keys.length; i++) {
    var id = calendarIdentity(keys[i])
    var spec = normalizeCalendarColorSpec(raw[keys[i]])
    if (id && spec) out[id] = spec
  }
  return out
}

function sameColorMap(a, b) {
  var first = a && typeof a === "object" && !Array.isArray(a) ? a : {}
  var second = b && typeof b === "object" && !Array.isArray(b) ? b : {}
  var keysA = Object.keys(first)
  var keysB = Object.keys(second)
  if (keysA.length !== keysB.length) return false
  for (var i = 0; i < keysA.length; i++) {
    var k = keysA[i]
    if (!Object.prototype.hasOwnProperty.call(second, k)) return false
    if (String(first[k]) !== String(second[k])) return false
  }
  return true
}

function setCalendarColor(map, calendarId, spec) {
  var next = calendarColorMap(map)
  var id = calendarIdentity(calendarId)
  var normalized = normalizeCalendarColorSpec(spec)
  if (!id) return next
  if (normalized) next[id] = normalized
  else delete next[id]
  return next
}

function parseThemeColorsToml(raw) {
  var out = {}
  var lines = text(raw).split(/\r?\n/)
  var pattern = /^\s*([A-Za-z0-9_-]+)\s*=\s*(?:"(#[0-9A-Fa-f]{6})"|'(#[0-9A-Fa-f]{6})'|(#[0-9A-Fa-f]{6}))(?:\s*(?:#.*)?$)/
  for (var i = 0; i < lines.length; i++) {
    var match = lines[i].match(pattern)
    if (!match) continue
    var value = match[2] || match[3] || match[4]
    out[match[1].toLowerCase()] = value.toLowerCase()
  }
  return out
}

function mixHexColors(hexA, hexB, t) {
  var a = normalizeHexColor(hexA, true)
  var b = normalizeHexColor(hexB, true)
  if (!a && !b) return "#808080"
  if (!a) return b
  if (!b) return a
  var amount = Number(t)
  if (!isFinite(amount)) amount = 0.5
  amount = Math.max(0, Math.min(1, amount))
  var r = Math.round(parseInt(a.substr(1, 2), 16) * (1 - amount) + parseInt(b.substr(1, 2), 16) * amount)
  var g = Math.round(parseInt(a.substr(3, 2), 16) * (1 - amount) + parseInt(b.substr(3, 2), 16) * amount)
  var bl = Math.round(parseInt(a.substr(5, 2), 16) * (1 - amount) + parseInt(b.substr(5, 2), 16) * amount)
  var hexByte = function(n) {
    var clamped = Math.max(0, Math.min(255, n))
    return (clamped < 16 ? "0" : "") + clamped.toString(16)
  }
  return "#" + hexByte(r) + hexByte(g) + hexByte(bl)
}

function themeColorPalette(rawOrMap, fallbacks) {
  var m = typeof rawOrMap === "string"
    ? parseThemeColorsToml(rawOrMap)
    : (rawOrMap && typeof rawOrMap === "object" && !Array.isArray(rawOrMap) ? rawOrMap : {})
  var fb = fallbacks && typeof fallbacks === "object" ? fallbacks : {}

  var red = normalizeHexColor(m.red || m.color1 || fb.urgent || "#ea6962", true) || "#ea6962"
  var yellow = normalizeHexColor(m.yellow || m.color3 || fb.warning || "#d8a657", true) || "#d8a657"
  var green = normalizeHexColor(m.green || m.color2 || "#a9b665", true) || "#a9b665"
  var cyan = normalizeHexColor(m.cyan || m.color6 || "#89b482", true) || "#89b482"
  var blue = normalizeHexColor(m.blue || m.color4 || fb.accent || "#7daea3", true) || "#7daea3"
  var magenta = normalizeHexColor(m.magenta || m.color5 || "#d3869b", true) || "#d3869b"
  var accent = normalizeHexColor(m.accent || fb.accent || blue, true) || blue
  var muted = normalizeHexColor(m.muted || m.color8 || fb.muted || "#928374", true) || "#928374"
  var orange = normalizeHexColor(m.orange || mixHexColors(red, yellow, 0.5), true) || mixHexColors(red, yellow, 0.5)
  var brown = normalizeHexColor(m.brown || mixHexColors(orange, muted, 0.45), true) || mixHexColors(orange, muted, 0.45)

  return {
    accent: accent,
    red: red,
    orange: orange,
    yellow: yellow,
    green: green,
    cyan: cyan,
    blue: blue,
    magenta: magenta,
    brown: brown,
    muted: muted
  }
}

function resolveCalendarColor(spec, themePalette, fallbackHex) {
  var normalized = normalizeCalendarColorSpec(spec)
  var fb = normalizeHexColor(fallbackHex, true)
  if (normalized.indexOf("theme:") === 0) {
    var key = normalized.substring(6)
    var resolved = themePalette && themePalette[key] ? normalizeHexColor(themePalette[key], true) : ""
    if (resolved) return resolved
    var accent = themePalette && themePalette.accent ? normalizeHexColor(themePalette.accent, true) : ""
    return accent || fb || ""
  }
  if (normalized) return normalized
  return fb || ""
}

function applyCalendarColors(doc, colorMap, themePalette) {
  if (!doc) return doc
  var map = calendarColorMap(colorMap)
  if (Object.keys(map).length === 0) return doc

  var events = Array.isArray(doc.events) ? doc.events : []
  var eventsChanged = false
  var nextEvents = new Array(events.length)
  for (var i = 0; i < events.length; i++) {
    var event = events[i]
    if (!event) {
      nextEvents[i] = event
      continue
    }
    var spec = map[calendarIdentity(event.calendarId)]
    var resolved = spec ? resolveCalendarColor(spec, themePalette, event.color) : ""
    if (resolved && resolved !== event.color) {
      var copy = {}
      for (var field in event) copy[field] = event[field]
      copy.color = resolved
      nextEvents[i] = copy
      eventsChanged = true
    } else {
      nextEvents[i] = event
    }
  }

  var nextWritable = doc.writableCalendars
  var writableChanged = false
  if (Array.isArray(doc.writableCalendars)) {
    nextWritable = new Array(doc.writableCalendars.length)
    for (var w = 0; w < doc.writableCalendars.length; w++) {
      var cal = doc.writableCalendars[w]
      if (!cal) {
        nextWritable[w] = cal
        continue
      }
      var calSpec = map[calendarIdentity(cal.id)]
      var calResolved = calSpec ? resolveCalendarColor(calSpec, themePalette, cal.color) : ""
      if (calResolved && calResolved !== cal.color) {
        var calCopy = {}
        for (var calField in cal) calCopy[calField] = cal[calField]
        calCopy.color = calResolved
        nextWritable[w] = calCopy
        writableChanged = true
      } else {
        nextWritable[w] = cal
      }
    }
  }

  if (!eventsChanged && !writableChanged) return doc
  var out = {}
  for (var docField in doc) out[docField] = doc[docField]
  if (eventsChanged) out.events = nextEvents
  if (writableChanged) out.writableCalendars = nextWritable
  return out
}

function calendarsWithColors(rawDoc, colorMap, themePalette) {
  var map = calendarColorMap(colorMap)
  var base = calendarsInDocument(rawDoc)
  var out = new Array(base.length)
  for (var i = 0; i < base.length; i++) {
    var c = base[i]
    var spec = map[calendarIdentity(c.id)] || ""
    out[i] = {
      id: c.id,
      name: c.name,
      defaultColor: c.color,
      colorSpec: spec,
      color: resolveCalendarColor(spec, themePalette, c.color) || c.color
    }
  }
  return out
}

function hexToHsv(hex) {
  var normalized = normalizeHexColor(hex, true)
  if (!normalized) return { h: 0, s: 0, v: 0.5 }
  var r = parseInt(normalized.substr(1, 2), 16) / 255
  var g = parseInt(normalized.substr(3, 2), 16) / 255
  var b = parseInt(normalized.substr(5, 2), 16) / 255
  var max = Math.max(r, g, b)
  var min = Math.min(r, g, b)
  var d = max - min
  var h = 0
  if (d > 0) {
    if (max === r) h = ((g - b) / d + (g < b ? 6 : 0)) / 6
    else if (max === g) h = ((b - r) / d + 2) / 6
    else h = ((r - g) / d + 4) / 6
  }
  if (h >= 1 || h < 0) h = 0
  var s = max === 0 ? 0 : d / max
  return { h: h, s: s, v: max }
}

function hsvToHex(h, s, v) {
  var hh = Number(h)
  if (!isFinite(hh)) hh = 0
  hh = ((hh % 1) + 1) % 1
  if (hh === 1) hh = 0
  var ss = Number(s)
  if (!isFinite(ss)) ss = 0
  ss = Math.max(0, Math.min(1, ss))
  var vv = Number(v)
  if (!isFinite(vv)) vv = 0
  vv = Math.max(0, Math.min(1, vv))

  var i = Math.floor(hh * 6)
  var f = hh * 6 - i
  var p = vv * (1 - ss)
  var q = vv * (1 - f * ss)
  var t = vv * (1 - (1 - f) * ss)
  var r = 0, g = 0, b = 0
  switch (i % 6) {
    case 0: r = vv; g = t; b = p; break
    case 1: r = q; g = vv; b = p; break
    case 2: r = p; g = vv; b = t; break
    case 3: r = p; g = q; b = vv; break
    case 4: r = t; g = p; b = vv; break
    case 5: r = vv; g = p; b = q; break
  }
  var toByte = function(x) {
    var n = Math.max(0, Math.min(255, Math.round(x * 255)))
    return (n < 16 ? "0" : "") + n.toString(16)
  }
  return "#" + toByte(r) + toByte(g) + toByte(b)
}

// An account-qualified Google ID is a route to the same physical calendar.
function calendarIdentity(calendarId) {
  return text(calendarId).replace(/^gws:[^:]+%40[^:]+:/, "")
}

function eventIdentity(event) {
  return JSON.stringify([calendarIdentity(event && event.calendarId), text(event && event.id)])
}

// A stored list of calendar IDs, such as hiddenCalendars or quietCalendars,
// with each ID reduced to its identity and no ID twice.
function calendarIdList(list) {
  if (!Array.isArray(list)) return []
  return Array.from(new Set(list.map(calendarIdentity)))
}

function hasCalendar(list, calendarId) {
  return calendarIdList(list).indexOf(calendarIdentity(calendarId)) !== -1
}

// True when two lists hold the same values in the same order, compared as
// text the way hasCalendar reads them.
function sameList(a, b) {
  var first = a || []
  var second = b || []
  if (first.length !== second.length) return false
  for (var i = 0; i < first.length; i++)
    if (String(first[i]) !== String(second[i])) return false
  return true
}

// Returns a new list rather than mutating, so the caller can hand the result
// straight to persistSettings without touching the settings object in place.
function toggleCalendarIn(list, calendarId) {
  var id = calendarIdentity(calendarId)
  var next = calendarIdList(list)
  var index = next.indexOf(id)
  if (index >= 0) next.splice(index, 1)
  else next.push(id)
  return next
}

// Google's "I am working from home" markers arrive as all-day events, so
// without this they eat a line of every single day while describing no
// commitment at all.
var NOISY_EVENT_TYPES = ["workingLocation"]

function isNoisyEventType(event) {
  var type = event && event.eventType
  if (!type) return false
  return NOISY_EVENT_TYPES.indexOf(String(type)) !== -1
}

function isDeclined(event) {
  return !!event && text(event.responseStatus) === "declined"
}

function isOutOfOffice(event) {
  return !!event && text(event.eventType) === "outOfOffice"
}

function visibleEvents(events, hidden, options) {
  if (!events || !events.length) return []

  var opts = options || {}
  var dropNoisy = opts.hideWorkingLocation !== false
  var dropDeclined = opts.hideDeclined === true
  var hiddenIds = calendarIdList(hidden)

  var visible = []
  for (var i = 0; i < events.length; i++) {
    var event = events[i]
    if (hiddenIds.indexOf(calendarIdentity(event.calendarId)) !== -1) continue
    if (dropNoisy && isNoisyEventType(event)) continue
    if (dropDeclined && isDeclined(event)) continue
    visible.push(event)
  }
  return visible
}

// What the bar may announce: the visible events, minus the calendars kept
// quiet (Bar off in Settings). A quiet calendar stays in the panel's agenda
// and the month grid, but gets no countdown, no Now label, no progress line,
// no reminder and no join click. The panel's Next up card skips it too.
function announcedEvents(events, hidden, quiet, options) {
  return visibleEvents(events, calendarIdList(hidden).concat(calendarIdList(quiet)), options)
}

// ---- Links

// Only https is ever launched. A meeting link is supplied by whoever sent the
// invitation, so treating it as trusted input would be a mistake.
function safeUrl(url) {
  var candidate = text(url).trim()
  if (candidate.indexOf("https://") !== 0) return ""
  if (/[\s"'<>]/.test(candidate)) return ""
  return candidate
}

function meetingUrlFor(event) {
  return event ? safeUrl(event.meetingUrl) : ""
}

// Point a Google link at the account that supplied this event, including
// for shared calendars: the browser may be signed into several accounts.
// `pattern` captures the address, the query and the fragment.
function withGoogleAccount(url, event, pattern) {
  var account = text(event && event.googleAccount).trim()
  var parts = url.match(pattern)
  if (!parts || !isValidEmail(account)) return url

  var params = (parts[2] || "").split("&").filter(function(param) {
    var name = param.split("=", 1)[0]
    try { return name !== "" && decodeURIComponent(name).toLowerCase() !== "authuser" }
    catch (error) { return true }
  })
  params.push("authuser=" + encodeQuery(account))
  return parts[1] + "?" + params.join("&") + (parts[3] || "")
}

// Keep the invitation link itself available for copying.
function meetingJoinUrlFor(event) {
  return withGoogleAccount(meetingUrlFor(event), event,
    /^(https:\/\/meet\.google\.com(?::443)?(?:\/[^?#]*)?)(?:\?([^#]*))?(#.*)?$/i)
}

// The event's own page, used when there is nothing to join. Older files and
// third-party writers have no such field, which is why this is never assumed.
// A Google Calendar page opened in the wrong account falls back to the
// calendar's front page, so it gets the same account hint as Meet.
function eventUrlFor(event) {
  return withGoogleAccount(event ? safeUrl(event.eventUrl) : "", event,
    /^(https:\/\/(?:www\.google\.com\/calendar|calendar\.google\.com\/calendar)(?:\/[^?#]*)?)(?:\?([^#]*))?(#.*)?$/i)
}

var MEETING_HOSTS = [
  { pattern: /^meet\.google\.com$/, name: "Google Meet" },
  { pattern: /(^|\.)zoom\.(us|com)$/, name: "Zoom" },
  { pattern: /^teams\.(microsoft|live)\.com$/, name: "Teams" },
  { pattern: /(^|\.)webex\.com$/, name: "Webex" },
  { pattern: /^meet\.jit\.si$/, name: "Jitsi" },
  // Anyone can name a host jitsi.something, so it names the button but
  // never opens blind.
  { pattern: /(^|\.)jitsi\./, name: "Jitsi", anyoneCanHost: true },
  { pattern: /(^|\.)whereby\.com$/, name: "Whereby" }
]

// The service behind a meeting link, for "Join Zoom" rather than a bare
// "Join". "" for anything unknown or unsafe.
function meetingHost(url) {
  var service = meetingService(url)
  return service ? service.name : ""
}

function meetingService(url) {
  var match = safeUrl(url).match(/^https:\/\/(?:[^\/?#@]*@)?([^\/?#:]+)/)
  if (!match) return null
  var host = match[1].toLowerCase()
  for (var i = 0; i < MEETING_HOSTS.length; i++)
    if (MEETING_HOSTS[i].pattern.test(host)) return MEETING_HOSTS[i]
  return null
}

// The link a click opens without showing it first: the middle click on the
// clock, or a keybinding. Whoever sends an invitation sets its link, so only
// a known video service opens blind; any other link is shown in the panel.
function blindJoinUrl(event) {
  var url = meetingJoinUrlFor(event)
  var service = meetingService(url)
  return service && !service.anyoneCanHost ? url : ""
}

// encodeURIComponent leaves ' ( ) ! * alone, and safeUrl refuses a quote,
// so a title like "Ana's party" would otherwise build a link nobody opens.
function encodeQuery(value) {
  return encodeURIComponent(text(value)).replace(/[!'()*]/g, function(c) {
    return "%" + c.charCodeAt(0).toString(16).toUpperCase()
  })
}

// A location that is a link or names a video service is not somewhere you
// can be driven to.
var VIRTUAL_LOCATION = /^(google meet|meet|zoom|microsoft teams( meeting)?|teams|webex|jitsi|whereby|online|virtual)$/i

function mapsUrl(location) {
  var place = text(location).trim()
  if (place === "" || /[a-z][a-z0-9+.\-]*:\/\//i.test(place) || /^www\./i.test(place) || VIRTUAL_LOCATION.test(place))
    return ""
  return "https://www.google.com/maps/search/?api=1&query=" + encodeQuery(place)
}

// Turn the QML file URL of a bundled script into the absolute path a process
// needs.
function localPathFromUrl(fileUrl) {
  var path = text(fileUrl)
  if (path.indexOf("file://") === 0) path = path.substring(7)
  try {
    return decodeURIComponent(path)
  } catch (error) {
    return path
  }
}

// The same path shortened to ~ for a person to paste. Derived rather than
// hardcoded: `omarchy plugin add` uses the manifest id, but a hand-cloned
// checkout can live anywhere, and a wrong path in the one message a new user
// sees is worse than no message.
function commandPathFromUrl(fileUrl, home) {
  var path = localPathFromUrl(fileUrl)
  if (home && path.indexOf(home + "/") === 0) path = "~" + path.substring(home.length)
  return path
}

// ---- Event times

// An all-day row's start and end are dates. They are read as local
// midnight: Date.parse would read a bare date as UTC midnight, a day early
// west of Greenwich.
function instantOf(value, allDay) {
  var raw = text(value)
  if (allDay) {
    var day = dateFromKey(raw.substr(0, 10), null)
    return day ? day.getTime() : NaN
  }
  return Date.parse(raw)
}

// { start, end } in ms. An end that is missing or before the start
// collapses onto the start.
function timeRange(event) {
  if (!event) return { start: NaN, end: NaN }
  var start = instantOf(event.start, event.allDay)
  var end = instantOf(event.end, event.allDay)
  if (isNaN(end) || end < start) end = start
  return { start: start, end: end }
}

// Where an agenda row sits relative to now: "past", "now" or "later".
// All-day events are always "later" -- dimming a birthday at 00:01 would
// say it is over when it is the whole day.
function eventPhase(event, nowMs) {
  if (!event || event.allDay) return "later"
  var range = timeRange(event)
  if (isNaN(range.start)) return "later"
  if (range.end <= nowMs) return "past"
  if (range.start <= nowMs) return "now"
  return "later"
}

// The agenda row the "now" line is drawn above: the first timed event that
// has not started. `events.length` means the line goes after the last row,
// which is how a finished day still says where you are in it.
function nowLineIndex(events, nowMs) {
  var list = events || []
  for (var i = 0; i < list.length; i++) {
    var event = list[i]
    if (!event || event.allDay) continue
    var startMs = Date.parse(event.start)
    if (!isNaN(startMs) && startMs > nowMs) return i
  }
  return list.length
}

// How long before the start, and after the end, a meeting still counts as
// joinable. A Join button on next Tuesday's meeting is noise that dilutes the
// one that matters, so the affordance only appears around the actual time.
var JOIN_LEAD_MINUTES = 15
var JOIN_GRACE_MINUTES = 15

function isJoinableNow(event, nowMs, todayKey) {
  if (!meetingUrlFor(event)) return false

  // An all-day event has no useful clock window, so it stays joinable for the
  // whole day it belongs to.
  if (event.allDay) return event.dateKey === todayKey

  var range = timeRange(event)
  if (isNaN(range.start)) return false
  return nowMs >= range.start - JOIN_LEAD_MINUTES * MINUTE_MS
    && nowMs <= range.end + JOIN_GRACE_MINUTES * MINUTE_MS
}

// ---- Agenda. What a row is (event, task or deadline) is read from the
//      title and calendar name, because that is all the synced file says:
//      Todoist marks a finished task with a check mark, and deadlines are a
//      naming habit.

var DONE_PREFIX = /^\s*[\u2713\u2714\u2611]\s*/
var DEADLINE_PREFIX = /^\s*(prazo|deadline|due)\s*[:\-\u2013]\s*/i
var TASK_CALENDAR = /todoist|tasks|tarefas/i

// { kind: "event" | "task" | "deadline", done, title } with the markers
// stripped from the title. A deadline stays a deadline on a task calendar:
// the prefix is the more deliberate signal.
function classifyEvent(event) {
  var original = text(event && event.title)
  var title = original
  var done = DONE_PREFIX.test(title)
  if (done) title = title.replace(DONE_PREFIX, "")
  var deadline = DEADLINE_PREFIX.test(title)
  if (deadline) title = title.replace(DEADLINE_PREFIX, "")
  var task = done || TASK_CALENDAR.test(text(event && event.calendarName))
  return {
    kind: deadline ? "deadline" : (task ? "task" : "event"),
    done: done,
    title: title.trim() || original.trim()
  }
}

// A copy of the row with what the agenda needs to draw it. The original
// `title` is kept for anything sent back to the event command.
function agendaItem(event) {
  var item = {}
  for (var field in event) item[field] = event[field]
  var kind = classifyEvent(event)
  var range = timeRange(event)
  item.kind = kind.kind
  item.done = kind.done
  item.displayTitle = kind.title
  item.startMs = range.start
  item.endMs = range.end
  return item
}

// Deadlines first, they are what a day is judged by; finished tasks last.
function agendaRank(item) {
  if (item.done) return 3
  if (item.kind === "deadline") return 0
  return item.kind === "event" ? 1 : 2
}

function sortedItems(events) {
  var allDay = []
  var timed = []
  for (var i = 0; i < (events || []).length; i++) {
    if (!events[i]) continue
    var item = agendaItem(events[i])
    if (item.allDay) allDay.push(item)
    else timed.push(item)
  }
  // Ties keep the sync's order; Array.sort is not stable in every engine.
  var position = function(list, item) { return list.indexOf(item) }
  var byRank = allDay.slice()
  allDay.sort(function(a, b) { return agendaRank(a) - agendaRank(b) || position(byRank, a) - position(byRank, b) })
  var byStart = timed.slice()
  timed.sort(function(a, b) {
    return (a.startMs - b.startMs) || (a.endMs - b.endMs) || position(byStart, a) - position(byStart, b)
  })
  return { allDay: allDay, timed: timed }
}

// One day's events for the month grid's tooltip: all-day events first, then
// timed ones by start. An event that began the day before has no start on
// this day, so its startMs is null. `past` and `current` follow the agenda's
// eventPhase, so an all-day event is never past. `done` and `declined` are
// the two states the agenda strikes out. The rest past `limit` is only counted.
function dayPreview(index, key, limit, nowMs) {
  var sections = sortedItems(eventsForDateKey(index, key))
  var items = sections.allDay.concat(sections.timed)
  var max = Math.max(0, Number(limit) || 0)
  return { rows: previewRows(items.slice(0, max), key, nowMs), more: Math.max(0, items.length - max) }
}

// The all-day events the week and day views fold into "+N": the day's all-day events
// after the first `shown`, in the order of the all-day band, as dayPreview's
// rows. The tooltip lists only these, since the rest are on screen.
function hiddenAllDayPreview(index, key, shown, nowMs) {
  var allDay = sortedItems(eventsForDateKey(index, key)).allDay
  return { rows: previewRows(allDay.slice(Math.max(0, Number(shown) || 0)), key, nowMs), more: 0 }
}

// The tooltip rows for agenda items on the day `key`, see dayPreview.
function previewRows(items, key, nowMs) {
  var dayStart = dayStartMs(key)
  return items.map(function(item) {
    var phase = eventPhase(item, nowMs)
    return {
      title: item.displayTitle,
      allDay: item.allDay === true,
      startMs: !item.allDay && item.startMs >= dayStart ? item.startMs : null,
      color: item.color || "",
      past: phase === "past",
      current: phase === "now",
      done: item.done === true,
      declined: isDeclined(item)
    }
  })
}

// One day of the agenda. Every item is the event plus kind, done,
// displayTitle, startMs, endMs and phase. nowIndex is where the now line
// goes in `timed` (see nowLineIndex), or -1 on any day but today.
function daySections(events, nowMs, isToday) {
  var sections = sortedItems(events)
  var all = sections.allDay.concat(sections.timed)
  for (var i = 0; i < all.length; i++) all[i].phase = eventPhase(all[i], nowMs)
  return {
    allDay: sections.allDay,
    timed: sections.timed,
    nowIndex: isToday ? nowLineIndex(sections.timed, nowMs) : -1
  }
}

// The timed row the agenda opens on: the row of the now line. -1 means the
// top of the day: any day but today, and a today with no timed event, which
// draws no now line.
function openingRowIndex(sections) {
  var timed = sections && sections.timed || []
  var nowIndex = sections ? sections.nowIndex : -1
  return nowIndex < 0 || timed.length === 0 ? -1 : nowIndex
}

// Far enough to reach past a holiday week; the sync rarely writes further.
var UPCOMING_HORIZON_DAYS = 60

// The next days after `fromKey` that have something open, each with its
// first rows (all-day first, then by time), how many more there are, and
// every row for a day the panel opens in place.
// Finished tasks are left out: nobody plans around them.
function upcomingDays(eventIndex, fromKey, maxDays, maxRows) {
  var daysWanted = maxDays === undefined ? 5 : maxDays
  var rowsWanted = maxRows === undefined ? 3 : maxRows
  var out = []
  for (var offset = 1; offset <= UPCOMING_HORIZON_DAYS && out.length < daysWanted; offset++) {
    var key = addDays(fromKey, offset)
    var sections = sortedItems(eventsForDateKey(eventIndex, key))
    var rows = sections.allDay.concat(sections.timed).filter(function(item) { return !item.done })
    if (rows.length === 0) continue
    out.push({ key: key, rows: rows.slice(0, rowsWanted), more: Math.max(0, rows.length - rowsWanted), all: rows })
  }
  return out
}

// "1 meeting · 2 deadlines · 3 tasks": timed events are meetings, all-day
// events just events; finished work is counted apart from open work.
function daySummary(sections, lang) {
  var counts = { meetings: 0, events: 0, deadlines: 0, tasks: 0, done: 0 }
  var items = ((sections && sections.allDay) || []).concat((sections && sections.timed) || [])
  for (var i = 0; i < items.length; i++) {
    var item = items[i]
    if (item.done) counts.done++
    else if (item.kind === "deadline") counts.deadlines++
    else if (item.kind === "task") counts.tasks++
    else if (item.allDay) counts.events++
    else counts.meetings++
  }
  var parts = []
  var order = ["meetings", "events", "deadlines", "tasks", "done"]
  for (var o = 0; o < order.length; o++)
    if (counts[order[o]] > 0) parts.push(Strings.trn(lang, "summary." + order[o], counts[order[o]]))
  return parts.length > 0 ? parts.join(" · ") : Strings.tr(lang, "summary.empty")
}

// "Today", "Tomorrow", "Yesterday" for a day heading, "" for any other day.
function relativeDayLabel(key, todayKey, lang) {
  var offset = daysBetween(todayKey, key)
  if (offset === 0) return Strings.tr(lang, "day.today")
  if (offset === 1) return Strings.tr(lang, "day.tomorrow")
  if (offset === -1) return Strings.tr(lang, "day.yesterday")
  return ""
}

// ---- Relative time

// "8 min", "2 h", "1 h 30 min".
function spanText(minutes, lang) {
  if (minutes < 60) return Strings.tr(lang, "unit.min", [minutes])
  var hours = Math.floor(minutes / 60)
  var rest = minutes % 60
  return rest === 0 ? Strings.tr(lang, "unit.h", [hours]) : Strings.tr(lang, "unit.hmin", [hours, rest])
}

// The number a span starts with, which is what decides "falta" or "faltam".
function spanCount(minutes) {
  return minutes < 60 ? minutes : Math.floor(minutes / 60)
}

function dayDistanceText(offset, lang, long) {
  if (offset === 0) return Strings.tr(lang, "rel.today")
  if (offset === 1) return Strings.tr(lang, "rel.tomorrow")
  if (offset === -1) return Strings.tr(lang, "rel.yesterday")
  if (offset > 1) return Strings.trn(lang, long ? "rel.long.inDays" : "rel.inDays", offset)
  return Strings.trn(lang, "rel.daysAgo", -offset)
}

// When an event is, said relative to now: "in 8 min", "now · 12 min left",
// "ended 2 h ago", "tomorrow", "in 3 days". `long` gives the inspector's
// fuller phrasing ("starts in 8 min", "happening now · 12 min left").
// Countdowns round up, so "in 1 min" lasts until the start rather than
// reading "in 0 min"; time since rounds down.
function relativeTime(event, nowMs, lang, long) {
  if (!event) return ""
  var todayKey = keyForMs(nowMs)
  var range = timeRange(event)

  if (event.allDay || isNaN(range.start))
    return dayDistanceText(daysBetween(todayKey, event.dateKey || text(event.start).substr(0, 10)), lang, long)

  if (nowMs < range.start) {
    var until = range.start - nowMs
    if (keyForMs(range.start) !== todayKey && until >= HOUR_MS)
      return dayDistanceText(daysBetween(todayKey, keyForMs(range.start)), lang, long)
    if (until < MINUTE_MS) return Strings.tr(lang, long ? "rel.long.startingNow" : "rel.now")
    var span = spanText(Math.ceil(until / MINUTE_MS), lang)
    return Strings.tr(lang, long ? "rel.long.startsIn" : "rel.in", [span])
  }

  if (nowMs < range.end) {
    var left = Math.ceil((range.end - nowMs) / MINUTE_MS)
    return Strings.trn(lang, long ? "rel.long.left" : "rel.left", spanCount(left), [spanText(left, lang)])
  }

  if (keyForMs(range.end) !== todayKey)
    return dayDistanceText(daysBetween(todayKey, keyForMs(range.start)), lang, long)
  var ago = Math.max(1, Math.floor((nowMs - range.end) / MINUTE_MS))
  if (ago >= 60) ago = Math.floor(ago / 60) * 60
  return Strings.tr(lang, "rel.endedAgo", [spanText(ago, lang)])
}

// ---- Bar label

var MAX_ANNOUNCE_TITLE = 28

// The lengths Settings > Bar offers for an announced title.
var TITLE_LIMIT_CHOICES = [12, 16, 20, 28, 40]

// The announced title length from the settings: 8 to 60 characters, as
// the manifest allows, and the default for anything else.
function announceTitleLimit(value) {
  var chars = Math.round(Number(value))
  return chars >= 8 && chars <= 60 ? chars : MAX_ANNOUNCE_TITLE
}

// The lengths Settings offers, with a length written by hand in shell.json
// added in its place so the page still shows what the bar uses.
function titleLimitChoices(current) {
  var chars = announceTitleLimit(current)
  if (TITLE_LIMIT_CHOICES.indexOf(chars) !== -1) return TITLE_LIMIT_CHOICES.slice()
  return TITLE_LIMIT_CHOICES.concat([chars]).sort(function(a, b) { return a - b })
}

// A bar label is a fixed budget of horizontal space shared with every other
// widget, so a long event title has to give.
function truncateTitle(title, limit) {
  var full = text(title)
  var max = limit || MAX_ANNOUNCE_TITLE
  if (full.length <= max) return full
  return full.substring(0, max - 1).replace(/\s+$/, "") + "…"
}

// The timed rows worth interrupting someone for, once each: a multi-day
// event appears on several days with the same id and start.
function announceableEvents(events) {
  var out = []
  var seen = {}
  for (var i = 0; i < (events || []).length; i++) {
    var event = events[i]
    if (!event || event.allDay || isDeclined(event) || isNoisyEventType(event)) continue
    if (classifyEvent(event).done) continue
    var range = timeRange(event)
    var key = eventIdentity(event) + "|" + range.start
    if (isNaN(range.start) || seen[key]) continue
    seen[key] = true
    out.push({ event: event, start: range.start, end: range.end })
  }
  return out
}

var IMMINENT_MINUTES = 10
var LIVE_MINUTES = 2

// The bar's escalation: "soon" inside the lead time, "imminent" in the last
// 10 minutes (or the whole lead, when that is shorter), "live" once an event
// starts: for its first 2 minutes, or until its end with liveUntilEnd. When
// both apply, the event that has just started wins its first 2 minutes;
// after that the next one takes over, unless keepCurrent. `extra` counts
// the other events starting at the same moment. A lead of 0 means the user
// asked for the clock alone.
function barState(events, nowMs, leadMinutes, options) {
  var lead = Number(leadMinutes) || 0
  var opts = options || {}
  var idle = { phase: "idle", event: null, extra: 0, countdownMs: 0 }
  if (lead <= 0) return idle

  var candidates = announceableEvents(events)
  var live = null
  var soon = null
  for (var i = 0; i < candidates.length; i++) {
    var c = candidates[i]
    var started = c.start <= nowMs && nowMs < c.end
    if (started && (opts.liveUntilEnd || nowMs - c.start <= LIVE_MINUTES * MINUTE_MS)) {
      // The latest to start is the one under way now.
      if (!live || c.start > live.start) live = c
    } else if (c.start > nowMs && c.start - nowMs <= lead * MINUTE_MS && (!soon || c.start < soon.start)) {
      soon = c
    }
  }

  var chosen = soon
  var phase = soon ? "soon" : "idle"
  if (live && (!soon || opts.keepCurrent || nowMs - live.start <= LIVE_MINUTES * MINUTE_MS)) {
    chosen = live
    phase = "live"
  }
  if (!chosen) return idle

  var countdownMs = chosen.start - nowMs
  if (phase === "soon" && countdownMs <= Math.min(IMMINENT_MINUTES, lead) * MINUTE_MS) phase = "imminent"

  var extra = 0
  for (var j = 0; j < candidates.length; j++)
    if (candidates[j] !== chosen && candidates[j].start === chosen.start) extra++

  return { phase: phase, event: chosen.event, extra: extra, countdownMs: countdownMs }
}

// The words after the clock for a barState: "Standup in 8 min", "Now:
// Standup", or "" when idle. The "+N" chip is drawn apart from it.
function barLabel(state, lang, limit) {
  if (!state || !state.event || state.phase === "idle") return ""
  var title = truncateTitle(classifyEvent(state.event).title, limit)
  if (state.phase === "live") return Strings.tr(lang, "bar.live", [title])
  return Strings.tr(lang, "bar.soon", [title, spanText(Math.max(1, Math.ceil(state.countdownMs / MINUTE_MS)), lang)])
}

// How far through an event nowMs is: `done` from 0 to 1, the whole minutes
// left (rounded up, at least 1, like the countdowns) and when it ends.
function eventProgress(event, nowMs) {
  var range = timeRange(event)
  var length = range.end - range.start
  return {
    done: length > 0 ? Math.min(1, Math.max(0, (nowMs - range.start) / length)) : 0,
    leftMinutes: Math.max(1, Math.ceil((range.end - nowMs) / MINUTE_MS)),
    endMs: range.end
  }
}

// ---- Mouse buttons

var CLICK_BUTTONS = ["left", "middle", "right"]
var CLICK_ACTIONS = ["panel", "join", "format"]
var DEFAULT_CLICKS = { left: "panel", middle: "join", right: "format" }

// What a mouse button does on the clock: open the panel, join the current
// or next meeting, or cycle the clock format. Anything else in the settings
// falls back to the button's default.
function clickAction(button, value) {
  var action = text(value).trim()
  return CLICK_ACTIONS.indexOf(action) === -1 ? DEFAULT_CLICKS[button] : action
}

// The three buttons' actions from the settings. At least one button opens
// the panel, since the settings live there: a shell.json that leaves none
// gives the click back to the panel.
function clickActions(left, middle, right) {
  var actions = { left: clickAction("left", left), middle: clickAction("middle", middle), right: clickAction("right", right) }
  if (actions.left !== "panel" && actions.middle !== "panel" && actions.right !== "panel") actions.left = "panel"
  return actions
}

// True for the only button that opens the panel: Settings keeps it there.
function clickLocked(actions, button) {
  if (!actions || actions[button] !== "panel") return false
  for (var i = 0; i < CLICK_BUTTONS.length; i++) {
    if (CLICK_BUTTONS[i] !== button && actions[CLICK_BUTTONS[i]] === "panel") return false
  }
  return true
}

// The first button that cycles the clock format, or "" when none does.
function formatButton(actions) {
  for (var i = 0; i < CLICK_BUTTONS.length; i++) {
    if (actions && actions[CLICK_BUTTONS[i]] === "format") return CLICK_BUTTONS[i]
  }
  return ""
}

// The tooltip's last line, one phrase per button in order: "Click: open
// the panel · Middle click: join the next meeting · Right click: change
// the format".
function clickTooltip(actions, lang) {
  var parts = []
  for (var i = 0; i < CLICK_BUTTONS.length; i++) {
    var button = CLICK_BUTTONS[i]
    var action = clickAction(button, actions ? actions[button] : "")
    parts.push(Strings.tr(lang, "bar.tooltipPart", [Strings.tr(lang, "bar.click." + button), Strings.tr(lang, "bar.action." + action)]))
  }
  return parts.join(" · ")
}

// The meeting the join button means: the one being announced,
// else one under way (the latest to start), else the next one today.
function meetingToJoin(events, nowMs, announced) {
  if (announced && meetingUrlFor(announced)) return announced
  var todayKey = keyForMs(nowMs)
  var current = null
  var next = null
  for (var i = 0; i < (events || []).length; i++) {
    var event = events[i]
    if (!event || event.allDay || !meetingUrlFor(event)) continue
    var range = timeRange(event)
    if (range.start <= nowMs && nowMs < range.end) {
      if (!current || range.start > timeRange(current).start) current = event
    } else if (range.start > nowMs && keyForMs(range.start) === todayKey) {
      if (!next || range.start < timeRange(next).start) next = event
    }
  }
  return current || next
}

// ---- Reminders. Desktop notifications fire at each event's own reminder
//      times (the `reminders` minutes the sync writes); a meeting with none
//      still gets one, because a link is the thing people miss. Fired keys
//      are kept by the caller so a shell reload never repeats one.

var DEFAULT_REMINDER_MINUTES = 10
// Long enough to outlive any clock or timezone wobble after the event.
var FIRED_RETENTION_MS = DAY_MS

// Minutes before the start, ascending. All-day events get none unless the
// calendar set some.
function reminderMinutesFor(event, fallbackMinutes) {
  var minutes = []
  var raw = event && event.reminders
  if (Array.isArray(raw)) {
    for (var i = 0; i < raw.length; i++) {
      var n = typeof raw[i] === "number" ? Math.round(raw[i]) : (/^\s*\d+\s*$/.test(text(raw[i])) ? Number(raw[i]) : NaN)
      if (isFinite(n) && n >= 0 && minutes.indexOf(n) === -1) minutes.push(n)
    }
  }
  if (minutes.length === 0 && event && !event.allDay && meetingUrlFor(event))
    minutes.push(fallbackMinutes === undefined ? DEFAULT_REMINDER_MINUTES : Number(fallbackMinutes))
  return minutes.sort(function(a, b) { return a - b })
}

// The start is part of the key, so a rescheduled event reminds again.
function reminderKey(event, minutes) {
  return reminderEventKey(event) + "|" + minutes
}

function isFired(fired, key) {
  if (!fired) return false
  if (Array.isArray(fired)) return fired.indexOf(key) !== -1
  return Object.prototype.hasOwnProperty.call(fired, key)
}

// The reminders to show now, one per event: the latest one whose time has
// come, while the event has not started -- so a laptop that slept through
// a reminder still gives it on waking, but never for something already
// under way. `keys` lists every reminder of that event the notification
// stands for; mark them all fired (markFired). Anything due before
// options.notBeforeMs is left alone: pass the time the fired-key store was
// created, so a first run does not flood a backlog.
// options: { notBeforeMs, fallbackMinutes }.
// Returns [{ key, keys, event, minutes, fireAtMs, startMs }] by fire time.
function dueReminders(events, nowMs, firedKeys, options) {
  var opts = options || {}
  var notBefore = opts.notBeforeMs === undefined || opts.notBeforeMs === null ? -Infinity : Number(opts.notBeforeMs)
  var due = []
  var seen = {}

  for (var i = 0; i < (events || []).length; i++) {
    var event = events[i]
    if (!event || isDeclined(event) || isNoisyEventType(event) || classifyEvent(event).done) continue
    var startMs = timeRange(event).start
    if (isNaN(startMs) || startMs <= nowMs) continue

    var minutes = reminderMinutesFor(event, opts.fallbackMinutes)
    var keys = []
    var latest = null
    for (var m = 0; m < minutes.length; m++) {
      var key = reminderKey(event, minutes[m])
      var fireAtMs = startMs - minutes[m] * MINUTE_MS
      if (seen[key] || isFired(firedKeys, key) || fireAtMs > nowMs || fireAtMs < notBefore) continue
      seen[key] = true
      keys.push(key)
      if (!latest || fireAtMs > latest.fireAtMs) latest = { minutes: minutes[m], fireAtMs: fireAtMs, key: key }
    }
    if (latest)
      due.push({ key: latest.key, keys: keys, event: event, minutes: latest.minutes,
                 fireAtMs: latest.fireAtMs, startMs: startMs })
  }

  due.sort(function(a, b) { return (a.fireAtMs - b.fireAtMs) || (a.startMs - b.startMs) })
  return due
}

// A new fired map ({ key: startMs }) with the given dueReminders entries.
function markFired(fired, due) {
  var next = {}
  for (var key in (fired || {})) next[key] = fired[key]
  for (var i = 0; i < (due || []).length; i++) {
    var keys = due[i].keys || [due[i].key]
    for (var k = 0; k < keys.length; k++) next[keys[k]] = due[i].startMs
  }
  return next
}

// Drops keys whose event started more than a day ago; they can never be due
// again. Unreadable entries go too.
function pruneFired(fired, nowMs) {
  var next = {}
  for (var key in (fired || {})) {
    var startMs = Number(fired[key])
    if (isFinite(startMs) && startMs + FIRED_RETENTION_MS > nowMs) next[key] = startMs
  }
  return next
}

// "At start time", "10 minutes before", "1 day before": the largest whole
// unit the minutes divide into.
function reminderLabel(minutes, lang) {
  var n = Number(minutes)
  if (n === 0) return Strings.tr(lang, "reminder.atStart")
  if (n % 10080 === 0) return Strings.trn(lang, "reminder.weeks", n / 10080)
  if (n % 1440 === 0) return Strings.trn(lang, "reminder.days", n / 1440)
  if (n % 60 === 0) return Strings.trn(lang, "reminder.hours", n / 60)
  return Strings.trn(lang, "reminder.minutes", n)
}

// The inspector's reminder line, using the same rule as dueReminders.
function reminderSummary(event, lang, fallbackMinutes) {
  var minutes = reminderMinutesFor(event, fallbackMinutes)
  if (minutes.length === 0) return Strings.tr(lang, "insp.noReminder")
  var labels = []
  for (var i = 0; i < minutes.length; i++) labels.push(reminderLabel(minutes[i], lang))
  return Strings.tr(lang, "insp.reminders", [labels.join(", ")])
}

// ---- Reminder notifications: what the bar widget sends and remembers.

// How long after a reminder the panel offers to snooze it.
var SNOOZE_WINDOW_MS = 15 * MINUTE_MS

// One key per occurrence, whichever of its reminders fired.
function reminderEventKey(event) {
  return eventIdentity(event) + "|" + text(event && event.start)
}

// Older reminder state omitted the calendar. Resolve it from the events
// that today's bar can see, using the former first-match rule for fired
// reminders and the saved details to identify a pending snooze.
function migrateReminderKeys(store, events) {
  var legacy = store.legacy
  if (!legacy) return

  function move(group, oldKey, newKey) {
    if (!isFired(store[group], newKey)) store[group][newKey] = legacy[group][oldKey]
    delete legacy[group][oldKey]
  }

  for (var i = 0; i < events.length; i++) {
    var event = events[i]
    if (!event || !event.calendarId || !event.id || !event.start) continue
    var oldKey = text(event.id) + "|" + text(event.start)
    var newKey = reminderEventKey(event)
    var snoozed = legacy.snoozed[oldKey]
    var saved = snoozed && snoozed.event
    if (saved && saved.title === event.title && saved.end === event.end &&
        text(saved.eventUrl) === text(event.eventUrl)) {
      saved.calendarId = event.calendarId
      move("snoozed", oldKey, newKey)
    }
    if (isDeclined(event) || isNoisyEventType(event) || classifyEvent(event).done) continue
    if (isFired(legacy.recent, oldKey)) move("recent", oldKey, newKey)
    var minutes = reminderMinutesFor(event)
    for (var m = 0; m < minutes.length; m++) {
      var oldReminder = oldKey + "|" + minutes[m]
      if (isFired(legacy.fired, oldReminder))
        move("fired", oldReminder, reminderKey(event, minutes[m]))
    }
  }
  if (!["fired", "recent", "snoozed"].some(function(group) { return Object.keys(legacy[group]).length }))
    delete store.legacy
}

// `recent` maps reminderEventKey → when its reminder was sent.
function canSnoozeReminder(recent, event, nowMs) {
  var firedAt = recent ? recent[reminderEventKey(event)] : undefined
  return firedAt !== undefined && nowMs - firedAt < SNOOZE_WINDOW_MS
}

// `recent` without the entries too old to snooze.
function pruneRecentReminders(recent, nowMs) {
  var next = {}
  for (var key in (recent || {}))
    if (nowMs - Number(recent[key]) < SNOOZE_WINDOW_MS) next[key] = Number(recent[key])
  return next
}

// Only what a snoozed reminder needs to be rebuilt after a shell reload.
function slimReminderEvent(event) {
  var saved = {
    id: event.id, calendarId: event.calendarId,
    start: event.start, end: event.end, allDay: event.allDay === true,
    dateKey: event.dateKey, title: event.title, location: event.location,
    meetingUrl: event.meetingUrl, eventUrl: event.eventUrl
  }
  if (event.googleAccount) saved.googleAccount = event.googleAccount
  return saved
}

function capitalized(value) {
  var s = text(value)
  return s.charAt(0).toUpperCase() + s.slice(1)
}

// A reminder names the event only when `details` is true. Omarchy copies
// the text of every notification into process arguments, which other users
// of the computer can read, so by default it says "Event" and leaves the
// location out. The panel shows the rest.
function reminderTitle(event, lang, details) {
  if (!details) return Strings.tr(lang, "notify.anEvent")
  var title = text(event.title).trim()
  return truncateTitle(title || Strings.tr(lang, "common.noTitle"), 80)
}

// "Standup in 10 min", "Standup is starting"; an all-day event is just its
// title, the day goes in the body.
function reminderHeadline(event, nowMs, lang, details) {
  if (event.allDay) return reminderTitle(event, lang, details)
  var minutes = Math.ceil((timeRange(event).start - nowMs) / MINUTE_MS)
  return minutes >= 1
    ? Strings.tr(lang, "notify.title", [reminderTitle(event, lang, details), spanText(minutes, lang)])
    : Strings.tr(lang, "notify.titleNow", [reminderTitle(event, lang, details)])
}

// "13:00–13:45 · Google Meet", "Tomorrow · 09:00–09:30 · Room 4",
// "Tomorrow · all day". Clock times and weekday names are Qt's, so the
// caller passes formatTime(ms) and formatWeekday(ms). Without `details`
// the location is left out; the name of a known video service stays.
function reminderBody(event, nowMs, lang, formatTime, formatWeekday, details) {
  if (event.allDay)
    return capitalized(relativeTime(event, nowMs, lang)) + " · " + Strings.tr(lang, "insp.allDay")

  var range = timeRange(event)
  var parts = []
  var startKey = keyForMs(range.start)
  var todayKey = keyForMs(nowMs)
  if (startKey !== todayKey)
    parts.push(relativeDayLabel(startKey, todayKey, lang) || capitalized(formatWeekday(range.start)))
  var times = formatTime(range.start)
  if (range.end > range.start) times += "–" + formatTime(range.end)
  parts.push(times)

  var where = meetingHost(meetingUrlFor(event)) || (details ? truncateTitle(text(event.location).trim(), 48) : "")
  if (where) parts.push(where)
  return parts.join(" · ")
}

// omarchy-notification-send reads a leading "-g" or "--app-name=…" as an
// option, so a title that happens to look like one gets a word joiner in
// front and stays text.
function notificationArg(value) {
  var s = text(value)
  return /^-/.test(s) ? "\u2060" + s : s
}

// ---- Layout: which blocks the panel shows

// The agenda sits in its own column beside the calendar, or under it in one
// narrow column, the way the panel looked before the redesign.
var AGENDA_PLACEMENTS = ["beside", "below"]
var LAYOUT_PRESET_NAMES = ["minimal", "standard"]
// Standard is the panel as it was before these settings existed, so a
// missing key changes nothing for someone who never opened the menu.
// Minimal has no showNowProgress: the progress bar lives on the next up
// card, which Minimal turns off, and a key added to a preset later would
// make a stored preset match no preset at all.
var LAYOUT_PRESETS = {
  minimal: {
    agendaPlacement: "below", showYearProgress: false,
    showShortcutLegend: false, showQuickAdd: false, showNextUp: false, showUpcomingDays: false
  },
  standard: {
    agendaPlacement: "beside", showYearProgress: false,
    showShortcutLegend: true, showQuickAdd: true, showNextUp: true, showNowProgress: true, showUpcomingDays: true,
    showViewSwitch: true
  }
}

// The letter rows of a keyboard, by the XKB keycode of the first key of each
// row, as a US layout types them. Qt gives that keycode as nativeScanCode.
var US_KEY_ROWS = [
  { first: 24, keys: "qwertyuiop[]" },
  { first: 38, keys: "asdfghjkl" },
  { first: 52, keys: "zxcvbnm" }
]

// The shortcuts are Latin characters. A layout in another script (Cyrillic,
// Greek, Hebrew) types none of them, so its keys are read by their position,
// as a US layout types them. A Latin layout keeps the character it types:
// the "w" of AZERTY is its "w", wherever the key is. Everything up to Latin
// Extended-B counts as Latin, so "ü" on the bracket key stays "ü". So does a
// symbol (U+2000 to U+2BFF), which a Latin layout types with AltGr: the euro
// sign on the "e" key is not an "e". A capital gives the capital. The bracket
// keys have no case, so they follow Shift.
function shortcutText(text, scanCode, shift) {
  text = String(text || "")
  if (text.length !== 1) return text
  var code = text.charCodeAt(0)
  if (code <= 0x24F || (code >= 0x2000 && code <= 0x2BFF)) return text
  for (var i = 0; i < US_KEY_ROWS.length; i++) {
    var key = US_KEY_ROWS[i].keys.charAt(scanCode - US_KEY_ROWS[i].first)
    if (!key) continue
    if (key === "[") return shift ? "{" : "["
    if (key === "]") return shift ? "}" : "]"
    return text !== text.toLowerCase() ? key.toUpperCase() : key
  }
  return text
}

// The keyboard map as the lines of a tooltip: the title, then one key per
// line with its label. The keys are padded so the labels line up in a
// monospace font. `rows` are { keys, label }, the label already translated.
function shortcutLegendText(title, rows) {
  var width = 0
  for (var i = 0; i < rows.length; i++) width = Math.max(width, rows[i].keys.length)
  var lines = [title]
  for (var r = 0; r < rows.length; r++) {
    var keys = rows[r].keys
    while (keys.length < width) keys += " "
    lines.push(keys + "  " + rows[r].label)
  }
  return lines.join("\n")
}

// A copy, so the caller can persist or change it without touching the preset.
function layoutPreset(name) {
  var preset = LAYOUT_PRESETS[name] || LAYOUT_PRESETS.standard
  var copy = {}
  for (var key in preset) copy[key] = preset[key]
  return copy
}

// The stored settings as a full layout. shell.json is edited by hand too,
// so a value of the wrong type falls back to the standard preset.
function layoutFromSettings(settings) {
  var stored = settings || {}
  var layout = layoutPreset("standard")
  for (var key in layout) {
    var value = stored[key]
    if (key === "agendaPlacement") {
      if (AGENDA_PLACEMENTS.indexOf(value) !== -1) layout[key] = value
    } else if (typeof value === "boolean") {
      layout[key] = value
    }
  }
  return layout
}

// The preset a layout matches exactly, or "" when it was set by hand.
function layoutPresetName(layout) {
  for (var i = 0; i < LAYOUT_PRESET_NAMES.length; i++) {
    var preset = LAYOUT_PRESETS[LAYOUT_PRESET_NAMES[i]]
    var same = true
    for (var key in preset) if (layout[key] !== preset[key]) same = false
    if (same) return LAYOUT_PRESET_NAMES[i]
  }
  return ""
}

// ---- Sync state

var STALE_INTERVAL_MULTIPLIER = 4

// "missing" means we have nothing to show and should say so rather than
// render an empty calendar that looks like a quiet week.
function syncState(doc, nowMs, intervalSeconds) {
  if (!doc || !doc.syncedAt) return "missing"

  var syncedMs = Date.parse(doc.syncedAt)
  if (isNaN(syncedMs)) return "missing"

  var thresholdMs = intervalSeconds * STALE_INTERVAL_MULTIPLIER * 1000
  return (nowMs - syncedMs) > thresholdMs ? "stale" : "ok"
}

// ---- Writing. The sync decides what the panel may change: a calendar is
//      writable only when it is in the file's writableCalendars list. A
//      local event never is, even under a writable calendar's id.

function isWritable(event, writableCalendars) {
  if (!event || event.local || !writableCalendars || !writableCalendars.length) return false
  for (var i = 0; i < writableCalendars.length; i++)
    if (writableCalendars[i] && writableCalendars[i].id === event.calendarId) return true
  return false
}

// A writable calendar's "lacks" lists what the form offers that it cannot
// store ("guests", "meet", "color"). Absent means it lacks nothing, which
// is Google.
function calendarLacks(calendar, feature) {
  var lacks = (calendar && calendar.lacks) || []
  for (var i = 0; i < lacks.length; i++)
    if (lacks[i] === feature) return true
  return false
}

// The backend that wrote the events file: "caldav" for a source of
// "caldav/7.3.0", blank before the first sync.
function sourceBackend(source) {
  return text(source).split("/")[0]
}

// Today: the next half hour. Another day: 09:00. Always 30 minutes, and
// never past midnight, so the default always saves.
function defaultFormTimes(dateKeyText, now) {
  var start = 9 * 60
  if (String(dateKeyText) === keyForDate(now)) {
    var minutes = now.getHours() * 60 + now.getMinutes()
    start = Math.min(Math.ceil((minutes + 1) / 30) * 30, 23 * 60 + 30)
  }
  return { start: clockText(start), end: clockText(start + 30) }
}

// The event command's reply. `event` is the form a get returns, null for
// a write.
function parseWriteReply(output, lang) {
  try {
    var reply = JSON.parse(text(output).trim())
    if (reply && reply.ok === true) return { ok: true, error: "", event: reply.event || null }
    if (reply && typeof reply.error === "string") return { ok: false, error: reply.error, event: null }
  } catch (error) {}
  return {
    ok: false,
    error: Strings.tr(lang, "error.commandFailed", [text(output).slice(0, 200) || Strings.tr(lang, "error.noOutput")]),
    event: null
  }
}

// The form for a new event. Same shape as the one the event command's get
// returns (see sync/omarchy_calendar_sync/event_form.py), with Google's
// defaults. An end at "00:00" keeps the same end date: the command reads it
// as that midnight.
function newEventForm(dateKeyText, times, calendarId) {
  return {
    calendarId: calendarId, eventId: "", recurringEventId: "",
    title: "", allDay: false,
    startDate: dateKeyText, startTime: times.start,
    endDate: dateKeyText, endTime: times.end,
    location: "", description: "",
    guests: [], meet: false, meetUrl: "",
    repeat: "none", rrule: [],
    reminders: { useDefault: true, overrides: [] },
    busy: true, visibility: "default", colorId: "",
    guestsCanModify: false, guestsCanInviteOthers: true, guestsCanSeeOtherGuests: true
  }
}

function normalizeEmail(address) {
  return text(address).trim().toLowerCase()
}

function isValidEmail(address) {
  return /^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(text(address))
}

// The guests who would get an email: everyone but the calendar's owner.
// An attendee with no address cannot get one: an iCalendar source can
// report only your own answer, with no email beside it.
function otherGuests(form) {
  var me = normalizeEmail(calendarIdentity(form.calendarId))
  var out = []
  var guests = form.guests || []
  for (var i = 0; i < guests.length; i++) {
    var email = normalizeEmail(guests[i].email)
    if (email && email !== me) out.push(guests[i])
  }
  return out
}

// Suggestions for the guest field, in the sync's order (most frequent
// first): the email contains the text, or a word of the name starts with it.
function matchGuests(suggestions, query, guests, limit) {
  var wanted = normalizeEmail(query)
  if (!wanted) return []
  var taken = {}
  for (var g = 0; g < (guests || []).length; g++) taken[normalizeEmail(guests[g].email)] = true
  var out = []
  var list = suggestions || []
  for (var i = 0; i < list.length && out.length < (limit || 5); i++) {
    var email = normalizeEmail(list[i].email)
    if (taken[email]) continue
    var words = text(list[i].name).toLowerCase().split(/\s+/)
    var byName = false
    for (var w = 0; w < words.length; w++) if (words[w] && words[w].indexOf(wanted) === 0) byName = true
    if (email.indexOf(wanted) >= 0 || byName) out.push(list[i])
  }
  return out
}

// Returns the same array when nothing was added, so the caller can tell.
function addGuest(guests, address) {
  var email = normalizeEmail(address)
  if (!isValidEmail(email)) return guests
  for (var i = 0; i < guests.length; i++)
    if (normalizeEmail(guests[i].email) === email) return guests
  return guests.concat([{ email: email, optional: false, responseStatus: "needsAction", organizer: false }])
}

// Google's event colours, from `colors get` (the "event" section).
var EVENT_COLORS = [
  { id: "1", color: "#a4bdfc" }, { id: "2", color: "#7ae7bf" }, { id: "3", color: "#dbadff" },
  { id: "4", color: "#ff887c" }, { id: "5", color: "#fbd75b" }, { id: "6", color: "#ffb878" },
  { id: "7", color: "#46d6db" }, { id: "8", color: "#e1e1e1" }, { id: "9", color: "#5484ed" },
  { id: "10", color: "#51b749" }, { id: "11", color: "#dc2127" }
]

// The notification menu offers one popup at a fixed lead. Anything else an
// event already has (two reminders, an email, 2 weeks before) shows as
// "custom" and is sent back untouched unless the user picks another value.
var REMINDER_MINUTES = [5, 10, 30, 60, 1440]

function reminderChoice(reminders) {
  var r = reminders || { useDefault: true }
  if (r.useDefault !== false) return "default"
  var overrides = r.overrides || []
  if (overrides.length === 0) return "none"
  if (overrides.length === 1 && overrides[0].method === "popup"
      && REMINDER_MINUTES.indexOf(Number(overrides[0].minutes)) >= 0)
    return String(overrides[0].minutes)
  return "custom"
}

function remindersFor(choice) {
  if (choice === "default") return { useDefault: true, overrides: [] }
  if (choice === "none") return { useDefault: false, overrides: [] }
  return { useDefault: false, overrides: [{ method: "popup", minutes: Number(choice) }] }
}

// The notification menu for a form's reminders, with "custom" only when the
// event already has a setting the menu cannot express.
function reminderOptions(reminders, lang) {
  var options = [
    { value: "default", label: Strings.tr(lang, "reminder.default") },
    { value: "none", label: Strings.tr(lang, "reminder.none") }
  ]
  for (var i = 0; i < REMINDER_MINUTES.length; i++)
    options.push({ value: String(REMINDER_MINUTES[i]), label: reminderLabel(REMINDER_MINUTES[i], lang) })
  if (reminderChoice(reminders) === "custom")
    options.push({ value: "custom", label: Strings.tr(lang, "reminder.custom") })
  return options
}

// The start menu: every 15 minutes of the day. The end menu (fromMinutes is
// the start): from 15 minutes after the start up to midnight, with the
// duration, as Google shows it. "00:00" at the end means that midnight.
// Labels come from the caller's format; `lang` (default English) words the
// durations.
function timeOptions(fromMinutes, formatTime, withDuration, lang) {
  var options = []
  var first = fromMinutes < 0 ? 0 : fromMinutes + 15
  var last = fromMinutes < 0 ? 23 * 60 + 45 : 24 * 60
  for (var m = first; m <= last; m += 15) {
    var value = clockText(m)
    var label = formatTime(value)
    if (withDuration && fromMinutes >= 0) label += " (" + spanText(m - fromMinutes, lang || "en") + ")"
    options.push({ value: value, label: label })
  }
  return options
}

// Which weekday of its month a date is: 1 to 4, or -1 in the last 7 days.
// Kept in step with event_form.nth_weekday on the Python side.
function nthWeekday(key) {
  var p = partsOfKey(key)
  var daysInMonth = new Date(p.year, p.month + 1, 0).getDate()
  var weekday = new Date(p.year, p.month, p.day).getDay()
  return { n: p.day + 7 > daysInMonth ? -1 : Math.floor((p.day - 1) / 7) + 1, weekday: weekday }
}

// The repeat menu, labelled from the start date. `withCustom` adds the
// entry for a rule the presets cannot express, which is kept as it is.
function repeatOptions(key, lang, withCustom) {
  var p = partsOfKey(key)
  var nth = nthWeekday(key)
  var gender = Strings.weekdayGender(lang, nth.weekday)
  var weekday = Strings.tr(lang, "weekday." + nth.weekday)
  var options = [
    { value: "none", label: Strings.tr(lang, "repeat.none") },
    { value: "daily", label: Strings.tr(lang, "repeat.daily") },
    { value: "weekly", label: Strings.trFor(lang, "repeat.weekly", gender, [weekday]) },
    { value: "monthly", label: Strings.trFor(lang, "repeat.monthly", gender,
        [Strings.trFor(lang, "ordinal." + nth.n, gender), weekday]) },
    { value: "monthlyDate", label: Strings.tr(lang, "repeat.monthlyDate", [p.day]) },
    { value: "yearly", label: Strings.tr(lang, "repeat.yearly", [p.day, Strings.tr(lang, "month." + p.month)]) },
    { value: "weekdays", label: Strings.tr(lang, "repeat.weekdays") }
  ]
  if (withCustom) options.push({ value: "custom", label: Strings.tr(lang, "repeat.custom") })
  return options
}
