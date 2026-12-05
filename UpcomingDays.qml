import QtQuick
import qs.Commons
import qs.Commons as Commons
import qs.Ui

import "Model.js" as Model
import "Strings.js" as Strings

// The next few days that have something open, a handful of rows each, so
// the week ahead is in view without leaving the selected day. A day's
// heading selects that day; a row selects that event; "+N more" opens the
// rest of the day in place, and "Show less" folds it back.
Column {
  id: root

  // Model.upcomingDays entries, each with a display `label` added.
  property var days: []
  property string timeFormat: "HH:mm"
  property color foreground: Commons.Color.foreground
  property string fontFamily: Style.font.family
  property string language: "en"

  // The days opened with "+N more", by date key. They live here and not in
  // each day: the sync rewrites the events file every few minutes, the
  // list of days is rebuilt, and a day's own state would fold it back.
  property var openKeys: ({})
  // The day being opened or folded right now. Only it animates, so a list
  // rebuilt by a sync, or a panel that opens, never slides on its own.
  property string animatingKey: ""

  signal daySelected(string key)
  signal itemSelected(var item)
  signal joinRequested(var item)

  visible: days.length > 0
  spacing: Style.space(10)

  function tr(key, args) {
    return Strings.tr(root.language, key, args)
  }

  function toggleDay(key) {
    var keys = Object.assign({}, root.openKeys)
    if (keys[key]) delete keys[key]
    else keys[key] = true
    root.animatingKey = key
    root.openKeys = keys
    animationDone.restart()
  }

  Timer {
    id: animationDone
    interval: Style.duration(180) + 100
    onTriggered: root.animatingKey = ""
  }

  // A day that left the list, or no longer has more than it shows, is
  // forgotten, so it does not come back open later.
  onDaysChanged: {
    var kept = {}
    for (var i = 0; i < root.days.length; i++) {
      var key = root.days[i].key
      if (root.openKeys[key] && root.days[i].more > 0) kept[key] = true
    }
    root.openKeys = kept
  }

  function timeLabel(item) {
    if (!item.allDay) return Qt.formatDateTime(new Date(item.startMs), root.timeFormat)
    if (item.kind === "deadline") return root.tr("agenda.rowDeadline")
    if (item.kind === "task") return root.tr("agenda.rowTask")
    return root.tr("agenda.rowAllDay")
  }

  Text {
    text: root.tr("agenda.upcoming").toUpperCase()
    color: Util.alpha(root.foreground, 0.6)
    font.family: root.fontFamily
    font.pixelSize: Style.font.caption
    font.letterSpacing: 1
    font.bold: true
  }

  Repeater {
    model: root.days

    Column {
      id: day
      required property var modelData
      readonly property bool expanded: root.openKeys[day.modelData.key] === true
      readonly property int shown: day.modelData.rows.length
      width: root.width
      spacing: Style.space(1)

      Button {
        text: day.modelData.label
        foreground: Util.alpha(root.foreground, 0.85)
        fontFamily: root.fontFamily
        fontSize: Style.font.bodySmall
        horizontalPadding: Style.space(6)
        verticalPadding: Style.space(2)
        x: -Style.space(6)
        onClicked: root.daySelected(day.modelData.key)
      }

      // Every row of the day is built; the clipped box shows the first ones
      // while folded and all of them while open. Its height slides between
      // the two, and the extra rows fade, the same way in both directions.
      Item {
        readonly property Item lastShown: rowsRepeater.count >= day.shown && day.shown > 0
          ? rowsRepeater.itemAt(day.shown - 1) : null
        readonly property real foldedHeight: lastShown ? lastShown.y + lastShown.height : 0

        width: day.width
        height: day.expanded ? rowsColumn.implicitHeight : foldedHeight
        clip: true
        Behavior on height {
          enabled: root.animatingKey === day.modelData.key
          NumberAnimation { duration: Style.duration(180); easing.type: Easing.OutCubic }
        }

        Column {
          id: rowsColumn
          width: parent.width
          spacing: Style.space(1)

          Repeater {
            id: rowsRepeater
            model: day.modelData.all

            Rectangle {
              id: row
              required property var modelData
              required property int index
              readonly property string meetingUrl: Model.meetingUrlFor(modelData)

              // A row past the first ones while folded: faded and inert, so
              // it neither shows through nor takes a click meant for the
              // button under the box.
              readonly property bool folded: index >= day.shown && !day.expanded

              opacity: folded ? 0 : 1
              enabled: !folded
              Behavior on opacity {
                enabled: root.animatingKey === day.modelData.key
                NumberAnimation { duration: Style.duration(180) }
              }

              width: day.width
              height: Math.max(rowTitle.implicitHeight, joinButton.visible ? joinButton.height : 0) + Style.space(5) * 2
              radius: Style.cornerRadius
              color: rowMouse.containsMouse ? Style.hoverFillFor(root.foreground, Commons.Color.accent) : "transparent"

              MouseArea {
                id: rowMouse
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onClicked: root.itemSelected(row.modelData)
              }

              Text {
                id: rowTime
                anchors.left: parent.left
                anchors.leftMargin: Style.space(6)
                anchors.top: rowTitle.top
                width: Style.space(64)
                text: root.timeLabel(row.modelData)
                elide: Text.ElideRight
                color: Util.alpha(root.foreground, 0.55)
                font.family: root.fontFamily
                font.pixelSize: Style.font.bodySmall
              }

              Rectangle {
                id: rowDot
                anchors.left: rowTime.right
                anchors.leftMargin: Style.space(4)
                anchors.top: rowTitle.top
                anchors.topMargin: Style.space(4)
                width: Style.space(6)
                height: width
                radius: width / 2
                color: row.modelData.color || root.foreground
              }

              Text {
                id: rowTitle
                anchors.left: rowDot.right
                anchors.right: joinButton.visible ? joinButton.left : parent.right
                anchors.leftMargin: Style.space(8)
                anchors.rightMargin: Style.space(6)
                anchors.verticalCenter: parent.verticalCenter
                textFormat: Text.PlainText
                text: row.modelData.displayTitle || root.tr("common.noTitle")
                wrapMode: Text.Wrap
                maximumLineCount: 2
                elide: Text.ElideRight
                color: row.modelData.kind === "deadline" ? Commons.Color.urgent : root.foreground
                font.family: root.fontFamily
                font.pixelSize: Style.font.bodySmall
              }

              PanelActionButton {
                id: joinButton
                visible: row.meetingUrl !== ""
                anchors.right: parent.right
                anchors.rightMargin: Style.space(4)
                anchors.verticalCenter: parent.verticalCenter
                iconText: "󰕧"
                tooltipText: root.tr("agenda.openHost", [Model.meetingHost(row.meetingUrl) || row.modelData.displayTitle || ""])
                foreground: Commons.Color.accent
                fontFamily: root.fontFamily
                onClicked: root.joinRequested(row.modelData)
              }
            }
          }
        }
      }

      // A count alone says nothing about what is hidden, so it opens the
      // rest of the day in place, and folds it back.
      Button {
        visible: day.modelData.more > 0
        text: day.expanded
          ? "▴ " + root.tr("agenda.showLess")
          : "▾ " + Strings.trn(root.language, "agenda.more", day.modelData.more)
        foreground: Util.alpha(root.foreground, 0.5)
        fontFamily: root.fontFamily
        fontSize: Style.font.caption
        horizontalPadding: Style.space(6)
        verticalPadding: Style.space(2)
        x: Style.space(66) - Style.space(6)
        onClicked: root.toggleDay(day.modelData.key)
      }
    }
  }
}
