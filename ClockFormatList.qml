import QtQuick
import qs.Commons
import qs.Commons as Commons
import qs.Ui
// Qualified: a qs.Ui component of the same name would win over ours.
import "." as Local

import "Model.js" as Model
import "Strings.js" as Strings

// The clock formats the format button goes through, as chips in order: click
// one to make it current, drag to reorder, remove, or reset the list. It
// stores nothing itself, it only says what the user asked for.
Item {
  id: root

  property color foreground: Commons.Color.foreground
  property string fontFamily: Style.font.family
  property string language: "en"
  property bool vertical: false
  property var formats: []
  property string currentFormat: ""
  // The button that cycles the formats, "" when none does.
  property string formatButton: ""
  property bool canReset: false
  // A format as the bar label renders it.
  property var render: function(format) { return String(format) }

  signal selected(string format)
  signal removed(string format)
  signal moved(int fromIndex, int toIndex)
  signal reset()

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

  readonly property color faint: Qt.rgba(foreground.r, foreground.g, foreground.b, 0.50)

  function tr(key) {
    return Strings.tr(root.language, key)
  }

  // A drag stops when the section hides, or the orientation or list changes.
  onVisibleChanged: if (!visible) cancelFormatDrag()
  onVerticalChanged: cancelFormatDrag()
  onFormatsChanged: if (dragFrom >= 0) cancelFormatDrag()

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
    if (from >= 0 && to >= 0 && from !== to) root.moved(from, to)
  }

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
        model: root.formats

        Rectangle {
          id: chip
          required property int index
          required property var modelData
          readonly property string formatValue: String(modelData)
          readonly property bool current: formatValue === Model.cleanClockFormat(root.currentFormat)
          readonly property bool removable: root.formats.length > 1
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
                    if (root.formats.length <= 1) return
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
                    root.selected(chip.formatValue)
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
                onTapped: root.removed(chip.formatValue)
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
    enabled: root.canReset
    opacity: root.canReset ? 1 : 0.45
    onClicked: root.reset()
  }
}
