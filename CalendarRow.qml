import QtQuick
import qs.Commons
import qs.Commons as Commons
import qs.Ui

// One calendar in Settings: its colour, its name, how many events it holds,
// then two switches. "Panel" shows or hides the calendar everywhere. "Bar"
// lets the bar announce it: countdowns, Now, reminders and the join click,
// plus the panel's Next up card.
// A calendar hidden from the panel is out of the bar too, so its Bar switch
// shows off, faded, and takes no click, hover ring or hand cursor.
Item {
  id: row

  property color foreground: Commons.Color.foreground
  property string fontFamily: Style.font.family
  property string label: ""
  property color swatch: "transparent"
  property string note: ""
  property bool shown: true
  // Bar off in Settings: kept in the panel, not announced by the bar.
  property bool quiet: false
  property int switchHeight: Style.space(18)
  property bool pickerOpen: false
  property string colorTooltip: ""

  signal panelToggled()
  signal barToggled()
  signal colorClicked(var anchorItem)

  readonly property color muted: Qt.rgba(foreground.r, foreground.g, foreground.b, 0.68)
  readonly property color faint: Qt.rgba(foreground.r, foreground.g, foreground.b, 0.50)

  width: parent ? parent.width : 0
  // Sized on the track, not on the switch: an interactive switch keeps room
  // around it for its hover ring, and counting that room made each row
  // taller than the other rows in Settings. The ring draws over the gap.
  height: Math.max(name.implicitHeight, row.switchHeight, swatchButton.height) + Style.space(6)

  Rectangle {
    id: swatchButton
    anchors.left: parent.left
    anchors.verticalCenter: parent.verticalCenter
    width: Style.space(20)
    height: width
    radius: Style.cornerRadius
    color: row.pickerOpen
      ? Style.selectedFillFor(row.foreground, Commons.Color.accent)
      : swatchHover.hovered
        ? Style.hoverFillFor(row.foreground, Commons.Color.accent)
        : "transparent"

    readonly property color dotColor: row.swatch.a > 0 ? row.swatch : row.foreground

    Rectangle {
      id: swatchDot
      anchors.centerIn: parent
      width: Style.space(10)
      height: width
      radius: width / 2
      color: row.shown ? swatchButton.dotColor : "transparent"
      border.width: row.shown ? Style.spacing.hairline : Style.space(1.5)
      border.color: row.shown ? Util.alpha(row.foreground, 0.25) : swatchButton.dotColor
    }

    HoverHandler {
      id: swatchHover
      cursorShape: Qt.PointingHandCursor
    }

    TapHandler {
      onTapped: row.colorClicked(swatchButton)
    }

    PanelToolTip {
      visible: swatchHover.hovered && !row.pickerOpen && row.colorTooltip !== ""
      text: row.colorTooltip
      fontFamily: row.fontFamily
    }
  }

  Text {
    id: name
    anchors.left: swatchButton.right
    anchors.leftMargin: Style.space(6)
    anchors.right: noteText.left
    anchors.rightMargin: Style.space(8)
    anchors.verticalCenter: parent.verticalCenter
    // Calendar names come from the events file, so a shared calendar or a
    // third-party writer chooses this string, not the plugin.
    textFormat: Text.PlainText
    text: row.label
    color: row.shown ? row.foreground : row.muted
    font.family: row.fontFamily
    font.pixelSize: Style.font.bodySmall
    elide: Text.ElideRight
  }

  Text {
    id: noteText
    anchors.right: panelSwitch.left
    anchors.rightMargin: row.note !== "" ? Style.space(8) : 0
    anchors.verticalCenter: parent.verticalCenter
    text: row.note
    color: row.faint
    font.family: row.fontFamily
    font.pixelSize: Style.font.caption
  }

  ToggleSwitch {
    id: panelSwitch
    anchors.right: barSlot.left
    anchors.rightMargin: Style.space(4)
    anchors.verticalCenter: parent.verticalCenter
    checked: row.shown
    trackHeight: row.switchHeight
    foreground: row.foreground
    onToggled: row.panelToggled()
  }

  // A switch that takes no click also drops the room kept for its hover
  // ring and gets narrower. This slot keeps the interactive width, so the
  // column stays under its title either way.
  Item {
    id: barSlot
    anchors.right: parent.right
    anchors.rightMargin: Style.space(4)
    anchors.verticalCenter: parent.verticalCenter
    width: panelSwitch.implicitWidth
    height: panelSwitch.implicitHeight

    ToggleSwitch {
      anchors.centerIn: parent
      checked: row.shown && !row.quiet
      interactive: row.shown
      opacity: row.shown ? 1 : 0.4
      trackHeight: row.switchHeight
      foreground: row.foreground
      onToggled: row.barToggled()
    }
  }
}
