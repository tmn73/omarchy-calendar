import QtQuick
import qs.Commons
import qs.Commons as Commons
import qs.Ui

// One calendar in Settings: its colour, its name, how many events it holds,
// then two switches. "Panel" shows or hides the calendar everywhere. "Bar"
// lets the bar announce it: countdowns, Now, reminders and the join click.
// A calendar hidden from the panel is out of the bar too, so its Bar switch
// shows off, faded, and takes no click. It is not disabled: a disabled
// control under the pointer can keep its hover fill.
Item {
  id: row

  property color foreground: Commons.Color.foreground
  property string fontFamily: Style.font.family
  property string label: ""
  property color swatch: "transparent"
  property string note: ""
  property bool shown: true
  property bool announced: true
  property int switchHeight: Style.space(18)

  signal panelToggled()
  signal barToggled()

  readonly property color muted: Qt.rgba(foreground.r, foreground.g, foreground.b, 0.68)
  readonly property color faint: Qt.rgba(foreground.r, foreground.g, foreground.b, 0.50)

  width: parent ? parent.width : 0
  // Sized on the track, not on the switch: an interactive switch keeps room
  // around it for its hover ring, and counting that room made each row
  // taller than the other rows in Settings. The ring draws over the gap.
  height: Math.max(name.implicitHeight, row.switchHeight) + Style.space(6)

  Rectangle {
    id: swatchDot
    visible: row.swatch.a > 0
    anchors.left: parent.left
    anchors.leftMargin: Style.space(4)
    anchors.verticalCenter: parent.verticalCenter
    width: Style.space(7)
    height: width
    radius: width / 2
    color: row.shown ? row.swatch : "transparent"
    border.width: Style.spacing.hairline
    border.color: row.swatch
  }

  Text {
    id: name
    anchors.left: swatchDot.visible ? swatchDot.right : parent.left
    anchors.leftMargin: Style.space(swatchDot.visible ? 7 : 4)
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
    anchors.right: barSwitch.left
    anchors.rightMargin: Style.space(4)
    anchors.verticalCenter: parent.verticalCenter
    checked: row.shown
    trackHeight: row.switchHeight
    foreground: row.foreground
    onToggled: row.panelToggled()
  }

  ToggleSwitch {
    id: barSwitch
    anchors.right: parent.right
    anchors.rightMargin: Style.space(4)
    anchors.verticalCenter: parent.verticalCenter
    checked: row.shown && row.announced
    busy: !row.shown
    opacity: row.shown ? 1 : 0.4
    trackHeight: row.switchHeight
    foreground: row.foreground
    onToggled: row.barToggled()
  }
}
