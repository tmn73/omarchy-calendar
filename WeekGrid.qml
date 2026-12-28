import QtQuick
import qs.Commons
import qs.Commons as Commons
import qs.Ui

import "Model.js" as Model
import "Strings.js" as Strings

Column {
  id: root

  property color foreground: Commons.Color.foreground
  property string fontFamily: Style.font.family
  property string language: "en"
  property var days: []
  property string selectedDayKey: ""
  property string selectedEventKey: ""
  property var identityOf: function(item) { return "" }
  property real nowMs: 0
  property string timeFormat: "HH:mm"
  property string rangeLabel: ""
  property var hiddenAllDayPreview: function(key, shown) { return null }

  signal daySelected(string key)
  signal eventSelected(var item)
  signal stepped(int delta)

  readonly property int timeColumnWidth: Style.space(46)
  // One day alone takes the width of the month grid.
  readonly property bool singleDay: days.length === 1
  readonly property int dayWidth: Style.space(singleDay ? 380 : 96)
  readonly property int daySpacing: Style.space(2)
  readonly property int hourHeight: Style.space(38)
  readonly property int allDayRowHeight: Style.space(18)
  readonly property int allDayShown: 2

  width: timeColumnWidth + days.length * (dayWidth + daySpacing) - daySpacing
  spacing: Style.space(6)

  function scrollToStart() {
    hours.contentY = 8 * hourHeight - Style.space(6)
  }

  onVisibleChanged: if (visible) scrollToStart()
  Component.onCompleted: scrollToStart()

  component Label: Text {
    textFormat: Text.PlainText
    elide: Text.ElideRight
    color: root.foreground
    font.family: root.fontFamily
    font.pixelSize: Style.font.caption
  }

  component Chip: Rectangle {
    id: chip

    property var item: null
    property int more: 0
    property string time: ""
    property bool bar: true
    readonly property color tint: item ? item.color || Commons.Color.accent : root.foreground
    readonly property bool selected: item !== null && root.identityOf(item) === root.selectedEventKey
    readonly property bool hovered: chipMouse.containsMouse
    // "+N" selects its day, which a single day already is.
    readonly property bool clickable: item !== null || !root.singleDay

    signal clicked()

    radius: Style.cornerRadius
    clip: true
    color: Util.alpha(chip.tint, chip.selected ? 0.60 : chipMouse.containsMouse && chip.clickable ? 0.46 : 0.30)
    border.width: chip.bar && chip.selected ? Style.spacing.hairline : 0
    border.color: chip.tint

    Rectangle {
      visible: chip.bar
      width: Style.space(3)
      height: parent.height
      color: chip.tint
    }

    Column {
      x: Style.space(chip.bar ? 7 : 5)
      y: chip.bar ? Style.space(2) : Math.round((parent.height - height) / 2)
      width: parent.width - x - Style.space(2)

      Label { width: parent.width; text: chip.item ? chip.item.displayTitle || Strings.tr(root.language, "common.noTitle") : "+" + chip.more }
      Label { width: parent.width; visible: chip.time !== "" && chip.height > Style.space(30); opacity: 0.65; text: chip.time }
    }

    MouseArea {
      id: chipMouse
      anchors.fill: parent
      hoverEnabled: true
      cursorShape: chip.clickable ? Qt.PointingHandCursor : Qt.ArrowCursor
      onClicked: if (chip.clickable) chip.clicked()
    }

    PanelToolTip {
      visible: chip.item !== null && chipMouse.containsMouse
      text: chip.item ? (chip.item.displayTitle || Strings.tr(root.language, "common.noTitle")) + (chip.time !== "" ? "\n" + chip.time : "") : ""
      fontFamily: root.fontFamily
    }
  }

  Row {
    x: root.timeColumnWidth
    spacing: root.daySpacing

    Repeater {
      model: root.days

      Rectangle {
        id: header
        required property var modelData

        width: root.dayWidth
        height: Style.space(40)
        radius: Style.cornerRadius
        border.width: modelData.today ? Style.spacing.hairline : 0
        border.color: Style.normalBorderFor(root.foreground, Commons.Color.accent)
        color: modelData.key === root.selectedDayKey && !root.singleDay
          ? Util.alpha(root.foreground, 0.10)
          : headerMouse.containsMouse ? Style.hoverFillFor(root.foreground, Commons.Color.accent) : "transparent"

        Column {
          anchors.centerIn: parent
          spacing: Style.space(1)

          Label {
            anchors.horizontalCenter: parent.horizontalCenter
            text: String(header.modelData.name).toUpperCase()
            opacity: header.modelData.weekend ? 0.50 : 0.68
            font.letterSpacing: 1
            font.bold: true
          }

          Label {
            anchors.horizontalCenter: parent.horizontalCenter
            text: header.modelData.day
            color: header.modelData.today ? Commons.Color.accent : root.foreground
            opacity: header.modelData.weekend && !header.modelData.today ? 0.70 : 1
            font.pixelSize: Style.font.body
            font.bold: header.modelData.today
          }
        }

        MouseArea {
          id: headerMouse
          visible: !root.singleDay
          anchors.fill: parent
          hoverEnabled: true
          cursorShape: Qt.PointingHandCursor
          onClicked: root.daySelected(header.modelData.key)
        }
      }
    }
  }

  Row {
    x: root.timeColumnWidth
    spacing: root.daySpacing

    Repeater {
      model: root.days

      Column {
        id: allDayColumn
        required property var modelData
        readonly property int hidden: modelData.allDay.length - root.allDayShown

        width: root.dayWidth
        height: (root.allDayShown + 1) * (root.allDayRowHeight + spacing)
        spacing: Style.space(2)

        Repeater {
          model: allDayColumn.modelData.allDay.slice(0, root.allDayShown)

          Chip {
            required property var modelData
            width: allDayColumn.width
            height: root.allDayRowHeight
            bar: false
            item: modelData
            onClicked: root.eventSelected(modelData)
          }
        }

        // The all-day events the band has no room for: hovering lists them,
        // a click in the week selects the day so the agenda shows all of it.
        Chip {
          id: moreChip
          visible: allDayColumn.hidden > 0
          width: allDayColumn.width
          height: root.allDayRowHeight
          bar: false
          more: Math.max(0, allDayColumn.hidden)
          onClicked: root.daySelected(allDayColumn.modelData.key)
          onHoveredChanged: if (!hovered) { moreTip.held = true; holdTimer.restart() }

          // Leaving the chip for the tooltip crosses a small gap; this keeps
          // the tooltip up long enough to reach it, as on the month grid.
          Timer {
            id: holdTimer
            interval: 250
            onTriggered: moreTip.held = false
          }

          DayTooltip {
            id: moreTip
            property bool held: false
            show: moreChip.visible && (moreChip.hovered || held || cardHovered)
            preview: show ? root.hiddenAllDayPreview(allDayColumn.modelData.key, root.allDayShown) : null
            fontFamily: root.fontFamily
          }
        }
      }
    }
  }

  Flickable {
    id: hours
    width: root.width
    height: Style.space(380)
    contentHeight: 24 * root.hourHeight
    clip: true
    boundsBehavior: Flickable.StopAtBounds

    Repeater {
      model: 24

      Item {
        required property int index
        y: index * root.hourHeight

        Rectangle {
          x: root.timeColumnWidth - Style.space(4)
          width: hours.width - x
          height: Style.spacing.hairline
          color: root.foreground
          opacity: 0.10
        }

        Label {
          visible: index > 0
          width: root.timeColumnWidth - Style.space(10)
          y: -Math.round(implicitHeight / 2)
          horizontalAlignment: Text.AlignRight
          opacity: 0.50
          text: Qt.formatTime(new Date(2000, 0, 1, index), /ap/i.test(root.timeFormat) ? "h AP" : "HH:mm")
        }
      }
    }

    Row {
      x: root.timeColumnWidth
      spacing: root.daySpacing

      Repeater {
        model: root.days

        Rectangle {
          id: dayColumn
          required property var modelData

          width: root.dayWidth
          height: hours.contentHeight
          radius: Style.cornerRadius
          color: modelData.key === root.selectedDayKey && !root.singleDay ? Util.alpha(root.foreground, 0.05) : "transparent"

          MouseArea {
            anchors.fill: parent
            onClicked: root.daySelected(dayColumn.modelData.key)
          }

          Repeater {
            model: Model.weekBlocks(dayColumn.modelData.timed, dayColumn.modelData.key,
              root.singleDay ? Model.DAY_MAX_COLUMNS : Model.WEEK_MAX_COLUMNS)

            Chip {
              required property var modelData
              readonly property real slot: (dayColumn.width - Style.space(2)) / modelData.columns

              z: 1
              x: Style.space(1) + modelData.column * slot
              y: Math.round(modelData.top * root.hourHeight) + 1
              width: Math.max(Style.space(8), slot - Style.space(1))
              height: Math.max(Style.space(14), Math.round(modelData.hours * root.hourHeight) - 2)
              item: modelData.item || null
              more: modelData.more || 0
              time: item && item.startMs >= Model.dayStartMs(dayColumn.modelData.key) ? Qt.formatDateTime(new Date(item.startMs), root.timeFormat) : ""
              onClicked: item ? root.eventSelected(item) : root.daySelected(dayColumn.modelData.key)
            }
          }

          Rectangle {
            visible: dayColumn.modelData.today
            y: Math.round(Model.hourOfDay(root.nowMs) * root.hourHeight)
            width: parent.width
            height: Math.max(2, Style.spacing.hairline * 2)
            color: Commons.Color.accent
          }
        }
      }
    }
  }

  // The stepper, like the month stepper under the month grid, so the week or
  // the day changes with the mouse as well as with [ and ].
  Item {
    width: root.width
    height: rangeText.implicitHeight + Style.space(10)

    Text {
      id: rangeText
      anchors.centerIn: parent
      horizontalAlignment: Text.AlignHCenter
      textFormat: Text.PlainText
      text: root.rangeLabel.toUpperCase()
      color: Util.alpha(root.foreground, 0.72)
      font.family: root.fontFamily
      font.pixelSize: Style.font.body
      font.letterSpacing: 1
    }

    PanelActionButton {
      anchors.left: parent.left
      anchors.leftMargin: -Style.space(8)
      anchors.verticalCenter: parent.verticalCenter
      iconText: "󰅁"
      tooltipText: Strings.tr(root.language, root.singleDay ? "nav.previousDay" : "nav.previousWeek")
      foreground: root.foreground
      fontFamily: root.fontFamily
      onClicked: root.stepped(-1)
    }

    PanelActionButton {
      anchors.right: parent.right
      anchors.rightMargin: -Style.space(8)
      anchors.verticalCenter: parent.verticalCenter
      iconText: "󰅂"
      tooltipText: Strings.tr(root.language, root.singleDay ? "nav.nextDay" : "nav.nextWeek")
      foreground: root.foreground
      fontFamily: root.fontFamily
      onClicked: root.stepped(1)
    }
  }
}
