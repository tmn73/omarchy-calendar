import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import qs.Commons
import qs.Commons as Commons
import qs.Ui

// The month grid's tooltip for one day, and the week view's for the all-day
// events behind "+N": a heading, then the events in their calendar colors.
// All-day events are tinted bars, timed events a dot, a start time and a
// title. What already ended is faded, what runs now is bold. It keeps
// PanelToolTip's frame, but PanelToolTip only shows plain text.
// The list scrolls past eight rows, so the tooltip stays open while hovered:
// `cardHovered` lets the day cell or the week view's "+N" keep it up when
// the mouse moves onto it.
// It is a Popup, not a ToolTip: ToolTip turns hover off on its own frame
// (QTBUG-63644), so it could never tell that the mouse is on it.
//
// `preview` is { heading, rows, more, moreText, timeSample }, where each row
// is { title, allDay, time, color, past, current, struck }, already formatted.
// A struck row is a finished task or a declined event, shown as the agenda
// shows them: faded and crossed out.
Popup {
  id: root

  // Set by the day cell or "+N"; the tooltip opens after a short delay, like a
  // ToolTip, and closes at once.
  property bool show: false
  property var preview: null
  // Chosen when it opens: below the cell, or above it when the window ends
  // first. Pushed back inside the window, it would cover the cell and take
  // its click.
  property bool above: false
  property string fontFamily: Style.font.family

  readonly property color foreground: Commons.Color.tooltip.text
  readonly property var borderSpec: Border.localOrSurfaceSpec("tooltip", "border", Commons.Color.tooltip.border, Commons.Color.tooltip.border, Style.normalBorderWidth)
  readonly property int titleWidth: Style.space(260)
  readonly property int rowHeight: Style.space(20)
  readonly property int rowSpacing: Style.space(3)
  readonly property int visibleRows: 8
  readonly property bool cardHovered: cardHover.hovered

  padding: 0
  margins: Style.space(4)
  x: Math.round((parent ? parent.width : 0) / 2 - width / 2)
  y: !parent ? 0 : above ? -height - Style.space(2) : parent.height + Style.space(2)
  closePolicy: Popup.NoAutoClose
  focus: false
  modal: false

  onShowChanged: {
    if (show) openTimer.restart()
    else {
      openTimer.stop()
      root.close()
    }
  }

  Timer {
    id: openTimer
    interval: 300
    onTriggered: {
      var cellTop = root.parent.mapToItem(null, 0, 0).y
      var roomBelow = root.parent.Window.height - (cellTop + root.parent.height)
      root.above = root.height + Style.space(2) + root.margins > roomBelow && cellTop > roomBelow
      root.open()
    }
  }

  background: BorderSurface {
    color: Commons.Color.tooltip.background
    borderSpec: root.borderSpec
    radius: Style.cornerRadius
  }

  component Caption: Text {
    textFormat: Text.PlainText
    color: root.foreground
    font.family: root.fontFamily
    font.pixelSize: Style.font.caption
  }

  contentItem: Item {
    readonly property int padX: Style.space(10)
    readonly property int padY: Style.space(8)

    implicitWidth: layout.implicitWidth + Border.left(root.borderSpec) + Border.right(root.borderSpec) + 2 * padX
    implicitHeight: layout.implicitHeight + Border.top(root.borderSpec) + Border.bottom(root.borderSpec) + 2 * padY

    HoverHandler { id: cardHover }

    TextMetrics {
      id: timeMetrics
      font.family: root.fontFamily
      font.pixelSize: Style.font.caption
      text: root.preview ? root.preview.timeSample : ""
    }

    ColumnLayout {
      id: layout
      anchors.fill: parent
      anchors.leftMargin: Border.left(root.borderSpec) + parent.padX
      anchors.rightMargin: Border.right(root.borderSpec) + parent.padX
      anchors.topMargin: Border.top(root.borderSpec) + parent.padY
      anchors.bottomMargin: Border.bottom(root.borderSpec) + parent.padY
      spacing: root.rowSpacing

      Caption {
        Layout.bottomMargin: Style.space(3)
        text: root.preview ? root.preview.heading.toUpperCase() : ""
        opacity: 0.60
        font.letterSpacing: 1
        font.bold: true
      }

      Item {
        Layout.fillWidth: true
        implicitWidth: rowsColumn.implicitWidth
        implicitHeight: Math.min(rowsColumn.implicitHeight, root.visibleRows * (root.rowHeight + root.rowSpacing) - root.rowSpacing)

        Flickable {
          id: list
          anchors.fill: parent
          contentWidth: width
          contentHeight: rowsColumn.implicitHeight
          clip: true
          boundsBehavior: Flickable.StopAtBounds

          ColumnLayout {
            id: rowsColumn
            width: list.width
            spacing: root.rowSpacing

            Repeater {
              model: root.preview ? root.preview.rows : []

              Item {
                id: row
                required property var modelData
                readonly property color tint: modelData.color || Commons.Color.accent

                Layout.fillWidth: true
                implicitWidth: rowContent.implicitWidth
                implicitHeight: root.rowHeight
                opacity: modelData.past || modelData.struck ? 0.45 : 1

                Rectangle {
                  visible: row.modelData.allDay
                  anchors.fill: parent
                  radius: Style.cornerRadius
                  clip: true
                  color: Util.alpha(row.tint, 0.30)

                  Rectangle {
                    width: Style.space(3)
                    height: parent.height
                    color: row.tint
                  }
                }

                Row {
                  id: rowContent
                  anchors.verticalCenter: parent.verticalCenter
                  leftPadding: row.modelData.allDay ? Style.space(9) : 0
                  rightPadding: row.modelData.allDay ? Style.space(8) : 0
                  spacing: Style.space(8)

                  Rectangle {
                    visible: !row.modelData.allDay
                    anchors.verticalCenter: parent.verticalCenter
                    width: Style.space(7)
                    height: width
                    radius: width / 2
                    color: row.tint
                  }

                  Caption {
                    visible: !row.modelData.allDay
                    width: timeMetrics.advanceWidth
                    text: row.modelData.time
                    opacity: 0.65
                  }

                  Caption {
                    width: Math.min(implicitWidth, root.titleWidth)
                    elide: Text.ElideRight
                    text: row.modelData.title
                    font.bold: row.modelData.current && !row.modelData.struck
                    font.strikeout: row.modelData.struck
                  }
                }
              }
            }
          }
        }

        // A fade over the last row while more of the list is below it.
        Rectangle {
          anchors.left: parent.left
          anchors.right: parent.right
          anchors.bottom: parent.bottom
          height: Style.space(18)
          visible: !list.atYEnd
          gradient: Gradient {
            GradientStop { position: 0; color: Util.alpha(Commons.Color.tooltip.background, 0) }
            GradientStop { position: 1; color: Commons.Color.tooltip.background }
          }
        }
      }

      Caption {
        visible: root.preview !== null && root.preview.more > 0
        Layout.topMargin: Style.space(2)
        text: root.preview ? root.preview.moreText : ""
        opacity: 0.60
      }
    }
  }
}
