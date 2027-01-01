import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "Model.js" as Model
import "QuickAddParser.js" as QuickAddParser
import "Strings.js" as Strings

// The clock's calendar popup, in three columns: the month on the left, the
// selected day's agenda in the middle, and an inspector on the right that
// appears for one event's details or for the event form. This file owns the
// state, the events file, the settings, the keyboard and the write path; the
// columns draw what they are handed and signal back.
//
// BarWidget.qml owns the bar label and hands this panel the button to
// anchor against.
Panel {
  id: root
  moduleName: "tmn73.calendar"
  ipcTarget: "tmn73.calendar"
  manageIpc: false

  property var anchorItem: null

  // The bar tracks the widget mounted in its slot (BarWidget.qml), not this
  // nested panel. Everything the bar identifies a panel by has to be that
  // widget: the popout coordinator compares against `slot.activeItem`, and
  // switchPanelFrom looks the slot up the same way. It also owns reminders,
  // which is where snoozing goes.
  property var hostWidget: null
  // The bar stands on a screen edge, and its clock is a stack of lines.
  readonly property bool barVertical: !!hostWidget && hostWidget.vertical === true
  readonly property var barIdentity: hostWidget || root

  readonly property string language: Strings.resolveLanguage(setting("language", "auto"), Qt.locale().name)
  readonly property var uiLocale: Qt.locale(Strings.localeName(language))
  // Day and month names come from uiLocale; the order they go in is the
  // language's own.
  readonly property var datePatterns: language === "pt"
    ? { hero: "d 'de' MMMM", long: "dddd, d 'de' MMMM", day: "dddd, d 'de' MMMM 'de' yyyy", short: "ddd, d MMM", month: "MMMM 'de' yyyy" }
    : { hero: "MMMM d", long: "dddd, MMMM d", day: "dddd, MMMM d, yyyy", short: "ddd, MMM d", month: "MMMM yyyy" }

  function tr(key, args) {
    return Strings.tr(root.language, key, args)
  }

  function formatDate(date, style) {
    var text = root.uiLocale.toString(date, root.datePatterns[style])
    // Some locales abbreviate with a period ("ter.", "out."), which reads
    // as clutter in a dense list.
    return style === "short" ? text.replace(/\./g, "") : text
  }

  function formatTime(ms) {
    return Qt.formatDateTime(new Date(ms), root.eventTimeFormat)
  }

  // What the month grid's tooltip shows for a day, formatted: a heading like
  // the agenda's, then the day's events. The tooltip scrolls, so the cap is
  // only a guard against a day full of imported noise.
  function dayPreview(key) {
    return root.formatPreview(key, Model.dayPreview(root.eventIndex, key, 50, root.nowMs))
  }

  // The same tooltip on the time grid's all-day "+N": only the all-day
  // events the band has no room for.
  function hiddenAllDayPreview(key, shown) {
    return root.formatPreview(key, Model.hiddenAllDayPreview(root.eventIndex, key, shown, root.nowMs))
  }

  function formatPreview(key, preview) {
    var relative = Model.relativeDayLabel(key, root.todayKey, root.language)
    var date = root.formatDate(Model.dateFromKey(key, root.today), "long")
    return {
      heading: relative !== "" ? relative + " · " + date : date,
      rows: preview.rows.map(function(row) {
        return {
          title: row.title || root.tr("common.noTitle"),
          allDay: row.allDay,
          time: row.startMs === null ? "→" : root.formatTime(row.startMs),
          color: row.color,
          past: row.past,
          current: row.current,
          struck: row.done || row.declined
        }
      }),
      more: preview.more,
      moreText: Strings.trn(root.language, "agenda.more", preview.more),
      timeSample: root.formatTime(new Date(2000, 0, 1, 22, 0).getTime())
    }
  }

  // ---- Today. SystemClock keeps this honest across midnight while the
  //      panel is open. open() resets it, so a closed panel catches up
  //      when it shows.
  property date today: new Date()
  readonly property string todayKey: Model.keyForDate(today)
  // Ticks every minute, which is what a countdown needs; `today` only moves
  // at midnight.
  property date nowTick: new Date()
  readonly property real nowMs: nowTick.getTime()

  property int viewYear: today.getFullYear()
  property int viewMonth: today.getMonth()
  readonly property date viewDate: new Date(viewYear, viewMonth, 1)

  readonly property real yearDone: Model.yearProgress(today.getFullYear(), today.getMonth(), today.getDate())
  readonly property int yearDonePercent: Model.yearProgressPercent(today.getFullYear(), today.getMonth(), today.getDate())
  readonly property int birthYear: Model.parseBirthYear(setting("birthYear", 0), today.getFullYear())
  readonly property int age: Model.ageFromBirthYear(birthYear, today.getFullYear())
  readonly property int lifeExpectancy: Model.parseLifeExpectancy(setting("lifeExpectancy", 0))
  readonly property real lifeDone: Model.lifeProgress(age, lifeExpectancy)
  readonly property int lifeDonePercent: Model.lifeProgressPercent(age, lifeExpectancy)

  // Unset falls through to the locale's own first day, so a fresh install
  // matches the rest of the desktop rather than a hardcoded convention.
  readonly property int weekStart: Model.normalizedWeekStart(setting("weekStartDay", null), Qt.locale().firstDayOfWeek)
  readonly property var weekdays: Model.weekdayOrder(weekStart)
  readonly property bool showLunarDates: setting("showLunarDates", false) === true
  readonly property string lunarCalendar: String(setting("lunarCalendar", "vietnamese"))
  readonly property var weeks: Model.monthGrid(viewYear, viewMonth, weekStart, todayKey, eventIndex, showLunarDates, lunarCalendar)
  // Short day names trimmed of the trailing period some locales carry
  // ("ter." -> "TER"), so the header row stays a clean band of caps.
  readonly property var weekdayLabels: weekdays.map(function(day) {
    return String(root.uiLocale.dayName(day, Locale.ShortFormat)).replace(/\.$/, "").toUpperCase()
  })

  // ---- Events, from whatever wrote the state file. Google, khal, an ICS
  //      feed and a shell script all look identical from here. The bar
  //      widget reads and watches the file, since it is always loaded; this
  //      panel shows the document it holds.
  readonly property var rawEventDoc: (hostWidget && hostWidget.eventDoc) || null
  property var calendarColors: ({})
  property string themeColorsRaw: ""
  readonly property var themePalette: Model.themeColorPalette(root.themeColorsRaw, {
    accent: root.hexOf(Commons.Color.accent),
    urgent: root.hexOf(Commons.Color.urgent),
    warning: root.hexOf(Commons.Color.warning),
    muted: root.hexOf(Commons.Color.muted),
    foreground: root.hexOf(Commons.Color.foreground),
    background: root.hexOf(Commons.Color.background)
  })
  readonly property var eventDoc: Model.applyCalendarColors(root.rawEventDoc, root.calendarColors, root.themePalette)
  readonly property bool eventVersionMismatch: !!hostWidget && hostWidget.eventVersionMismatch === true

  function hexOf(c) {
    if (!c || c.a === undefined) return ""
    var toHex = function(v) {
      var n = Math.max(0, Math.min(255, Math.round(v * 255)))
      return (n < 16 ? "0" : "") + n.toString(16)
    }
    return "#" + toHex(c.r) + toHex(c.g) + toHex(c.b)
  }
  // Hiding happens here rather than in the sync, so toggling a calendar back
  // on is instant.
  readonly property var eventIndex: Model.indexEventsByDate(Model.visibleEvents(
    eventDoc ? eventDoc.events : [], hiddenCalendars, {
      hideWorkingLocation: !showWorkingLocation,
      hideDeclined: hideDeclined
    }))

  // Matches the sync timer's interval. Model.syncState allows four of these
  // to elapse before calling the file stale, so one missed run stays quiet.
  readonly property int syncIntervalSeconds: 300
  readonly property string syncState: eventVersionMismatch
    ? "version"
    : Model.syncState(eventDoc, nowMs, syncIntervalSeconds)

  // Spelled out in full because the people who need it installed from the
  // marketplace and never opened the README. Resolved from this file's own
  // location, so it is right however the plugin was installed.
  readonly property string setupCommand: Model.commandPathFromUrl(
    Qt.resolvedUrl("sync/setup"), Quickshell.env("HOME") || "")
  // A CalDAV account turns writing on in its own setup: --write would start
  // the Google Cloud one.
  readonly property string writeSetupCommand: root.setupCommand + (root.caldavSource ? " --caldav" : " --write")

  // Which blocks the panel shows. See Model.layoutFromSettings.
  readonly property var layout: Model.layoutFromSettings(root.settings)
  readonly property bool agendaBelow: root.layout.agendaPlacement === "below"
  readonly property bool showYearProgress: root.layout.showYearProgress
  // Google's working-location markers describe no commitment, so they are
  // out by default. Declined invitations stay in: you probably still want
  // to see what you said no to.
  readonly property bool showWorkingLocation: setting("showWorkingLocation", false)
  readonly property bool hideDeclined: setting("hideDeclined", false)
  readonly property string eventTimeFormat: String(setting("eventTimeFormat", "HH:mm") || "HH:mm")

  // Held as local state rather than read off `settings`: persisting
  // round-trips through shell.json asynchronously, so a binding would still
  // serve the old value when a second click arrives.
  property var hiddenCalendars: []
  // Calendars the panel shows but the bar does not announce.
  property var quietCalendars: []
  readonly property var configuredClockFormats: Model.configuredClockFormats(setting(barVertical ? "verticalFormats" : "formats", []))

  // ---- Writing. The sync lists the calendars the panel may change; with no
  //      list, quick add goes to Google Calendar in the browser instead,
  //      except for CalDAV, whose events are not in Google.
  readonly property var writableCalendars: (eventDoc && eventDoc.writableCalendars) || []
  readonly property bool canWrite: writableCalendars.length > 0
  readonly property bool caldavSource: Model.sourceBackend(eventDoc ? eventDoc.source : "") === "caldav"
  property bool formOpen: false
  // The form the event form opens with: a get's reply, or a new one.
  property var formInitial: null
  property bool writeBusy: false
  property string writeError: ""
  // What the running command is for: "edit" and "delete" run a get first,
  // "save" and "remove" are the writes.
  property string pendingPurpose: ""
  // What to say once the running write succeeds.
  property string pendingToast: ""
  // The event a plain delete waits to confirm, as a form.
  property var pendingDelete: null
  // The open two-answer question, if any; see ask().
  property string choiceMessage: ""
  property string choiceFirst: ""
  property string choiceSecond: ""
  property var choiceCallback: null

  // Only ever this file, next to this plugin. Never a path from the events
  // file: any program can write that file.
  readonly property string eventCommand: Model.localPathFromUrl(
    Qt.resolvedUrl("sync/omarchy-calendar-event"))

  // ---- The selected day and event.
  property string selectedDayKey: todayKey

  readonly property string calendarView: Model.calendarView(setting("calendarView", "month"))
  readonly property bool dayView: calendarView === "day"
  // The week and the day are the same time grid, with seven days or one.
  readonly property bool timeGridView: calendarView !== "month"
  readonly property int gridStepDays: dayView ? 1 : 7
  readonly property string weekStartKey: Model.weekStartKey(selectedDayKey, weekStart)
  readonly property var gridDays: {
    var out = []
    for (var i = 0; i < gridStepDays; i++) {
      var key = Model.addDays(dayView ? selectedDayKey : weekStartKey, i)
      var date = Model.dateFromKey(key, today)
      var sections = Model.sortedItems(Model.eventsForDateKey(eventIndex, key))
      out.push({
        key: key,
        name: String(uiLocale.dayName(date.getDay(), Locale.ShortFormat)).replace(/\./g, ""),
        day: date.getDate(),
        today: key === todayKey,
        weekend: date.getDay() === 0 || date.getDay() === 6,
        allDay: sections.allDay,
        timed: sections.timed
      })
    }
    return out
  }
  readonly property string gridLabel: {
    if (dayView) return formatDate(Model.dateFromKey(selectedDayKey, today), "day")
    var middle = Model.dateFromKey(Model.addDays(weekStartKey, 3), today)
    return tr("week.label", [Model.isoWeek(middle.getFullYear(), middle.getMonth(), middle.getDate())])
      + " · " + formatDate(middle, "month")
  }
  readonly property bool selectedIsToday: selectedDayKey === todayKey
  readonly property var daySections: Model.daySections(
    Model.eventsForDateKey(eventIndex, selectedDayKey), nowMs, selectedIsToday)
  readonly property var dayItems: daySections.allDay.concat(daySections.timed)
  readonly property var upcomingDays: Model.upcomingDays(eventIndex, selectedDayKey, 5, 3).map(function(day) {
    var relative = Model.relativeDayLabel(day.key, root.todayKey, root.language)
    var date = root.formatDate(Model.dateFromKey(day.key, root.today), "short")
    return { key: day.key, rows: day.rows, more: day.more, all: day.all, label: relative !== "" ? relative + " · " + date : date }
  })
  readonly property string dayHeading: {
    var relative = Model.relativeDayLabel(root.selectedDayKey, root.todayKey, root.language)
    var date = root.formatDate(Model.dateFromKey(root.selectedDayKey, root.today), "long")
    return relative !== "" ? relative + " · " + date : date
  }

  // Event IDs are unique within their calendar. The selected day picks the
  // row when a multi-day event shows up on more than one day.
  property string selectedEventKey: ""
  property bool detailsOpen: false
  readonly property var selectedItem: {
    for (var i = 0; i < root.dayItems.length; i++)
      if (Model.eventIdentity(root.dayItems[i]) === root.selectedEventKey) return root.dayItems[i]
    return null
  }
  // Settings take the whole panel, so the details step aside while it is open.
  readonly property bool inspectorOpen: !settingsOpen && (formOpen || (detailsOpen && selectedItem !== null))

  // The settings page and the details column are a large part of the panel
  // and are not what it opens on, so each is built the first time it shows,
  // and stays after that.
  onSettingsOpenChanged: {
    if (settingsOpen) settingsLoader.active = true
    else if (settingsLoader.item) settingsLoader.item.closePopover()
  }
  // The details show when the inspector is open and the form is not. Watch
  // that exact condition: the form can close while the inspector stays open.
  readonly property bool detailsShowing: inspectorOpen && !formOpen
  onDetailsShowingChanged: if (detailsShowing) detailsLoader.active = true

  // Today's first timed event not yet over, shown above today's agenda. A
  // calendar with Bar off stays in the agenda but is not counted down here.
  readonly property var nextUp: {
    if (!root.selectedIsToday) return null
    var timed = root.daySections.timed
    for (var i = 0; i < timed.length; i++) {
      var event = timed[i]
      if (event.phase === "past" || event.done || Model.isDeclined(event)) continue
      if (Model.hasCalendar(root.quietCalendars, event.calendarId)) continue
      return event
    }
    return null
  }

  // ---- Snoozing. Reminders are sent by the bar widget, which is always
  //      loaded; for a while after one fires, the panel offers to send it
  //      again in a few minutes.
  readonly property int snoozeMinutes: 5
  readonly property var recentlyFired: hostWidget && hostWidget.recentlyFired ? hostWidget.recentlyFired : ({})
  readonly property string snoozeText: tr("notify.snooze", [snoozeMinutes])
  readonly property bool selectedSnoozable: recentlyFired !== null && canSnooze(selectedItem)
  readonly property bool nextUpSnoozable: recentlyFired !== null && canSnooze(nextUp)

  function canSnooze(event) {
    return !!event && !!root.hostWidget && typeof root.hostWidget.canSnooze === "function"
      && root.hostWidget.canSnooze(event, root.nowMs)
  }

  function snooze(event) {
    if (event && root.hostWidget && typeof root.hostWidget.snooze === "function")
      root.hostWidget.snooze(event, root.snoozeMinutes)
  }

  // ---- Quick add.
  readonly property var quickParsed: QuickAddParser.parseQuickAdd(agenda.quickText, nowTick, language)
  readonly property var quickUnderstood: QuickAddParser.quickAddUnderstood(agenda.quickText, nowTick, language)
  // The rows under the field, written in the panel's locale. A read-only
  // setup hands every event to Google, so nothing opens the form there.
  readonly property var quickPreview: {
    var preview = QuickAddParser.quickAddPreview(agenda.quickText, nowTick, language, {
      day: function(key) {
        return key === root.todayKey ? root.tr("day.today") : root.formatDate(Model.dateFromKey(key, root.today), "short")
      },
      time: function(minutes) {
        var at = new Date(root.today)
        at.setHours(Math.floor(minutes / 60), minutes % 60, 0, 0)
        return root.formatTime(at.getTime())
      },
      span: function(minutes) { return Model.spanText(minutes, root.language) },
      days: function(count) { return Strings.trn(root.language, "quick.days", count) },
      ends: function(text) { return root.tr("quick.ends", [text]) },
      repeat: function(preset, key) {
        var options = Model.repeatOptions(key, root.language, false)
        for (var i = 0; i < options.length; i++)
          if (options[i].value === preset) return options[i].label
        return preset
      },
      allDay: function() { return root.tr("quick.allDay") }
    })
    if (!root.canWrite) {
      preview.opensForm = false
      if (preview.hint === "quick.hintGuest") preview.hint = ""
    }
    return preview
  }

  // ---- Feedback.
  property string toastText: ""
  property bool toastError: false

  function showToast(text, isError) {
    root.toastText = text
    root.toastError = isError === true
    toastTimer.restart()
  }

  function dismissToast() {
    toastTimer.stop()
    root.toastText = ""
  }

  // ---- Settings.
  property bool settingsOpen: false
  readonly property bool settingsPopoverOpen: root.settingsOpen && !!settingsLoader.item && settingsLoader.item.popoverOpen
  property bool setupCommandCopied: false
  // Its own flag: one "Copied" must not show on the other copy button.
  property bool writeSetupCommandCopied: false

  // Guarded so the widget renders before the bar is injected (the bar-widget
  // contract instantiates it bare).
  readonly property color contentForeground: bar ? bar.foreground : Commons.Color.foreground
  readonly property string contentFontFamily: bar ? bar.fontFamily : Style.font.family

  readonly property int agendaWidth: Style.space(330)
  // Under the calendar, past this the agenda scrolls inside the panel.
  readonly property int agendaBelowMaxHeight: Style.space(420)
  // Settings fill the panel at the width of the standard layout, the same
  // whatever the layout, so the page never changes shape.
  readonly property int settingsWidth: grid.width + Style.spacing.hairline + root.agendaWidth + root.columnPadding * 2
  readonly property int inspectorWidth: Style.space(290)
  readonly property int columnPadding: Style.space(14)
  // Each column pads its right side only toward a divider. At the panel's
  // edge the panel's own padding is the margin, and a column padding on top
  // of it left the right side twice as wide as the left.
  readonly property bool agendaBeside: !root.agendaBelow && !root.settingsOpen
  readonly property bool columnAfterMonth: root.agendaBeside || root.inspectorOpen

  // Every settings change comes through here, the clock format cycled from
  // the bar included. The list is only replaced when it differs: a new one
  // rebuilds the index, and with it the month and the agenda.
  function adoptSettings() {
    var next = Model.calendarIdList(setting("hiddenCalendars", []))
    if (!Model.sameList(root.hiddenCalendars, next)) root.hiddenCalendars = next
    var quiet = Model.calendarIdList(setting("quietCalendars", []))
    if (!Model.sameList(root.quietCalendars, quiet)) root.quietCalendars = quiet
    var colors = Model.calendarColorMap(setting("calendarColors", {}))
    if (!Model.sameColorMap(root.calendarColors, colors)) root.calendarColors = colors
  }

  // Applied locally first so the panel redraws on the click itself; the
  // shell.json write comes back through the bar as the same value. The host
  // widget builds its own entry when the label format is cycled, so it has
  // to be kept in step or it would write this key straight back out.
  function persistSettings(values) {
    var entry = { id: root.moduleName }
    for (var existing in root.settings) if (existing !== "id") entry[existing] = root.settings[existing]
    for (var key in values) {
      if (values[key] === undefined) delete entry[key]
      else entry[key] = values[key]
    }

    root.settings = entry
    if (root.hostWidget && "settings" in root.hostWidget) root.hostWidget.settings = entry
    if (root.bar && root.bar.shell && typeof root.bar.shell.updateEntryInline === "function")
      root.bar.shell.updateEntryInline(root.moduleName, entry)
  }

  function toggleCalendar(calendarId) {
    root.hiddenCalendars = Model.toggleCalendarIn(root.hiddenCalendars, calendarId)
    persistSettings({ hiddenCalendars: root.hiddenCalendars })
  }

  function toggleQuietCalendar(calendarId) {
    root.quietCalendars = Model.toggleCalendarIn(root.quietCalendars, calendarId)
    persistSettings({ quietCalendars: root.quietCalendars })
  }

  function setCalendarColor(calendarId, spec, commit) {
    var next = Model.setCalendarColor(root.calendarColors, calendarId, spec)
    if (!Model.sameColorMap(root.calendarColors, next)) root.calendarColors = next
    if (commit !== false) {
      var persisted = Model.calendarColorMap(setting("calendarColors", ({})))
      if (!Model.sameColorMap(persisted, next))
        persistSettings({ calendarColors: Object.keys(next).length > 0 ? next : undefined })
    }
  }

  function setWeekStart(day) {
    var next = Model.normalizedWeekStart(day, root.weekStart)
    if (next === root.weekStart) return
    persistSettings({ weekStartDay: Model.weekStartSettingName(next) })
  }

  function toggleWeekStart() {
    setWeekStart(Model.toggledWeekStart(root.weekStart))
  }

  function commitLife(bornText, spanText) {
    var born = Model.parseBirthYear(bornText, today.getFullYear())
    var span = Model.parseLifeExpectancy(spanText)
    if (born !== root.birthYear || span !== root.lifeExpectancy)
      persistSettings({ birthYear: born, lifeExpectancy: span })
  }

  // The expectancy stays in the config so setting a birth year again brings
  // your own number back rather than the default.
  function clearLife() {
    if (root.birthYear > 0) persistSettings({ birthYear: 0 })
  }

  // wl-copy reads the text on stdin, sent once it starts. As an argument it
  // would show to every user on the machine through ps, and a meeting link can
  // carry the meeting's passcode.
  function copyText(text) {
    textCopier.text = String(text || "")
    textCopier.stdinEnabled = true
    textCopier.running = true
  }

  function copySetupCommand() {
    copyText(root.setupCommand)
    root.setupCommandCopied = true
    copiedReset.restart()
  }

  function copyWriteSetupCommand() {
    copyText(root.writeSetupCommand)
    root.writeSetupCommandCopied = true
    copiedReset.restart()
  }

  function copyLink(url) {
    var safe = Model.safeUrl(url)
    if (!safe) return
    copyText(safe)
    root.showToast(root.tr("toast.linkCopied"))
  }

  onSettingsChanged: root.adoptSettings()
  Component.onCompleted: root.adoptSettings()

  // ---- Opening and closing.
  function open() {
    refresh()
    root.controller.show()
    // Set after showing, not before: showing hands the popout coordinator
    // over, which closes whichever panel was open, and that close clears the
    // shared flag. Deferring means the panel taking over always wins.
    Qt.callLater(function() {
      if (root.opened) setCenterHoverRevealSuppressed(true)
      agenda.showNow()
    })
  }

  function close() {
    // Put the panel away before anything else. The popup is a full-screen
    // overlay holding keyboard focus, so a throw anywhere above this line
    // leaves the desktop with no way to take a key or a click back.
    root.controller.hide()
    setCenterHoverRevealSuppressed(false)
    // Dismissing mid-edit would otherwise leave the inputs up, waiting
    // behind a closed popup for the next time it opens.
    progress.cancelEditing()
    if (root.formOpen) root.closeForm()
    if (settingsLoader.item && settingsLoader.item.closePopover) settingsLoader.item.closePopover()
  }

  function toggle() {
    if (root.opened) root.close()
    else root.open()
  }

  function switchPanel(direction) {
    if (root.bar && typeof root.bar.switchPanelFrom === "function")
      return root.bar.switchPanelFrom(root.barIdentity, direction)
    return false
  }

  // Summoning by hotkey moves no pointer, so a hover the bar was still
  // holding must not keep the center indicators revealed behind the panel.
  function setCenterHoverRevealSuppressed(value) {
    if (root.bar && typeof root.bar.setCenterHoverRevealSuppressed === "function")
      root.bar.setCenterHoverRevealSuppressed(value)
    else if (root.bar && "centerHoverRevealSuppressed" in root.bar)
      root.bar.centerHoverRevealSuppressed = value
  }

  function refresh() {
    root.today = new Date()
    root.nowTick = root.today
    root.goToToday()
  }

  function takesText(item) {
    return !!item && item !== keyFocus && "cursorPosition" in item && !item.readOnly
  }

  function focusKeys() {
    Qt.callLater(function() { keyFocus.forceActiveFocus() })
  }

  // ---- Navigation.
  function showMonthOf(key) {
    var date = Model.dateFromKey(key, root.today)
    root.viewYear = date.getFullYear()
    root.viewMonth = date.getMonth()
  }

  function goToToday() {
    root.selectDay(root.todayKey)
  }

  function moveMonth(delta) {
    var next = Model.stepMonth(viewYear, viewMonth, delta)
    root.viewYear = next.year
    root.viewMonth = next.month
  }

  function moveYear(delta) {
    moveMonth(delta * 12)
  }

  function selectDay(key) {
    root.selectedDayKey = String(key)
    root.selectedEventKey = ""
    root.detailsOpen = false
    root.showMonthOf(key)
  }

  function moveSelectedDay(delta) {
    root.selectDay(Model.addDays(root.selectedDayKey, delta))
  }

  function selectEvent(item) {
    if (!item) return
    if (root.formOpen && !root.writeBusy) root.closeForm()
    if (item.dateKey !== root.selectedDayKey) root.selectDay(item.dateKey)
    root.selectedEventKey = Model.eventIdentity(item)
    root.detailsOpen = true
  }

  // j and k: through the day's items, all-day first, wrapping at neither end.
  function stepItem(direction) {
    var items = root.dayItems
    if (items.length === 0) return
    var index = -1
    for (var i = 0; i < items.length; i++)
      if (Model.eventIdentity(items[i]) === root.selectedEventKey) index = i
    var next = index < 0 ? (direction > 0 ? 0 : items.length - 1)
      : Math.max(0, Math.min(items.length - 1, index + direction))
    root.selectedEventKey = Model.eventIdentity(items[next])
  }

  function toggleDetails() {
    if (root.selectedItem) {
      root.detailsOpen = !root.detailsOpen
    } else if (root.dayItems.length > 0) {
      root.selectedEventKey = Model.eventIdentity(root.dayItems[0])
      root.detailsOpen = true
    }
  }

  // Escape backs out one layer at a time; the panel closes last.
  function backOut() {
    if (root.choiceMessage !== "") root.answerChoice(null)
    // ConfirmDialog takes no keys, so Escape is how a pending delete is
    // dropped from the keyboard.
    else if (root.pendingDelete !== null) root.pendingDelete = null
    else if (root.formOpen) root.closeForm()
    else if (root.settingsOpen && settingsLoader.item && settingsLoader.item.closePopover()) return
    else if (root.detailsOpen && root.selectedItem) root.detailsOpen = false
    else if (root.selectedEventKey !== "") root.selectedEventKey = ""
    else if (root.settingsOpen) root.settingsOpen = false
    else root.close()
  }

  function shortcutTextOf(event) {
    return Model.shortcutText(event.text, event.nativeScanCode, !!(event.modifiers & Qt.ShiftModifier))
  }

  // The catcher matches the character a key types. A key of a layout in
  // another script is read by its position and given to the catcher's own
  // signals, so it does what the Latin character does. True when the key was
  // taken.
  function dispatchByPosition(event) {
    if (keyCatcher.blocked) return false
    if (event.modifiers & (Qt.ControlModifier | Qt.AltModifier | Qt.MetaModifier)) return false
    var t = root.shortcutTextOf(event)
    if (t === event.text) return false
    if (t === "j" || t === "k") keyCatcher.moveRequested(0, t === "j" ? 1 : -1)
    else if (t === "h" || t === "l") {
      // As the catcher does: a mirrored panel swaps the two.
      keyCatcher.moveRequested((t === "l") !== keyCatcher.LayoutMirroring.enabled ? 1 : -1, 0)
    }
    else keyCatcher.textKey(t, event.modifiers)
    return true
  }

  function handleTextKey(t) {
    if (t === "[") root.timeGridView ? root.moveSelectedDay(-root.gridStepDays) : root.moveMonth(-1)
    else if (t === "]") root.timeGridView ? root.moveSelectedDay(root.gridStepDays) : root.moveMonth(1)
    else if (t === "v" || t === "V") root.persistSettings({ calendarView: Model.nextCalendarView(root.calendarView) })
    else if (t === "{" || t === "}") {
      var delta = t === "{" ? -1 : 1
      var p = Model.partsOfKey(root.selectedDayKey)
      if (root.timeGridView) root.selectDay(Model.keyForDate(new Date(p.year + delta, p.month, p.day)))
      else root.moveYear(delta)
    }
    else if (t === "t" || t === "T") root.goToToday()
    else if (t === "w" || t === "W") root.toggleWeekStart()
    else if (t === "n" || t === "N") {
      if (root.layout.showQuickAdd) agenda.focusQuickAdd()
      else root.newEvent()
    }
    else if (t === "e" || t === "E") root.activateItem(root.selectedItem)
    else if (t === "m" || t === "M") root.joinMeeting()
    else if (t === "o" || t === "O") root.openEvent(root.selectedItem)
  }

  // ---- Acting on events.

  // Qt.openUrlExternally rather than the shell helper on purpose. That helper
  // runs `bash -lc`, and a meeting link is supplied by whoever sent the
  // invitation, so putting it through a shell would be a command injection.
  // Model.safeUrl also refuses anything that is not plain https.
  function openExternally(url) {
    var safe = Model.safeUrl(url)
    if (!safe) return
    Qt.openUrlExternally(safe)
    root.close()
  }

  function joinItem(item) {
    root.openExternally(Model.meetingJoinUrlFor(item))
  }

  // The selected event's meeting, else the next one today with a link.
  function joinMeeting() {
    if (Model.meetingUrlFor(root.selectedItem)) return root.joinItem(root.selectedItem)
    var today = Model.daySections(Model.eventsForDateKey(root.eventIndex, root.todayKey), root.nowMs, true)
    for (var i = 0; i < today.timed.length; i++) {
      var item = today.timed[i]
      if (item.phase !== "past" && !Model.isDeclined(item) && Model.meetingUrlFor(item)) return root.joinItem(item)
    }
    root.showToast(root.tr("toast.noMeeting"))
  }

  function openEvent(item) {
    root.openExternally(Model.eventUrlFor(item))
  }

  // Tasks synced from Todoist are edited in Todoist: an edit made here would
  // be undone by the next sync.
  function isEditable(item) {
    return !!item && Model.isWritable(item, root.writableCalendars)
      && !/todoist/i.test(String(item.calendarName || ""))
  }

  // "e": edit what can be edited, open the rest in Google.
  function activateItem(item) {
    if (!item) return
    if (root.isEditable(item)) root.editEvent(item)
    else root.openEvent(item)
  }

  function submitQuickAdd(moreOptions) {
    var parsed = root.quickParsed
    if (moreOptions && root.canWrite) {
      if (parsed) root.openForm(QuickAddParser.quickAddForm(parsed, root.writableCalendars[0].id))
      else root.newEvent()
      agenda.clearQuickAdd()
      return
    }
    if (!parsed) {
      if (agenda.quickText.trim() !== "") root.showToast(root.tr("quick.needsTitle"))
      return
    }
    if (!root.canWrite && root.caldavSource) {
      // The text stays in the field for when writing is on.
      root.showToast(root.tr("toast.writeOff"))
      return
    }
    if (!root.canWrite) {
      Qt.openUrlExternally(Model.safeUrl(QuickAddParser.googleTemplateUrl(parsed)))
      root.showToast(root.tr("toast.openedInGoogle"))
      agenda.clearQuickAdd()
      return
    }
    // Guests get the form first: a mistyped address shows there, and
    // saving asks whether to email the invitations.
    if (parsed.guests.length > 0) {
      root.openForm(QuickAddParser.quickAddForm(parsed, root.writableCalendars[0].id))
      agenda.clearQuickAdd()
      return
    }
    if (root.writeBusy) return
    root.pendingToast = root.tr("toast.created", [parsed.title])
    root.runEvent({
      action: "create",
      scope: "this",
      sendUpdates: "none",
      event: QuickAddParser.quickAddForm(parsed, root.writableCalendars[0].id)
    }, "save")
    agenda.clearQuickAdd()
    root.selectDay(parsed.dateKey)
    root.focusKeys()
  }

  // ---- The write path.
  function openForm(form) {
    if (!root.canWrite || !form) return
    root.settingsOpen = false
    root.writeError = ""
    root.formInitial = form
    root.formOpen = true
  }

  function newEvent() {
    if (!root.canWrite) return
    root.openForm(Model.newEventForm(
      root.selectedDayKey,
      Model.defaultFormTimes(root.selectedDayKey, root.nowTick),
      root.writableCalendars[0].id))
  }

  function closeForm() {
    root.formOpen = false
    root.formInitial = null
    root.writeError = ""
    root.focusKeys()
  }

  // Edit and delete both read the whole event first: the file carries no
  // guests or repeat rule, and a delete needs to know about both.
  function editEvent(row) {
    root.runEvent({ action: "get", calendarId: row.calendarId, eventId: row.id }, "edit")
  }

  function deleteEvent(row) {
    root.runEvent({ action: "get", calendarId: row.calendarId, eventId: row.id }, "delete")
  }

  // One question with two answers; callback("first" or "second").
  function ask(message, firstText, secondText, callback) {
    root.choiceMessage = message
    root.choiceFirst = firstText
    root.choiceSecond = secondText
    root.choiceCallback = callback
  }

  function answerChoice(answer) {
    var callback = root.choiceCallback
    root.choiceMessage = ""
    root.choiceCallback = null
    if (callback && answer) callback(answer)
  }

  function saveForm(form) {
    var initial = root.formInitial || {}
    var choice = { scope: "this", sendUpdates: "none" }
    var series = String(form.recurringEventId || "") !== ""
    // A new repeat can only be a series edit, so it is not a question.
    if (series && form.repeat !== initial.repeat) choice.scope = "all"
    var askScope = series && form.repeat === initial.repeat
    var creating = String(form.eventId || "") === ""

    function run() {
      root.pendingToast = creating
        ? root.tr("toast.created", [form.title || root.tr("common.noTitle")])
        : root.tr("toast.saved")
      root.runEvent({
        action: creating ? "create" : "update",
        scope: choice.scope,
        sendUpdates: choice.sendUpdates,
        event: form
      }, "save")
    }

    function askInvitations() {
      if (Model.otherGuests(form).length === 0) return run()
      root.ask(root.tr("ask.sendInvites"), root.tr("ask.send"), root.tr("ask.dontSend"),
        function(answer) { choice.sendUpdates = answer === "first" ? "all" : "none"; run() })
    }

    if (askScope)
      root.ask(root.tr("ask.editRecurring"), root.tr("ask.thisEvent"), root.tr("ask.allEvents"),
        function(answer) { choice.scope = answer === "first" ? "this" : "all"; askInvitations() })
    else
      askInvitations()
  }

  function startDelete(form) {
    var choice = { scope: "this", sendUpdates: "none" }
    var series = String(form.recurringEventId || "") !== ""
    var guests = Model.otherGuests(form).length > 0

    function run() {
      root.pendingToast = root.tr("toast.deleted", [form.title || root.tr("common.noTitle")])
      root.runEvent({
        action: "delete",
        calendarId: form.calendarId,
        eventId: form.eventId,
        recurringEventId: form.recurringEventId || "",
        scope: choice.scope,
        sendUpdates: choice.sendUpdates
      }, "remove")
    }

    function askCancellations() {
      if (!guests) return run()
      root.ask(root.tr("ask.sendCancellations"), root.tr("ask.send"), root.tr("ask.dontSend"),
        function(answer) { choice.sendUpdates = answer === "first" ? "all" : "none"; run() })
    }

    if (series)
      root.ask(root.tr("ask.deleteRecurring"), root.tr("ask.thisEvent"), root.tr("ask.allEvents"),
        function(answer) { choice.scope = answer === "first" ? "this" : "all"; askCancellations() })
    else if (guests)
      askCancellations()
    else
      // No question to ask, so the plain confirm, with its title.
      root.pendingDelete = { form: form, run: run }
  }

  function runEvent(request, purpose) {
    if (root.writeBusy) return
    root.writeBusy = true
    root.writeError = ""
    root.pendingPurpose = purpose
    // On stdin, sent once the command starts: an argument would show the
    // event, its description and its guests to every user on the machine
    // through ps. And no shell: the title is typed by the user and can hold
    // anything.
    writeProcess.request = JSON.stringify(request)
    writeProcess.stdinEnabled = true
    writeProcess.command = [root.eventCommand]
    writeProcess.running = true
    writeTimeout.restart()
  }

  function failWrite(message) {
    root.writeError = message
    root.pendingToast = ""
    // With the form open the error shows in it; otherwise nothing would.
    if (!root.formOpen) root.showToast(root.tr("toast.error", [message]), true)
  }

  function onWriteReply(text) {
    // Called by the stream and, as a fallback, by the exit. Only the first
    // one counts.
    if (!root.writeBusy) return
    writeTimeout.stop()
    root.writeBusy = false
    root.pendingDelete = null
    var purpose = root.pendingPurpose
    root.pendingPurpose = ""
    var reply = Model.parseWriteReply(text, root.language)
    if (!reply.ok) {
      root.failWrite(reply.error)
      return
    }
    if (purpose === "edit") {
      root.openForm(reply.event)
      return
    }
    if (purpose === "delete") {
      root.startDelete(reply.event)
      return
    }
    // A write: the command rewrote the events file, and the file watch shows
    // the change.
    if (root.pendingToast !== "") root.showToast(root.pendingToast)
    root.pendingToast = ""
    if (root.formOpen) root.closeForm()
  }

  // Closing stdin right after the text is the end of input wl-copy reads up to.
  Process {
    id: textCopier
    property string text: ""
    command: ["wl-copy"]
    onStarted: {
      write(textCopier.text)
      textCopier.stdinEnabled = false
    }
  }

  Timer {
    id: copiedReset
    interval: 2000
    onTriggered: {
      root.setupCommandCopied = false
      root.writeSetupCommandCopied = false
    }
  }

  // Do not watch colors.toml directly: omarchy-theme-set replaces the theme
  // directory via rm -rf + mv. Reload via Commons.Color signals instead.
  FileView {
    id: themeColorsFile
    path: Commons.Color.currentThemePath + "/colors.toml"
    watchChanges: false
    printErrors: false
    onLoaded: root.themeColorsRaw = text()
    onLoadFailed: root.themeColorsRaw = ""
  }

  Timer {
    id: themeReload
    interval: 0
    repeat: false
    onTriggered: themeColorsFile.reload()
  }

  Connections {
    target: Commons.Color
    function onShellValuesChanged() { themeReload.restart() }
    function onAccentChanged() { themeReload.restart() }
    function onForegroundChanged() { themeReload.restart() }
    function onBackgroundChanged() { themeReload.restart() }
  }

  Timer {
    id: toastTimer
    interval: 5000
    onTriggered: root.toastText = ""
  }

  Process {
    id: writeProcess
    property string request: ""
    // Closing stdin right after the request is the end of input the
    // command reads up to.
    onStarted: {
      write(writeProcess.request)
      writeProcess.stdinEnabled = false
    }
    stdout: StdioCollector {
      id: writeOutput
      waitForEnd: true
      onStreamFinished: root.onWriteReply(text)
    }
    // If the stream never reports (the command could not start), the exit
    // still ends the wait, so the panel never stays on "Saving…". The grace
    // lets a normal reply's stream finish first, so its text is the one read.
    onExited: writeExitGrace.restart()
  }

  Timer {
    id: writeExitGrace
    interval: 500
    onTriggered: root.onWriteReply(writeOutput.text)
  }

  // A command that hangs (a keyring prompt, a dead network) must not freeze
  // writing until a shell restart. A series edit syncs inline, about 10 s,
  // so a minute is far past any normal reply.
  Timer {
    id: writeTimeout
    interval: 60000
    onTriggered: {
      if (!root.writeBusy) return
      writeProcess.running = false
      root.writeBusy = false
      root.pendingPurpose = ""
      root.pendingDelete = null
      root.failWrite(root.tr("error.timeout"))
    }
  }

  // Only while the panel shows: open() sets the time itself, so a closed
  // panel has no minute to keep, and does not redraw its day every minute.
  SystemClock {
    id: clock
    enabled: root.opened
    precision: SystemClock.Minutes
    onDateChanged: {
      root.nowTick = clock.date
      if (Model.keyForDate(clock.date) === String(root.todayKey)) return
      // Past midnight: follow the new day only if the old one was in view.
      var followToday = root.selectedDayKey === root.todayKey
      root.today = clock.date
      if (followToday) root.goToToday()
    }
  }

  KeyboardPanel {
    id: panel
    anchorItem: root.anchorItem
    owner: root.barIdentity
    bar: root.bar
    open: root.opened
    centerOnBar: true
    focusTarget: keyFocus
    contentWidth: panel.fittedContentWidth(columns.width + panel.padding * 2
      + Border.left(panel.borderSpec) + Border.right(panel.borderSpec))
    // The calendar column sets the height: the agenda and the details
    // scroll beside it, so moving between days never makes the popup jump
    // and a quiet day leaves no empty space. Under the calendar, the agenda
    // is part of that column, so the panel fits the day.
    contentHeight: panel.fittedContentHeight(leftContent.implicitHeight)

    PanelKeyCatcher {
      id: keyCatcher
      anchors.fill: parent
      // Off while anything that takes text has focus, so an "n" typed in a
      // title stays an "n". Escape and Enter there belong to the field. A
      // read-only text (the description, focused to copy from) takes none.
      blocked: root.takesText(Window.activeFocusItem)
      onMoveRequested: function(dx, dy) {
        if (!root.formOpen && !root.settingsPopoverOpen) root.moveSelectedDay(dx + dy * 7)
      }
      onActivateRequested: if (!root.formOpen && !root.settingsPopoverOpen) root.toggleDetails()
      onCloseRequested: root.backOut()
      onTabRequested: function(direction) { if (!root.settingsPopoverOpen) root.switchPanel(direction) }
      onTextKey: function(t) { if (!root.formOpen && !root.settingsPopoverOpen) root.handleTextKey(t) }

      // The focus target. It sees keys before the catcher, which reads j and
      // k as arrows; here they step through the day's items instead.
      Item {
        id: keyFocus
        focus: true
        Keys.onPressed: function(event) {
          if (keyCatcher.blocked || root.formOpen || root.settingsPopoverOpen) return
          if (event.modifiers & (Qt.ControlModifier | Qt.AltModifier | Qt.MetaModifier)) return
          var t = root.shortcutTextOf(event)
          if (t === "j" || t === "k") root.stepItem(t === "j" ? 1 : -1)
          else if (!root.dispatchByPosition(event)) return
          event.accepted = true
        }
      }

      // Wider than the screen allows, the columns scroll sideways rather
      // than lose the inspector off the edge.
      Flickable {
        id: columnsScroll
        anchors.fill: parent
        contentWidth: columns.width
        contentHeight: height
        // Clip only while scrolling. At a fractional scale (1.25) the clip
        // edge rounds onto the next device pixel and eats the top border
        // of whatever sits flush against it: quick add, the settings back
        // button. Content that fits needs no clip.
        clip: interactive
        boundsBehavior: Flickable.StopAtBounds
        interactive: contentWidth > width
        // Keys of whatever holds the focus in the content (a description
        // clicked to copy from) pass here on their way to the catcher.
        Keys.onPressed: function(event) {
          if (root.dispatchByPosition(event)) event.accepted = true
        }

        Row {
          id: columns
          height: columnsScroll.height

          // ---- Left: the month.
          Flickable {
            id: leftScroll
            width: leftContent.width + (root.columnAfterMonth ? root.columnPadding : 0)
            height: parent.height
            contentWidth: width
            contentHeight: leftContent.implicitHeight
            clip: interactive
            boundsBehavior: Flickable.StopAtBounds
            interactive: contentHeight > height

            Column {
              id: leftContent
              width: root.settingsOpen ? root.settingsWidth : root.timeGridView ? weekGrid.width : grid.width
              spacing: Style.space(14)

              // Settings bring their own header, with the way back.
              HeroHeader {
                id: hero
                visible: !root.settingsOpen
                width: parent.width
                foreground: root.contentForeground
                fontFamily: root.contentFontFamily
                language: root.language
                dateText: root.formatDate(root.today, "hero")
                sublineText: root.tr("hero.subline", [
                  root.uiLocale.dayName(root.today.getDay(), Locale.LongFormat),
                  root.formatTime(root.nowMs),
                  Model.isoWeek(root.today.getFullYear(), root.today.getMonth(), root.today.getDate())
                ])
                settingsOpen: root.settingsOpen
                showShortcuts: root.layout.showShortcutLegend
                canGoHome: root.selectedDayKey !== root.todayKey
                  || root.viewYear !== root.today.getFullYear() || root.viewMonth !== root.today.getMonth()
                onHomeRequested: root.goToToday()
                onSettingsToggled: root.settingsOpen = !root.settingsOpen
              }

              ProgressRails {
                id: progress
                width: parent.width
                visible: !root.settingsOpen && (root.showYearProgress || progress.editing)
                foreground: root.contentForeground
                fontFamily: root.contentFontFamily
                language: root.language
                showYear: root.showYearProgress
                year: root.today.getFullYear()
                yearDone: root.yearDone
                yearDonePercent: root.yearDonePercent
                birthYear: root.birthYear
                lifeExpectancy: root.lifeExpectancy
                lifeDone: root.lifeDone
                lifeDonePercent: root.lifeDonePercent
                onLifeCommitted: function(born, span) { root.commitLife(born, span) }
                onLifeCleared: root.clearLife()
                onEditingFinished: root.focusKeys()
              }

              ChoiceGroup {
                visible: !root.settingsOpen && root.layout.showViewSwitch
                foreground: root.contentForeground
                fontFamily: root.contentFontFamily
                options: Model.CALENDAR_VIEWS.map(function(view) { return { value: view, label: root.tr("view." + view) } })
                value: root.calendarView
                onChosen: function(value) { root.persistSettings({ calendarView: value }) }
              }

              WeekGrid {
                id: weekGrid
                visible: !root.settingsOpen && root.timeGridView
                foreground: root.contentForeground
                fontFamily: root.contentFontFamily
                language: root.language
                days: root.gridDays
                selectedDayKey: root.selectedDayKey
                selectedEventKey: root.selectedEventKey
                identityOf: function(item) { return Model.eventIdentity(item) }
                nowMs: root.nowMs
                timeFormat: root.eventTimeFormat
                rangeLabel: root.gridLabel
                hiddenAllDayPreview: function(key, shown) { return root.hiddenAllDayPreview(key, shown) }
                onDaySelected: function(key) { root.selectDay(key) }
                onEventSelected: function(item) { root.selectEvent(item) }
                onStepped: function(delta) { root.moveSelectedDay(delta * root.gridStepDays) }
              }

              MonthGrid {
                id: grid
                visible: !root.settingsOpen && !root.timeGridView
                foreground: root.contentForeground
                fontFamily: root.contentFontFamily
                language: root.language
                showLunarDates: root.showLunarDates
                weeks: root.weeks
                weekdayLabels: root.weekdayLabels
                selectedDayKey: root.selectedDayKey
                monthLabel: root.formatDate(root.viewDate, "month")
                weekStartTooltip: root.tr(Model.toggledWeekStart(root.weekStart) === 1 ? "week.startMonday" : "week.startSunday")
                dayPreview: function(key) { return root.dayPreview(key) }
                onDaySelected: function(key) { root.selectDay(key) }
                onWeekStartToggled: root.toggleWeekStart()
                onMonthStepped: function(delta) { root.moveMonth(delta) }
              }

              // Where the agenda goes when it sits under the month. The one
              // agenda moves here, see its parent below.
              Item {
                id: agendaBelowSlot
                visible: root.agendaBelow && !root.settingsOpen
                width: parent.width
                height: visible ? Math.min(agenda.naturalHeight, root.agendaBelowMaxHeight) : 0
              }

              // Everything settings changes is owned by this panel and
              // persisted here, so the view stays read-and-emit. Built the
              // first time settings open: see onSettingsOpenChanged.
              Loader {
                id: settingsLoader
                active: false
                visible: root.settingsOpen
                width: parent.width

                sourceComponent: SettingsView {
                  foreground: root.contentForeground
                  fontFamily: root.contentFontFamily
                  language: root.language
                  languageSetting: String(root.setting("language", "auto"))
                  calendars: Model.calendarsWithColors(root.rawEventDoc, root.calendarColors, root.themePalette)
                  themePalette: root.themePalette
                  hiddenCalendars: root.hiddenCalendars
                  quietCalendars: root.quietCalendars
                  calendarCounts: Model.calendarEventCounts(root.rawEventDoc)
                  layout: root.layout
                  showWorkingLocation: root.showWorkingLocation
                  hideDeclined: root.hideDeclined
                  weekStartsMonday: root.weekStart === 1
                  showLunarDates: root.showLunarDates
                  lunarCalendar: root.lunarCalendar
                  announceLeadMinutes: root.setting("announceLeadMinutes", 15)
                  announceTitleLimit: Model.announceTitleLimit(root.setting("announceTitleLimit", 28))
                  clickActions: Model.clickActions(root.setting("leftClick", "panel"), root.setting("middleClick", "join"), root.setting("rightClick", "format"))
                  duringEvent: String(root.setting("duringEvent", "untilEnd"))
                  nextDuringEvent: String(root.setting("nextDuringEvent", "announce"))
                  liveProgress: String(root.setting("liveProgress", "left"))
                  reminders: root.setting("reminders", true) !== false
                  reminderDetails: root.setting("reminderDetails", false) === true
                  barVertical: root.barVertical
                  clockFormats: root.configuredClockFormats
                  clockFormat: String(root.setting(root.barVertical ? "verticalFormat" : "format", Model.defaultClockFormat(root.barVertical, root.configuredClockFormats)))
                  clockAltFormat: String(root.setting(root.barVertical ? "verticalFormatAlt" : "formatAlt", Model.defaultAltClockFormat(root.barVertical)))
                  now: root.nowTick
                  customFormat: String(root.setting(root.barVertical ? "customVerticalFormat" : "customFormat", ""))
                  syncState: root.syncState
                  setupCommand: root.setupCommand
                  setupCommandCopied: root.setupCommandCopied
                  canWrite: root.canWrite
                  writeSetupCopied: root.writeSetupCommandCopied
                  eventCount: root.eventDoc && root.eventDoc.events ? root.eventDoc.events.length : 0
                  sourceLabel: root.eventDoc ? String(root.eventDoc.source || "") : ""
                  syncedAt: root.eventDoc && root.eventDoc.syncedAt
                    ? root.uiLocale.toString(new Date(root.eventDoc.syncedAt), "d MMM HH:mm")
                    : ""
                  failedAccounts: (root.eventDoc && root.eventDoc.failedAccounts) || []
                  onSetupCommandCopyRequested: root.copySetupCommand()
                  onWriteSetupCopyRequested: root.copyWriteSetupCommand()
                  onCloseRequested: root.settingsOpen = false
                  onPicked: function(values) { root.persistSettings(values) }
                  onEditingFinished: root.focusKeys()
                  onCalendarToggled: function(calendarId) { root.toggleCalendar(calendarId) }
                  onQuietToggled: function(calendarId) { root.toggleQuietCalendar(calendarId) }
                  onCalendarColorPicked: function(calendarId, spec, commit) { root.setCalendarColor(calendarId, spec, commit) }
                  onCalendarColorReset: function(calendarId) { root.setCalendarColor(calendarId, "", true) }
                  onWorkingLocationToggled: root.persistSettings({ showWorkingLocation: !root.showWorkingLocation })
                  onHideDeclinedToggled: root.persistSettings({ hideDeclined: !root.hideDeclined })
                  onWeekStartToggled: root.toggleWeekStart()
                  onLanguagePicked: function(value) { root.persistSettings({ language: value }) }
                }
              }
            }
          }

          Rectangle {
            visible: root.agendaBeside
            width: Style.spacing.hairline
            height: parent.height
            color: Util.alpha(root.contentForeground, 0.1)
          }

          // ---- Middle: the agenda, unless it sits under the month.
          Item {
            id: agendaBesideSlot
            visible: root.agendaBeside
            width: root.agendaWidth + root.columnPadding * (root.inspectorOpen ? 2 : 1)
            height: parent.height

            AgendaColumn {
              id: agenda
              // One agenda, moved between its two places, so a half-typed
              // quick add survives a change of layout.
              parent: root.agendaBelow ? agendaBelowSlot : agendaBesideSlot
              anchors.fill: parent
              anchors.leftMargin: root.agendaBelow ? 0 : root.columnPadding
              anchors.rightMargin: root.agendaBelow || !root.inspectorOpen ? 0 : root.columnPadding
              foreground: root.contentForeground
              fontFamily: root.contentFontFamily
              language: root.language
              timeFormat: root.eventTimeFormat
              nowMs: root.nowMs
              todayKey: root.todayKey
              isToday: root.selectedIsToday
              canWrite: root.canWrite
              busy: root.writeBusy && !root.formOpen
              showQuickAdd: root.layout.showQuickAdd
              showNextUp: root.layout.showNextUp
              showNowProgress: root.layout.showNowProgress
              showUpcomingDays: root.layout.showUpcomingDays
              dayHeading: root.dayHeading
              lunarDateText: root.showLunarDates ? Model.lunarDateText(root.selectedDayKey, root.language, root.lunarCalendar) : ""
              daySummary: Model.daySummary(root.daySections, root.language)
              sections: root.daySections
              upcoming: root.upcomingDays
              nextUp: root.nextUp
              selectedKey: root.selectedEventKey
              selectedSnoozable: root.selectedSnoozable
              nextUpSnoozable: root.nextUpSnoozable
              snoozeText: root.snoozeText
              syncState: root.syncState
              setupCommand: root.setupCommand
              setupCommandCopied: root.setupCommandCopied
              quickPreview: root.quickPreview
              quickCalendarName: root.canWrite ? root.writableCalendars[0].name : ""
              quickUnderstood: root.quickUnderstood
              toastText: root.toastText
              toastError: root.toastError
              onItemSelected: function(item) { root.selectEvent(item) }
              onJoinRequested: function(item) { root.joinItem(item) }
              onSnoozeRequested: function(item) { root.snooze(item) }
              onDaySelected: function(key) { root.selectDay(key) }
              onQuickSubmitted: function(moreOptions) { root.submitQuickAdd(moreOptions) }
              onQuickEscaped: root.focusKeys()
              onNewEventRequested: root.newEvent()
              onSetupCopyRequested: root.copySetupCommand()
              onToastDismissed: root.dismissToast()
            }
          }

          Rectangle {
            visible: root.inspectorOpen
            width: Style.spacing.hairline
            height: parent.height
            color: Util.alpha(root.contentForeground, 0.1)
          }

          // ---- Right: the inspector. While the form is open, its title and
          //      actions stay pinned on top and only the fields scroll.
          Item {
            visible: root.inspectorOpen
            // Room on the right for the scroll thumb, off the buttons.
            width: visible ? root.inspectorWidth + root.columnPadding + Style.space(10) : 0
            height: parent.height

            FormHeader {
              id: formHeader
              visible: root.formOpen && formLoader.item !== null
              x: root.columnPadding
              width: root.inspectorWidth
              foreground: root.contentForeground
              fontFamily: root.contentFontFamily
              language: root.language
              isEditing: formLoader.item ? formLoader.item.isEditing : false
              busy: root.writeBusy
              errorText: root.writeError
              onSaveRequested: if (formLoader.item) formLoader.item.submit()
              onCancelRequested: root.closeForm()
            }

            Flickable {
              id: inspector
              anchors.left: parent.left
              anchors.right: parent.right
              anchors.top: formHeader.visible ? formHeader.bottom : parent.top
              anchors.topMargin: formHeader.visible ? Style.space(12) : 0
              anchors.bottom: parent.bottom
              contentWidth: width
              // The hairline above the content keeps the details' close
              // button and the form's first field off the clip edge, which
              // at a fractional scale rounds onto their top border. This one
              // scrolls, so it cannot simply stop clipping like the columns.
              contentHeight: inspectorContent.implicitHeight + Style.spacing.hairline
              clip: true
              boundsBehavior: Flickable.StopAtBounds
              interactive: contentHeight > height

              // A direct child of the Flickable, not of its content, so it
              // stays put while the details scroll.
              ScrollHint {
                parent: inspector
                anchors.fill: parent
                z: 1
                flickable: inspector
                foreground: root.contentForeground
              }

              Column {
                id: inspectorContent
                x: root.columnPadding
                y: Style.spacing.hairline
                width: root.inspectorWidth

                // Built the first time an event's details show: see
                // onDetailsShowingChanged.
                Loader {
                  id: detailsLoader
                  active: false
                  visible: !root.formOpen && root.selectedItem !== null
                  width: parent.width

                  sourceComponent: EventDetails {
                    item: root.selectedItem || ({})
                    whenText: root.whenText(root.selectedItem)
                    nowMs: root.nowMs
                    editable: root.isEditable(root.selectedItem)
                    deletable: root.isEditable(root.selectedItem)
                    busy: root.writeBusy
                    snoozable: root.selectedSnoozable
                    snoozeText: root.snoozeText
                    foreground: root.contentForeground
                    fontFamily: root.contentFontFamily
                    language: root.language
                    onCloseRequested: root.detailsOpen = false
                    onEditRequested: root.editEvent(root.selectedItem)
                    onDeleteRequested: root.deleteEvent(root.selectedItem)
                    onJoinRequested: root.joinItem(root.selectedItem)
                    onSnoozeRequested: root.snooze(root.selectedItem)
                    onLinkOpened: function(url) { root.openExternally(url) }
                    onLinkCopied: function(url) { root.copyLink(url) }
                  }
                }

                // A Loader, so every open gets a fresh form: the shell's menus
                // drop their bindings once used, and nothing may carry over
                // from the last event.
                Loader {
                  id: formLoader
                  active: root.formOpen && root.formInitial !== null
                  visible: active
                  width: parent.width

                  sourceComponent: EventForm {
                    width: inspectorContent.width
                    foreground: root.contentForeground
                    fontFamily: root.contentFontFamily
                    language: root.language
                    timeFormat: root.eventTimeFormat
                    weekStart: root.weekStart
                    calendars: root.writableCalendars
                    guestSuggestions: (root.eventDoc && root.eventDoc.guestSuggestions) || []
                    initialForm: root.formInitial
                    busy: root.writeBusy
                    onSubmitted: function(form) { root.saveForm(form) }
                    onCanceled: root.closeForm()
                  }
                }
              }
            }
          }
        }
      }
    }

    // Inside KeyboardPanel, so it gets the popup's real size. Under the root
    // item it rendered at 0x0 and stayed invisible (found in #9).
    ConfirmDialog {
      anchors.fill: parent
      opened: root.pendingDelete !== null
      message: root.pendingDelete
        ? root.tr("confirm.deleteMessage", [root.pendingDelete.form.title || root.tr("common.noTitle")])
        : ""
      confirmText: root.tr("confirm.delete")
      cancelText: root.tr("common.cancel")
      fontFamily: root.contentFontFamily
      onConfirmed: root.pendingDelete.run()
      onCanceled: root.pendingDelete = null
    }

    // "Send invitation emails?", "This event or all events?": see ask().
    ChoiceDialog {
      anchors.fill: parent
      opened: root.choiceMessage !== ""
      message: root.choiceMessage
      firstText: root.choiceFirst
      secondText: root.choiceSecond
      fontFamily: root.contentFontFamily
      language: root.language
      onFirst: root.answerChoice("first")
      onSecond: root.answerChoice("second")
      onCanceled: root.answerChoice(null)
    }
  }

  // "Tuesday, October 6 · 13:00–13:45 (45 min)". All-day ends are
  // exclusive, so a three-day event ends the day before its end date.
  function whenText(item) {
    if (!item) return ""
    var range = Model.timeRange(item)
    if (isNaN(range.start)) return ""
    var start = new Date(range.start)
    if (item.allDay) {
      var last = new Date(Math.max(range.start, range.end - 86400000))
      var label = root.formatDate(start, "long")
      if (Model.keyForDate(last) !== Model.keyForDate(start)) label += " – " + root.formatDate(last, "long")
      return label + " · " + root.tr("insp.allDay")
    }
    var end = new Date(range.end)
    var minutes = Math.round((range.end - range.start) / 60000)
    if (Model.keyForDate(end) !== Model.keyForDate(start))
      return root.formatDate(start, "long") + " " + root.formatTime(range.start)
        + " – " + root.formatDate(end, "long") + " " + root.formatTime(range.end)
    return root.formatDate(start, "long") + " · " + root.formatTime(range.start) + "–" + root.formatTime(range.end)
      + " (" + Model.spanText(minutes, root.language) + ")"
  }
}
