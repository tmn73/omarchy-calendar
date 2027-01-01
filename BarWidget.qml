import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "Model.js" as Model
import "Strings.js" as Strings

// The bar clock, the host for the calendar panel, and the source of event
// reminders. The clock is never traded away: an upcoming event is announced
// next to it, quietly inside the lead time, in the accent colour with a Join
// chip in the last 10 minutes, and in the urgent colour for the first 2
// minutes after it starts.
//
// By default left click toggles the panel, middle click joins the current
// or next meeting, right click walks the common label formats. The Bar
// settings can give each button any of the three.
BarWidget {
  id: root
  moduleName: "tmn73.calendar"

  property date displayDate: clock.date
  // Event state and countdowns use whole minutes, so a seconds format does not
  // compute them again on each tick.
  readonly property real nowMs: Math.floor(displayDate.getTime() / 60000) * 60000

  readonly property string language: Strings.resolveLanguage(setting("language", "auto"), Qt.locale().name)

  readonly property var configuredFormats: Model.configuredClockFormats(setting(vertical ? "verticalFormats" : "formats", []))
  readonly property string configuredFormat: setting(vertical ? "verticalFormat" : "format", Model.defaultClockFormat(vertical, configuredFormats))
  // A seconds format needs a tick every second; minute formats keep the cheap update.
  readonly property bool showsSeconds: Model.clockNeedsSeconds(configuredFormat)
  readonly property string configuredAltFormat: setting(vertical ? "verticalFormatAlt" : "formatAlt", Model.defaultAltClockFormat(vertical))
  // The user's own format, from Settings › Bar, one per orientation.
  readonly property string customFormat: setting(vertical ? "customVerticalFormat" : "customFormat", "")
  readonly property var formatRing: Model.clockFormatRing(configuredFormat, configuredAltFormat, Model.clockFormats(vertical), customFormat, configuredFormats)

  // ---- Events. Read here, for the label, the reminders and the panel. The
  //      panel is only built when it is first opened, and shows the document
  //      this widget holds rather than reading the file a second time.
  property var syncedEventDoc: null
  property var localEvents: []
  readonly property var eventDoc: Model.withLocalEvents(syncedEventDoc, localEvents)
  // The file was written by a newer sync than this widget reads.
  property bool eventVersionMismatch: false
  readonly property var allEvents: eventDoc ? eventDoc.events : []
  readonly property var hiddenCalendars: {
    var stored = setting("hiddenCalendars", [])
    return Array.isArray(stored) ? stored : []
  }
  readonly property var quietCalendars: {
    var stored = setting("quietCalendars", [])
    return Array.isArray(stored) ? stored : []
  }
  // Everything the bar acts on: the label, the reminders and the join click.
  // A quiet calendar stays in the panel, which reads the document itself.
  readonly property var announcedEvents: Model.announcedEvents(allEvents, hiddenCalendars, quietCalendars, {
    hideWorkingLocation: true,
    hideDeclined: true
  })

  readonly property var barState: Model.barState(announcedEvents, nowMs, setting("announceLeadMinutes", 15), {
    liveUntilEnd: setting("duringEvent", "untilEnd") !== "firstMinutes",
    keepCurrent: setting("nextDuringEvent", "announce") === "keep"
  })
  readonly property bool announcing: !vertical && barState.phase !== "idle"
  // The bar has only so much room beside the clock: a title past this many
  // characters ends in an ellipsis.
  readonly property int announceTitleLimit: Model.announceTitleLimit(setting("announceTitleLimit", 28))
  // What each mouse button does on the clock: panel, join or format.
  readonly property var clickActions: Model.clickActions(setting("leftClick", "panel"), setting("middleClick", "join"), setting("rightClick", "format"))
  readonly property bool urgent: barState.phase === "live"
  readonly property bool emphasized: barState.phase === "imminent" || urgent
  readonly property string barMeetingUrl: emphasized ? Model.meetingUrlFor(barState.event) : ""
  readonly property color phaseColor: urgent ? (bar ? bar.urgent : Commons.Color.urgent) : Commons.Color.accent
  // "off" | "line" | "left" | "ends": a line under "Now" that fills as the
  // event goes, optionally with the time left or the end time after it.
  // It moves with nowMs, so once a minute like the countdowns.
  readonly property string liveProgress: String(setting("liveProgress", "left"))
  readonly property bool progressShown: announcing && urgent && liveProgress !== "off"
  readonly property var progress: progressShown ? Model.eventProgress(barState.event, nowMs) : null
  readonly property string progressSuffix: {
    if (!progress) return ""
    if (liveProgress === "left")
      return " · " + Strings.trn(language, "bar.left", Model.spanCount(progress.leftMinutes), [Model.spanText(progress.leftMinutes, language)])
    if (liveProgress === "ends")
      return " · " + Strings.tr(language, "bar.ends", [Qt.formatDateTime(new Date(progress.endMs), String(setting("eventTimeFormat", "HH:mm") || "HH:mm"))])
    return ""
  }

  readonly property string clockText: formatted(displayDate)
  readonly property var verticalLines: clockText.split("\n")

  function applyEvents(raw) {
    var read = Model.parseEventsDocument(raw)
    root.syncedEventDoc = read.doc
    root.eventVersionMismatch = read.mismatch
  }

  function applyLocalEvents(raw) {
    var read = Model.readLocalEvents(raw)
    root.localEvents = read.events
    if (read.problem) console.warn("tmn73.calendar: " + localEventsFile.path + ": " + read.problem)
  }

  function refresh() {
    displayDate = new Date()
    eventsFile.reload()
    localEventsFile.reload()
    if (panelLoader.item && panelLoader.item.refresh) panelLoader.item.refresh()
  }

  function cycleFormat() {
    var current = String(configuredFormat)
    var next = Model.nextClockFormat(formatRing, current)
    if (next === "" || next === current) return

    var entry = { id: root.moduleName }
    for (var key in root.settings) if (key !== "id") entry[key] = root.settings[key]
    entry[vertical ? "verticalFormat" : "format"] = next
    // A hand-written format would leave the ring with this click: keep it.
    var custom = Model.adoptedCustomFormat(current, customFormat, configuredAltFormat, Model.clockFormats(vertical), configuredFormats)
    if (custom !== customFormat) entry[vertical ? "customVerticalFormat" : "customFormat"] = custom

    // Applied locally first so the label changes on the click itself; the
    // shell.json write comes back through the bar as the same value.
    root.settings = entry
    if (root.bar && root.bar.shell && typeof root.bar.shell.updateEntryInline === "function")
      root.bar.shell.updateEntryInline(root.moduleName, entry)
  }

  function formatted(date) {
    return Qt.locale(Strings.localeName(root.language)).toString(date, configuredFormat.replace(/ww/g, Model.isoWeekLiteral(date.getFullYear(), date.getMonth(), date.getDate())))
  }

  // With an event, the click was on its visible Join chip. Without one it
  // was blind, so a link from an unknown host opens the panel instead.
  function join(event) {
    var meeting = event || Model.meetingToJoin(announcedEvents, Date.now(), barState.event)
    var url = event ? Model.meetingJoinUrlFor(meeting) : Model.blindJoinUrl(meeting)
    if (url) Qt.openUrlExternally(url)
    else if (Model.meetingUrlFor(meeting)) open()
    else reminders.notice(Strings.tr(language, "toast.noMeeting"))
  }

  function runClick(action) {
    if (action === "join") join(null)
    else if (action === "format") cycleFormat()
    else togglePanel()
  }

  // ---- Reminders. One widget exists per monitor; the first one sends, and
  //      the panel on any screen reaches it through these.
  function primaryWidget() {
    var widgets = bar && typeof bar.moduleWidgets === "function" ? bar.moduleWidgets(moduleName) : []
    return widgets.length > 0 && widgets[0] ? widgets[0] : root
  }

  readonly property var recentlyFired: reminders.recentlyFired

  function canSnooze(event, nowMs) {
    return reminders.canSnooze(event, nowMs)
  }

  function snooze(event, minutes) {
    var primary = primaryWidget()
    if (primary !== root && primary.snooze) primary.snooze(event, minutes)
    else reminders.snooze(event, minutes)
  }

  // ---- Calendar popup. Shape contract for shell.summon/hide/toggle
  //      routing: Bar.findPanelWidget requires open/close/opened on the
  //      bar-widget root.
  //
  //      The panel is most of this plugin's memory, and the bar has a widget
  //      on every monitor, so it is not built with the widget: it is built
  //      the first time something asks for it, and stays from then on.
  //      Dropping it again once closed gives the memory back to nobody: the
  //      process keeps it, and building the panel again takes more.
  readonly property bool opened: panelLoader.item ? panelLoader.item.opened === true : false

  // The panel, built now if it has not been. The loader is synchronous, so
  // it is there on return; null only if Panel.qml failed to load. It is born
  // with what injectPanel() keeps current, so nothing in it is worked out
  // twice.
  function panel() {
    if (panelLoader.status === Loader.Null)
      panelLoader.setSource(Qt.resolvedUrl("Panel.qml"), {
        bar: root.bar, settings: root.settings, anchorItem: button, hostWidget: root
      })
    return panelLoader.item
  }

  function open() {
    var target = panel()
    if (target) target.open()
  }

  function close() {
    if (panelLoader.item) panelLoader.item.close()
  }

  function togglePanel() {
    var target = panel()
    if (target) target.toggle()
  }

  function toggleWeekStart() {
    var target = panel()
    if (target) target.toggleWeekStart()
  }

  // The open-panel dot lines up with what the widget paints, the
  // announcement included: the bar centres it on the whole widget, so a
  // clock-wide dot sat off to the right while an event showed. Vertically it
  // takes one icon line, the same mark icon widgets get.
  readonly property real openPanelIndicatorWidth: vertical ? 0 : content.implicitWidth
  readonly property real openPanelIndicatorHeight: Math.max(Style.space(10), Math.round(Style.bar.iconSlot * 0.55))

  // Forwarded so this widget can stand in for the panel as the bar's popout
  // identity: Bar.requestPopout prefers closeForPopoutSwitch over close, and
  // KeyboardPanel reads popoutSwitchClosing back off its owner.
  readonly property bool popoutSwitchClosing: panelLoader.item ? panelLoader.item.popoutSwitchClosing === true : false

  function closeForPopoutSwitch() {
    if (panelLoader.item) panelLoader.item.closeForPopoutSwitch()
  }

  function injectPanel() {
    var target = panelLoader.item
    if (!target) return
    if ("bar" in target) target.bar = root.bar
    if ("settings" in target) target.settings = root.settings
    if ("anchorItem" in target) target.anchorItem = button
    if ("hostWidget" in target) target.hostWidget = root
  }

  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  onBarChanged: injectPanel()
  onSettingsChanged: injectPanel()

  SystemClock {
    id: clock
    precision: root.showsSeconds ? SystemClock.Seconds : SystemClock.Minutes
    onDateChanged: root.displayDate = date
  }

  // watchChanges is the point of this whole widget: the sync rewrites the
  // file every few minutes and the bar and the popup have to follow it. There
  // is deliberately no "already loaded" guard; one is exactly what made an
  // externally written file impossible to pick up upstream.
  FileView {
    id: eventsFile
    path: (Quickshell.env("HOME") || "") + "/.local/state/omarchy/calendar-events.json"
    watchChanges: true
    printErrors: false
    onLoaded: root.applyEvents(text())
    onLoadFailed: root.applyEvents("")
    onFileChanged: reload()
  }

  // Optional events of the user's own, shown beside the synced ones. The sync
  // never writes this file. Most people have none, so a missing one is silent.
  FileView {
    id: localEventsFile
    path: (Quickshell.env("HOME") || "") + "/.config/omarchy/calendar-local-events.json"
    watchChanges: true
    printErrors: false
    onLoaded: root.applyLocalEvents(text())
    onLoadFailed: root.applyLocalEvents("")
    onFileChanged: reload()
  }

  Reminders {
    id: reminders
    events: root.announcedEvents
    enabled: root.setting("reminders", true) !== false
    details: root.setting("reminderDetails", false) === true
    language: root.language
    timeFormat: String(root.setting("eventTimeFormat", "HH:mm") || "HH:mm")
    isLeader: function() { return root.primaryWidget() === root }
  }

  // No source until panel() gives it one.
  Loader {
    id: panelLoader
    visible: false
    onLoaded: {
      root.injectPanel()
      Qt.callLater(root.injectPanel)
    }
  }

  IpcHandler {
    target: "tmn73.calendar"

    function refresh(): void { root.broadcast("refresh") }
    function cycleFormat(): void { root.cycleFormat() }
    function toggleWeekStart(): void { root.toggleWeekStart() }
    function open(): void { root.open() }
    function close(): void { root.close() }
    function show(): void { root.open() }
    function hide(): void { root.close() }
    function toggle(): void { root.togglePanel() }
    function join(): void { root.join(null) }
  }

  WidgetButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: root.vertical ? "" : root.clockText
    labelVisible: false
    hasVisualContent: root.vertical ? root.verticalLines.length > 0 : text !== ""
    fixedWidth: root.vertical ? -1 : content.implicitWidth + scaledHorizontalMargin * 2
    fixedHeight: root.vertical ? root.verticalLines.length * Style.bar.iconSlot : -1
    horizontalMargin: 8.75
    verticalPadding: 8.75
    tooltipText: root.announcing
      ? Model.text(root.barState.event.title) + "\n" + Model.clickTooltip(root.clickActions, root.language)
      : Model.clickTooltip(root.clickActions, root.language)

    onPressed: function(b) {
      root.runClick(root.clickActions[b === Qt.RightButton ? "right" : b === Qt.MiddleButton ? "middle" : "left"])
    }

    Row {
      id: content
      visible: !root.vertical
      anchors.centerIn: parent
      spacing: Style.space(8)

      BarText {
        id: clockLabel
        text: root.clockText
        color: button.foreground
        font.family: button.fontFamily
        font.pixelSize: button.fontSize
      }

      BarText {
        visible: root.announcing
        text: "│"
        color: button.foreground
        opacity: 0.35
        font: clockLabel.font
      }

      Rectangle {
        visible: root.announcing && root.urgent
        anchors.verticalCenter: parent.verticalCenter
        width: Math.round(button.fontSize * 0.6)
        height: width
        radius: width / 2
        color: root.phaseColor
      }

      BarText {
        visible: root.announcing
        text: Model.barLabel(root.barState, root.language, root.announceTitleLimit) + root.progressSuffix
        color: root.emphasized ? root.phaseColor : button.foreground
        opacity: root.emphasized ? 1 : 0.78
        font.family: button.fontFamily
        font.pixelSize: button.fontSize
        font.weight: root.emphasized ? Font.DemiBold : Font.Normal

        // The progress line: a faint track the width of the label, filled
        // up to how far the event has gone.
        Rectangle {
          visible: root.progressShown
          anchors.left: parent.left
          anchors.right: parent.right
          anchors.top: parent.bottom
          anchors.topMargin: Math.max(1, Math.round(button.fontSize * 0.15))
          height: Math.max(2, Math.round(button.fontSize * 0.14))
          radius: height / 2
          color: Qt.rgba(root.phaseColor.r, root.phaseColor.g, root.phaseColor.b, 0.25)

          Rectangle {
            width: Math.round(parent.width * (root.progress ? root.progress.done : 0))
            height: parent.height
            radius: parent.radius
            color: root.phaseColor
          }
        }
      }

      Chip {
        visible: root.announcing && root.barMeetingUrl !== ""
        text: Strings.tr(root.language, "bar.join")
        fontFamily: button.fontFamily
        lineHeight: button.fontSize
        fill: root.phaseColor
        interactive: true
        onClicked: root.join(root.barState.event)
      }

      Chip {
        visible: root.announcing && root.barState.extra > 0
        text: Strings.tr(root.language, "bar.more", [root.barState.extra])
        fontFamily: button.fontFamily
        lineHeight: button.fontSize
        fill: Qt.rgba(button.foreground.r, button.foreground.g, button.foreground.b, 0.6)
      }
    }

    Column {
      visible: root.vertical
      anchors.fill: parent

      Repeater {
        model: root.verticalLines

        OpticalGlyph {
          required property string modelData
          width: button.width
          height: Style.bar.iconSlot
          text: modelData
          fontFamily: button.fontFamily
          fontSize: modelData.length > 3
            ? button.fontSize * 0.9
            : button.fontSize
          color: root.emphasized ? root.phaseColor : button.foreground
        }
      }
    }
  }

  // Native text rendering puts glyphs on uneven baselines at a fractional
  // scale (KDE bug 479891, QTBUG-126577), so the bar text switches to Qt's own
  // renderer there and keeps native rendering, the sharpest, at whole-number
  // scales. The window reports the real ratio; its screen reports a rounded one.
  readonly property real windowScale: QsWindow.window ? QsWindow.window.devicePixelRatio : 1
  readonly property bool fractionalScale: windowScale % 1 !== 0

  component BarText: Text {
    id: barText
    anchors.verticalCenter: parent ? parent.verticalCenter : undefined
    // Center the height of the figures, not the line box, as Omarchy's
    // WidgetButton does for its labels. The clock then lines up with the
    // stock bar widgets. Keep this formula the same as the one upstream.
    anchors.verticalCenterOffset: (barTextMetrics.descent - barTextMetrics.ascent + barTextMetrics.tightBoundingRect("0").height) / 2
    FontMetrics { id: barTextMetrics; font: barText.font }
    textFormat: Text.PlainText
    renderType: root.fractionalScale ? Text.QtRendering : Text.NativeRendering
  }

  // A small filled pill: the Join button and the "+N" badge. Only an
  // interactive chip takes the left click; anything else falls through to
  // the widget, so the clock's own clicks work on top of it.
  component Chip: Rectangle {
    id: chip
    property alias text: chipLabel.text
    property string fontFamily: Style.font.family
    property real lineHeight: Style.font.body
    property color fill: Commons.Color.accent
    property bool interactive: false
    signal clicked()

    anchors.verticalCenter: parent ? parent.verticalCenter : undefined
    implicitWidth: chipLabel.implicitWidth + Style.space(8) * 2
    implicitHeight: Math.round(lineHeight * 1.6)
    radius: Math.round(height / 4)
    color: fill

    Text {
      id: chipLabel
      anchors.centerIn: parent
      // Same figure centering as BarText, so "+N" sits level in its pill.
      anchors.verticalCenterOffset: (chipMetrics.descent - chipMetrics.ascent + chipMetrics.tightBoundingRect("0").height) / 2
      FontMetrics { id: chipMetrics; font: chipLabel.font }
      textFormat: Text.PlainText
      color: Commons.Color.background
      font.family: chip.fontFamily
      font.pixelSize: Style.font.caption
      font.weight: Font.Bold
      renderType: root.fractionalScale ? Text.QtRendering : Text.NativeRendering
    }

    MouseArea {
      anchors.fill: parent
      enabled: chip.interactive
      acceptedButtons: Qt.LeftButton
      cursorShape: Qt.PointingHandCursor
      onClicked: chip.clicked()
    }
  }
}
