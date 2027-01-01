import QtQuick
import qs.Commons
import qs.Commons as Commons
import qs.Ui
// Qualified: qs.Ui has a KeyCap of its own that would win over ours.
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
  property int dragFrom: -1
  property int dragTo: -1
  property int dragAnchor: -1
  property bool dragAfter: false
  property string dragFormat: ""
  property real dragGrabX: 0
  property real dragGrabY: 0
  property real dragGhostX: 0
  property real dragGhostY: 0
  property real dragGhostWidth: 0
  property real dragGhostHeight: 0
  property var dragBoxes: []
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

  // A drag stops when the section hides, the orientation changes or the ring
  // changes; switching orientation also clears the draft.
  onVisibleChanged: if (!visible) cancelFormatDrag()
  onVerticalChanged: {
    cancelFormatDrag()
    lineField.text = ""
    stackField.text = ""
  }
  onRingChanged: if (dragFrom >= 0) cancelFormatDrag()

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

  function beginFormatDrag(index, format, width, height, grabX, grabY, px, py) {
    var boxes = []
    for (var i = 0; i < formatRepeater.count; i++) {
      var item = formatRepeater.itemAt(i)
      if (!item) return false
      boxes.push({ x: item.x, y: item.y, width: item.width, height: item.height })
    }
    dragBoxes = boxes
    dragFrom = index
    dragTo = index
    dragAnchor = index
    dragAfter = false
    dragFormat = format
    dragGrabX = grabX
    dragGrabY = grabY
    dragGhostWidth = width
    dragGhostHeight = height
    moveFormatDrag(px, py)
    return true
  }

  function moveFormatDrag(px, py) {
    if (dragFrom < 0) return
    dragGhostX = px - dragGrabX
    dragGhostY = py - dragGrabY
    var target = Model.clockFormatDropTarget(dragBoxes, dragFrom, px, py)
    if (target) {
      dragTo = target.toIndex
      dragAnchor = target.anchorIndex
      dragAfter = target.after
    }
  }

  function cancelFormatDrag() {
    dragFrom = -1
    dragTo = -1
    dragAnchor = -1
    dragAfter = false
    dragFormat = ""
    dragBoxes = []
  }

  function finishFormatDrag() {
    var from = dragFrom
    var to = dragTo
    cancelFormatDrag()
    if (from >= 0 && to >= 0 && from !== to) moveFormat(from, to)
  }

  function selectFormat(format) {
    if (format !== "" && format !== root.clockFormat)
      pick(root.vertical ? "verticalFormat" : "format", format)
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

  Item {
    width: parent.width
    z: root.dragFrom >= 0 ? 1 : 0
    implicitHeight: Math.max(formatKey.visible ? formatKey.implicitHeight : 0, formatFlowBox.implicitHeight, resetFormatsButton.implicitHeight)

    Local.KeyCap {
      id: formatKey
      visible: root.formatButton !== ""
      anchors.left: parent.left
      anchors.top: parent.top
      foreground: root.foreground
      fontFamily: root.fontFamily
      text: root.formatButton !== "" ? root.tr("bar.click." + root.formatButton) : ""
    }

    Item {
      id: formatFlowBox
      anchors.left: formatKey.visible ? formatKey.right : parent.left
      anchors.leftMargin: formatKey.visible ? Style.space(8) : 0
      anchors.right: resetFormatsButton.left
      anchors.rightMargin: Style.space(8)
      anchors.top: parent.top
      implicitHeight: formatFlow.implicitHeight
      height: implicitHeight
      z: root.dragFrom >= 0 ? 1 : 0

      Flow {
        id: formatFlow
        width: parent.width
        spacing: Style.space(6)

        Repeater {
          id: formatRepeater
          model: root.ring

          Rectangle {
            id: chip
            required property int index
            required property var modelData
            readonly property string formatValue: String(modelData)
            readonly property bool current: formatValue === Model.cleanClockFormat(root.clockFormat)
            readonly property bool removable: root.ring.length > 1
            readonly property bool hovered: labelMouse.containsMouse && root.dragFrom < 0
            readonly property real maxLabelWidth: Math.max(Style.space(32), formatFlow.width - (chip.removable ? removeArea.width : 0))

            width: chipRow.implicitWidth
            height: chipRow.implicitHeight
            radius: Style.cornerRadius
            opacity: root.dragFrom === chip.index ? 0.30 : 1
            color: current
              ? Util.alpha(Commons.Color.accent, hovered ? 0.20 : 0.14)
              : Util.alpha(root.foreground, hovered ? 0.11 : 0.06)
            border.width: Style.spacing.hairline
            border.color: current
              ? Util.alpha(Commons.Color.accent, 0.55)
              : Util.alpha(root.foreground, hovered ? 0.18 : 0.10)

            Row {
              id: chipRow

              Item {
                id: labelArea
                width: root.vertical
                  ? Math.min(chip.maxLabelWidth, Math.max(Style.space(32), chipLines.implicitWidth + Style.space(8) * 2))
                  : Math.min(chip.maxLabelWidth, chipLine.implicitWidth + Style.space(8) + (chip.removable ? Style.space(4) : Style.space(8)))
                height: root.vertical
                  ? chipLines.implicitHeight + Style.space(4) * 2
                  : Math.max(Style.space(24), chipLine.implicitHeight + Style.space(4) * 2)

                Text {
                  id: chipLine
                  visible: !root.vertical
                  anchors.left: parent.left
                  anchors.leftMargin: Style.space(8)
                  anchors.right: parent.right
                  anchors.rightMargin: chip.removable ? Style.space(4) : Style.space(8)
                  anchors.verticalCenter: parent.verticalCenter
                  textFormat: Text.PlainText
                  text: root.render(chip.formatValue)
                  color: chip.current ? root.foreground : root.faint
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.caption
                  font.bold: chip.current
                  elide: Text.ElideRight
                }

                Column {
                  id: chipLines
                  visible: root.vertical
                  anchors.centerIn: parent

                  Repeater {
                    model: root.vertical ? root.render(chip.formatValue).split("\n") : []

                    Text {
                      required property var modelData
                      width: Math.min(implicitWidth, Math.max(0, chip.maxLabelWidth - Style.space(8) * 2))
                      anchors.horizontalCenter: parent.horizontalCenter
                      textFormat: Text.PlainText
                      text: modelData
                      color: chip.current ? root.foreground : root.faint
                      font.family: root.fontFamily
                      font.pixelSize: Style.font.caption
                      font.bold: chip.current
                      elide: Text.ElideRight
                    }
                  }
                }

                MouseArea {
                  id: labelMouse
                  anchors.fill: parent
                  hoverEnabled: true
                  preventStealing: true
                  cursorShape: root.dragFrom === chip.index ? Qt.ClosedHandCursor : Qt.PointingHandCursor

                  property real pressX: 0
                  property real pressY: 0
                  property real grabX: 0
                  property real grabY: 0
                  property bool armed: false

                  onPressed: function(mouse) {
                    pressX = mouse.x
                    pressY = mouse.y
                    var grab = labelMouse.mapToItem(chip, mouse.x, mouse.y)
                    grabX = grab.x
                    grabY = grab.y
                    armed = false
                  }

                  onPositionChanged: function(mouse) {
                    if (!(mouse.buttons & Qt.LeftButton)) return
                    if (!armed) {
                      if (root.ring.length <= 1) return
                      var dx = mouse.x - pressX
                      var dy = mouse.y - pressY
                      var threshold = Style.space(4)
                      if (dx * dx + dy * dy < threshold * threshold) return
                      var startPoint = labelMouse.mapToItem(formatFlow, mouse.x, mouse.y)
                      if (!root.beginFormatDrag(chip.index, chip.formatValue, chip.width, chip.height, grabX, grabY, startPoint.x, startPoint.y)) return
                      armed = true
                      return
                    }
                    if (root.dragFrom < 0) return
                    var point = labelMouse.mapToItem(formatFlow, mouse.x, mouse.y)
                    root.moveFormatDrag(point.x, point.y)
                  }

                  onReleased: {
                    if (armed) {
                      armed = false
                      root.finishFormatDrag()
                    } else {
                      root.selectFormat(chip.formatValue)
                    }
                  }

                  onCanceled: {
                    armed = false
                    root.cancelFormatDrag()
                  }
                }

                PanelToolTip {
                  visible: labelMouse.containsMouse && root.dragFrom < 0
                  text: chip.formatValue
                  fontFamily: root.fontFamily
                }
              }

              Rectangle {
                id: removeArea
                visible: chip.removable
                width: removeIcon.implicitWidth + Style.space(8)
                height: labelArea.height
                radius: Style.cornerRadius
                color: removeHover.hovered ? Util.alpha(root.foreground, 0.14) : "transparent"

                Text {
                  id: removeIcon
                  anchors.centerIn: parent
                  textFormat: Text.PlainText
                  text: "󰅖"
                  color: removeHover.hovered ? root.foreground : root.faint
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.caption
                }

                HoverHandler {
                  id: removeHover
                  cursorShape: Qt.PointingHandCursor
                }

                TapHandler {
                  onTapped: root.removeFormat(chip.formatValue)
                }

                PanelToolTip {
                  visible: removeHover.hovered && root.dragFrom < 0
                  text: root.tr("settings.clockFormatRemove")
                  fontFamily: root.fontFamily
                }
              }
            }
          }
        }
      }

      Rectangle {
        id: dropIndicator
        z: 9
        width: 2
        radius: 1
        color: Commons.Color.accent
        visible: root.dragFrom >= 0 && root.dragTo >= 0 && root.dragTo !== root.dragFrom
          && root.dragAnchor >= 0 && root.dragAnchor < root.dragBoxes.length
        readonly property var anchorBox: visible ? root.dragBoxes[root.dragAnchor] : null
        readonly property real gapHalf: formatFlow.spacing / 2
        x: anchorBox
          ? Math.max(0, Math.min(formatFlowBox.width - width,
              root.dragAfter
                ? anchorBox.x + anchorBox.width + gapHalf - width / 2
                : anchorBox.x - gapHalf - width / 2))
          : 0
        y: anchorBox ? anchorBox.y : 0
        height: anchorBox ? anchorBox.height : 0
      }

      Rectangle {
        id: dragGhost
        z: 10
        visible: root.dragFrom >= 0
        x: root.dragGhostX
        y: root.dragGhostY
        width: root.dragGhostWidth
        height: root.dragGhostHeight
        radius: Style.cornerRadius
        opacity: 0.92
        color: Util.alpha(Commons.Color.accent, 0.22)
        border.width: Style.spacing.hairline
        border.color: Util.alpha(Commons.Color.accent, 0.70)

        Text {
          visible: !root.vertical
          anchors.left: parent.left
          anchors.leftMargin: Style.space(8)
          anchors.right: parent.right
          anchors.rightMargin: Style.space(8)
          anchors.verticalCenter: parent.verticalCenter
          textFormat: Text.PlainText
          text: root.dragFrom >= 0 ? root.render(root.dragFormat) : ""
          color: root.foreground
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
          font.bold: true
          elide: Text.ElideRight
        }

        Column {
          visible: root.vertical
          anchors.centerIn: parent

          Repeater {
            model: root.vertical && root.dragFrom >= 0 ? root.render(root.dragFormat).split("\n") : []

            Text {
              required property var modelData
              width: Math.min(implicitWidth, Math.max(0, dragGhost.width - Style.space(8) * 2))
              anchors.horizontalCenter: parent.horizontalCenter
              textFormat: Text.PlainText
              text: modelData
              color: root.foreground
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
              font.bold: true
              elide: Text.ElideRight
            }
          }
        }
      }
    }

    SecondaryButton {
      id: resetFormatsButton
      anchors.right: parent.right
      anchors.top: parent.top
      foreground: root.foreground
      fontFamily: root.fontFamily
      text: root.tr("settings.clockFormatReset")
      tooltipText: root.tr("settings.clockFormatResetHint")
      enabled: root.canResetFormats
      opacity: root.canResetFormats ? 1 : 0.45
      onClicked: root.resetFormats()
    }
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
