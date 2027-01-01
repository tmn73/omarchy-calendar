import QtQuick
import qs.Commons
import qs.Commons as Commons
import qs.Ui
// Qualified: a qs.Ui component of the same name would win over ours.
import "." as Local

import "Model.js" as Model
import "Strings.js" as Strings

// The Bar section of Settings: the user's own clock format, what the bar
// shows before and during an event, and the desktop reminders. A preview
// puts the event choices in words. It reads the values and emits the
// settings to store.
Column {
  id: root

  property color foreground: Commons.Color.foreground
  property string fontFamily: Style.font.family
  property string language: "en"
  property int leadMinutes: 15
  property int titleLimit: 28
  // { left, middle, right }, each "panel" | "join" | "format"
  property var clickActions: ({ left: "panel", middle: "join", right: "format" })
  // The button that cycles the formats below, "" when none does.
  readonly property string formatButton: Model.formatButton(clickActions)
  // "untilEnd" | "firstMinutes"
  property string duringEvent: "untilEnd"
  // "announce" | "keep"
  property string nextDuringEvent: "announce"
  // "off" | "line" | "left" | "ends"
  property string liveProgress: "left"
  property bool reminders: true
  property bool reminderDetails: false
  // The bar's current format and the user's own one ("" when unset), both
  // for the bar's orientation: a vertical bar keeps a pair of its own.
  property bool vertical: false
  property var clockFormats: []
  property string clockFormat: ""
  property string clockAltFormat: ""
  property string customFormat: ""
  // The panel's clock: it is set again on every open, so the examples never
  // show the day the shell started.
  property date now: new Date()

  // The settings to store, for example { duringEvent: "firstMinutes" }.
  signal picked(var values)
  // The format field let go of the keys.
  signal editingFinished()

  readonly property color faint: Qt.rgba(foreground.r, foreground.g, foreground.b, 0.50)
  readonly property var presets: Model.clockFormats(vertical)
  // One line on a horizontal bar, one line per line of the clock on a
  // vertical one.
  readonly property Item field: vertical ? stackField : lineField
  readonly property string typed: Model.cleanClockFormat(field.text)
  readonly property bool typedInRing: root.typed !== "" && Model.presetClockFormat(root.typed, root.ring) !== ""
  readonly property bool canAdd: root.typed !== "" && !root.typedInRing
  readonly property bool canResetFormats: clockFormats.length > 0
    || Model.cleanClockFormat(customFormat) !== ""
    || Model.presetClockFormat(clockFormat, presets) === ""
    || Model.presetClockFormat(clockAltFormat, presets) === ""
  // The formats the format button walks, as the bar builds its own list.
  readonly property var ring: Model.clockFormatRing(clockFormat, clockAltFormat, presets, customFormat, clockFormats)
  // The preview counts down from 5 minutes, or less with a shorter lead.
  readonly property int previewMinutes: Math.min(5, leadMinutes)
  // What the progress choice adds after "Now", for a sample event with
  // 18 minutes to go. The line itself has no words to preview.
  readonly property int previewLeftMinutes: 18
  readonly property string previewProgress: {
    if (duringEvent === "firstMinutes") return ""
    if (liveProgress === "left")
      return " · " + Strings.trn(language, "bar.left", Model.spanCount(previewLeftMinutes), [Model.spanText(previewLeftMinutes, language)])
    if (liveProgress === "ends")
      return " · " + Strings.tr(language, "bar.ends", [Qt.formatDateTime(new Date(now.getTime() + previewLeftMinutes * 60000), "HH:mm")])
    return ""
  }

  function tr(key, args) {
    return Strings.tr(root.language, key, args)
  }

  // A hint that names the button cycling the formats, or the same hint
  // without that sentence when no button does.
  function clickHint(key) {
    return formatButton !== "" ? tr(key, [tr("bar.click." + formatButton)]) : tr(key + "NoClick")
  }

  function pick(key, value) {
    var values = {}
    values[key] = value
    root.picked(values)
  }

  // A format as the bar label renders it, ISO week included.
  function render(format) {
    var d = root.now
    var week = Model.isoWeekLiteral(d.getFullYear(), d.getMonth(), d.getDate())
    return Qt.locale(Strings.localeName(root.language)).toString(d, String(format).replace(/ww/g, week))
  }

  // Switching orientation clears the draft.
  onVerticalChanged: {
    lineField.text = ""
    stackField.text = ""
  }

  function storeClockFormats(values) {
    if (!values) return
    var stored = {}
    stored[root.vertical ? "verticalFormats" : "formats"] = values.formats
    stored[root.vertical ? "customVerticalFormat" : "customFormat"] = values.custom
    if ("alt" in values) stored[root.vertical ? "verticalFormatAlt" : "formatAlt"] = values.alt
    stored[root.vertical ? "verticalFormat" : "format"] = values.format
    root.picked(stored)
  }

  function addFormat() {
    var values = Model.addClockFormatValues(root.typed, root.ring)
    if (!values) return
    storeClockFormats(values)
    root.field.text = ""
  }

  function removeFormat(format) {
    var values = Model.removeClockFormatValues(format, root.ring, root.clockFormat)
    if (!values) return
    storeClockFormats(values)
  }

  function moveFormat(fromIndex, toIndex) {
    var values = Model.moveClockFormatValues(root.ring, fromIndex, toIndex, root.clockFormat)
    if (!values) return
    storeClockFormats(values)
  }

  function selectFormat(format) {
    if (format === "" || format === root.clockFormat) return
    var values = Model.selectClockFormatValues(format, root.clockFormat, root.customFormat, root.clockAltFormat, root.presets, root.clockFormats)
    var stored = {}
    stored[root.vertical ? "verticalFormat" : "format"] = values.format
    if ("custom" in values) stored[root.vertical ? "customVerticalFormat" : "customFormat"] = values.custom
    root.picked(stored)
  }

  function resetFormats() {
    storeClockFormats(Model.resetClockFormatsValues(root.clockFormat, root.presets, Model.defaultClockFormat(root.vertical)))
  }

  spacing: Style.space(8)

  SettingsCaption {
    foreground: root.foreground
    fontFamily: root.fontFamily
    text: root.tr("settings.clockFormat")
  }

  Text {
    width: parent.width
    text: root.clickHint(root.vertical ? "settings.clockFormatHintVertical" : "settings.clockFormatHint")
    color: root.faint
    font.family: root.fontFamily
    font.pixelSize: Style.font.caption
    wrapMode: Text.WordWrap
  }

  Row {
    width: parent.width
    spacing: Style.space(10)

    // Enter adds a valid format, or with an empty field gives the keys back
    // to the panel; Escape always does.
    TextField {
      id: lineField
      visible: !root.vertical
      width: Math.round(parent.width * 0.45)
      anchors.verticalCenter: parent.verticalCenter
      placeholderText: "dddd d MMM HH:mm"
      foreground: root.foreground
      font.family: root.fontFamily
      Keys.onPressed: function(event) {
        if (event.key === Qt.Key_Escape) {
          root.editingFinished()
          event.accepted = true
        } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
          if (root.canAdd) root.addFormat()
          else if (root.typed === "") root.editingFinished()
          event.accepted = true
        }
      }
    }

    SecondaryButton {
      id: addLineButton
      visible: !root.vertical
      anchors.verticalCenter: parent.verticalCenter
      foreground: root.foreground
      fontFamily: root.fontFamily
      text: root.tr("settings.clockFormatAdd")
      enabled: root.canAdd
      opacity: root.canAdd ? 1 : 0.45
      onClicked: root.addFormat()
    }

    Text {
      visible: !root.vertical && root.typed !== ""
      width: Math.max(0, parent.width - lineField.width - addLineButton.width - parent.spacing * 2)
      anchors.verticalCenter: parent.verticalCenter
      textFormat: Text.PlainText
      text: "→ " + root.render(root.typed)
      color: root.foreground
      font.family: root.fontFamily
      font.pixelSize: Style.font.bodySmall
      font.bold: true
      elide: Text.ElideRight
    }

    // Several lines, so Enter starts a new one. Ctrl+Enter adds the format;
    // Escape gives the keys back.
    BorderSurface {
      id: stackFieldBox
      visible: root.vertical
      width: Math.round(parent.width * 0.45)
      height: Math.max(Style.space(80), stackField.contentHeight + Style.space(12))
      color: Style.controlFill(stackField.activeFocus, false, root.foreground, Commons.Color.accent)
      borderSpec: Border.controlSpec(stackField.activeFocus ? "focus" : "normal", root.foreground, Commons.Color.accent)
      radius: Style.cornerRadius

      TextEdit {
        id: stackField
        anchors.fill: parent
        anchors.margins: Style.space(6)
        textFormat: TextEdit.PlainText
        color: root.foreground
        selectionColor: Style.selectionFillFor(root.foreground, Commons.Color.accent)
        font.family: root.fontFamily
        font.pixelSize: Style.font.body
        Keys.onPressed: function(event) {
          if (event.key === Qt.Key_Escape) {
            root.editingFinished()
            event.accepted = true
          } else if ((event.key === Qt.Key_Return || event.key === Qt.Key_Enter)
              && (event.modifiers & Qt.ControlModifier)) {
            if (root.canAdd) root.addFormat()
            event.accepted = true
          }
        }

        Text {
          visible: stackField.text === "" && !stackField.activeFocus
          text: "ddd\nHH\nmm"
          color: root.faint
          font: stackField.font
        }
      }
    }

    Column {
      visible: root.vertical
      width: Math.max(0, parent.width - stackFieldBox.width - parent.spacing)
      spacing: Style.space(8)

      SecondaryButton {
        id: addStackButton
        foreground: root.foreground
        fontFamily: root.fontFamily
        text: root.tr("settings.clockFormatAdd")
        enabled: root.canAdd
        opacity: root.canAdd ? 1 : 0.45
        onClicked: root.addFormat()
      }

      // Stacked as the bar draws it.
      Column {
        visible: root.typed !== ""
        spacing: Style.space(2)

        Repeater {
          model: root.vertical ? root.render(root.typed).split("\n") : []

          Text {
            required property var modelData
            textFormat: Text.PlainText
            text: modelData
            color: root.foreground
            font.family: root.fontFamily
            font.pixelSize: Style.font.bodySmall
            font.bold: true
          }
        }
      }
    }
  }

  Text {
    visible: root.vertical
    width: parent.width
    text: root.tr("settings.clockFormatNewLine")
    color: root.faint
    font.family: root.fontFamily
    font.pixelSize: Style.font.caption
  }

  Text {
    width: parent.width
    textFormat: Text.PlainText
    text: (root.vertical
      ? ["dd", "MMM", "HH", "mm", "'W'ww"]
      : ["dddd", "ddd", "d MMM", "HH:mm", "h:mm AP"]).map(function(format) {
      return format + " " + root.render(format)
    }).join("  ·  ")
    color: root.faint
    font.family: root.fontFamily
    font.pixelSize: Style.font.caption
    wrapMode: Text.WordWrap
  }

  Rectangle {
    visible: root.typedInRing
    width: parent.width
    height: inListNotice.implicitHeight + Style.space(8) * 2
    radius: Style.cornerRadius
    color: Util.alpha(Commons.Color.accent, 0.12)
    border.width: Style.spacing.hairline
    border.color: Util.alpha(Commons.Color.accent, 0.60)

    Text {
      id: inListNotice
      x: Style.space(12)
      y: Style.space(8)
      width: parent.width - Style.space(24)
      text: root.clickHint("settings.clockFormatInList")
      color: root.foreground
      font.family: root.fontFamily
      font.pixelSize: Style.font.caption
      wrapMode: Text.WordWrap
    }
  }

  Local.ClockFormatList {
    width: parent.width
    foreground: root.foreground
    fontFamily: root.fontFamily
    language: root.language
    vertical: root.vertical
    formats: root.ring
    currentFormat: root.clockFormat
    formatButton: root.formatButton
    canReset: root.canResetFormats
    render: root.render
    onSelected: function(format) { root.selectFormat(format) }
    onRemoved: function(format) { root.removeFormat(format) }
    onMoved: function(fromIndex, toIndex) { root.moveFormat(fromIndex, toIndex) }
    onReset: root.resetFormats()
  }

  Gap {}

  component Gap: Item { width: 1; height: Style.space(8) }

  component PreviewLine: Row {
    property string when: ""
    property string shows: ""
    property color showsColor: root.foreground

    spacing: Style.space(10)

    Text {
      width: Style.space(90)
      text: parent.when
      color: root.faint
      font.family: root.fontFamily
      font.pixelSize: Style.font.caption
    }

    Text {
      textFormat: Text.PlainText
      text: parent.shows
      color: parent.showsColor
      font.family: root.fontFamily
      font.pixelSize: Style.font.bodySmall
    }
  }

  SettingsCaption {
    foreground: root.foreground
    fontFamily: root.fontFamily
    text: root.tr("settings.barPreview")
  }

  Rectangle {
    width: parent.width
    height: preview.implicitHeight + Style.space(10) * 2
    radius: Style.cornerRadius
    color: Util.alpha(root.foreground, 0.04)
    border.width: Style.spacing.hairline
    border.color: Util.alpha(root.foreground, 0.10)

    Column {
      id: preview
      x: Style.space(12)
      y: Style.space(10)
      width: parent.width - Style.space(24)
      spacing: Style.space(4)

      // A lead of 0 gives the bar back to the clock, before and during.
      PreviewLine {
        when: root.leadMinutes > 0 ? root.tr("settings.previewBefore", [root.previewMinutes]) : ""
        shows: root.leadMinutes > 0
          ? root.tr("bar.soon", [root.tr("settings.previewTitle"), root.tr("unit.min", [root.previewMinutes])])
          : root.tr("settings.previewClockOnly")
        showsColor: root.leadMinutes > 0 ? Commons.Color.accent : root.faint
      }

      // How long "Now" lasts goes in the left column: the right one is
      // only ever what the bar itself shows.
      PreviewLine {
        visible: root.leadMinutes > 0
        when: root.tr(root.duringEvent === "firstMinutes" ? "settings.previewFirstMinutes" : "settings.previewDuring")
        shows: root.tr("bar.live", [root.tr("settings.previewTitle")]) + root.previewProgress
        showsColor: Commons.Color.urgent
      }

      PreviewLine {
        visible: root.leadMinutes > 0 && root.duringEvent === "firstMinutes"
        when: root.tr("settings.previewAfter")
        shows: root.tr("settings.previewClockOnly")
        showsColor: root.faint
      }
    }
  }

  Gap {}

  ChoiceGroup {
    foreground: root.foreground
    fontFamily: root.fontFamily
    label: root.tr("settings.barLabel")
    hint: root.tr("settings.barLabelHint")
    options: [0, 5, 15, 30, 60].map(function(minutes) {
      return { value: String(minutes), label: minutes === 0 ? root.tr("settings.never") : root.tr("settings.minutes", [minutes]) }
    })
    value: String(root.leadMinutes)
    onChosen: function(value) { root.pick("announceLeadMinutes", Number(value)) }
  }

  Gap { visible: titleLimitChoice.visible }

  // Only matters while the bar announces anything.
  ChoiceGroup {
    id: titleLimitChoice
    visible: root.leadMinutes > 0
    foreground: root.foreground
    fontFamily: root.fontFamily
    label: root.tr("settings.titleLimit")
    hint: root.tr("settings.titleLimitHint")
    options: Model.titleLimitChoices(root.titleLimit).map(function(chars) {
      return { value: String(chars), label: root.tr("settings.chars", [chars]) }
    })
    value: String(root.titleLimit)
    onChosen: function(value) { root.pick("announceTitleLimit", Number(value)) }
  }

  Gap {}

  ChoiceGroup {
    foreground: root.foreground
    fontFamily: root.fontFamily
    label: root.tr("settings.duringEvent")
    hint: root.tr("settings.duringEventHint")
    options: [
      { value: "untilEnd", label: root.tr("settings.untilEnd") },
      { value: "firstMinutes", label: root.tr("settings.firstMinutes") }
    ]
    value: root.duringEvent
    onChosen: function(value) { root.pick("duringEvent", value) }
  }

  Gap { visible: nextChoice.visible }

  // Only "until it ends" leaves an event on screen when the next one is due.
  ChoiceGroup {
    id: nextChoice
    visible: root.duringEvent !== "firstMinutes"
    foreground: root.foreground
    fontFamily: root.fontFamily
    label: root.tr("settings.nextDuringEvent")
    hint: root.tr("settings.nextDuringEventHint")
    options: [
      { value: "announce", label: root.tr("settings.announceNext") },
      { value: "keep", label: root.tr("settings.keepCurrent") }
    ]
    value: root.nextDuringEvent
    onChosen: function(value) { root.pick("nextDuringEvent", value) }
  }

  Gap { visible: progressChoice.visible }

  // The line only draws while the bar says "Now", so it needs a lead and
  // an event that stays on screen until it ends.
  ChoiceGroup {
    id: progressChoice
    visible: root.leadMinutes > 0 && root.duringEvent !== "firstMinutes"
    foreground: root.foreground
    fontFamily: root.fontFamily
    label: root.tr("settings.liveProgress")
    hint: root.tr("settings.liveProgressHint")
    options: [
      { value: "off", label: root.tr("settings.progressOff") },
      { value: "line", label: root.tr("settings.progressLine") },
      { value: "left", label: root.tr("settings.progressLeft") },
      { value: "ends", label: root.tr("settings.progressEnds") }
    ]
    value: root.liveProgress
    onChosen: function(value) { root.pick("liveProgress", value) }
  }

  Gap {}

  ToggleRow {
    foreground: root.foreground
    fontFamily: root.fontFamily
    label: root.tr("settings.reminders")
    hint: root.tr("settings.remindersHint")
    checked: root.reminders
    onActivated: root.pick("reminders", !root.reminders)
  }

  ToggleRow {
    visible: root.reminders
    foreground: root.foreground
    fontFamily: root.fontFamily
    label: root.tr("settings.reminderDetails")
    hint: root.tr("settings.reminderDetailsHint")
    checked: root.reminderDetails
    onActivated: root.pick("reminderDetails", !root.reminderDetails)
  }

  Gap {}

  SettingsCaption {
    foreground: root.foreground
    fontFamily: root.fontFamily
    text: root.tr("settings.mouseButtons")
  }

  Text {
    width: parent.width
    text: root.tr("settings.mouseButtonsHint")
    color: root.faint
    font.family: root.fontFamily
    font.pixelSize: Style.font.caption
    wrapMode: Text.WordWrap
  }

  Repeater {
    // Rebuilt on each change, so no button keeps the hover of a pick.
    model: ["left", "middle", "right"].map(function(button) {
      return { key: button + "Click", button: button, value: root.clickActions[button] }
    })

    // The only button left on the panel keeps it: without one, the mouse
    // could not reach these settings again.
    ChoiceGroup {
      required property var modelData
      foreground: root.foreground
      fontFamily: root.fontFamily
      label: root.tr("bar.click." + modelData.button)
      locked: Model.clickLocked(root.clickActions, modelData.button)
      options: [
        { value: "panel", label: root.tr("settings.actionPanel") },
        { value: "join", label: root.tr("settings.actionJoin") },
        { value: "format", label: root.tr("settings.actionFormat") }
      ]
      value: modelData.value
      onChosen: function(value) { root.pick(modelData.key, value) }
    }
  }
}
