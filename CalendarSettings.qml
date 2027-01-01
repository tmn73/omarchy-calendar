import QtQuick
import qs.Commons
import qs.Commons as Commons
import qs.Ui

import "Model.js" as Model
import "Strings.js" as Strings

// The Calendars section of Settings: one row per calendar, with how many
// events it holds and two switches, Panel and Bar, then the kinds of events
// that stay out by default. A calendar off in Panel disappears from the panel
// and the bar alike. A calendar off in Bar stays in the panel's agenda and
// the month, but the bar and the Next up card do not announce it.
Column {
  id: root

  property color foreground: Commons.Color.foreground
  property string fontFamily: Style.font.family
  property string language: "en"
  property var calendars: []
  property var hiddenCalendars: []
  property var quietCalendars: []
  // { calendarId: number of events }
  property var counts: ({})
  property bool showWorkingLocation: false
  property bool hideDeclined: false
  property string activeColorCalendarId: ""

  signal calendarToggled(string calendarId)
  signal quietToggled(string calendarId)
  signal colorPickerRequested(var calendar, var anchorItem)
  signal workingLocationToggled()
  signal hideDeclinedToggled()

  readonly property int switchHeight: Style.space(18)
  // Shown in the panel but kept out of the bar. A hidden calendar is out of
  // both, so it does not count here.
  readonly property int quietCount: calendars.filter(function(calendar) {
    return !Model.hasCalendar(hiddenCalendars, calendar.id)
      && Model.hasCalendar(quietCalendars, calendar.id)
  }).length

  readonly property int hiddenCount: calendars.filter(function(calendar) {
    return Model.hasCalendar(hiddenCalendars, calendar.id)
  }).length

  function captionNote() {
    var parts = [String(calendars.length)]
    if (hiddenCount > 0) parts.push(Strings.trn(language, "settings.hiddenCalendars", hiddenCount))
    if (quietCount > 0) parts.push(Strings.trn(language, "settings.quietCalendars", quietCount))
    return parts.join(" · ")
  }

  function tr(key, args) {
    return Strings.tr(root.language, key, args)
  }

  spacing: Style.space(8)

  GoogleAccountSettings {
    width: parent.width
    active: root.visible
    foreground: root.foreground
    fontFamily: root.fontFamily
    language: root.language
  }

  SettingsCaption {
    foreground: root.foreground
    fontFamily: root.fontFamily
    text: root.tr("settings.calendarsShown")
    note: root.captionNote()
  }

  Text {
    visible: root.calendars.length === 0
    width: parent.width
    text: root.tr("settings.noCalendars")
    color: Qt.rgba(root.foreground.r, root.foreground.g, root.foreground.b, 0.50)
    font.family: root.fontFamily
    font.pixelSize: Style.font.caption
    wrapMode: Text.WordWrap
  }

  Text {
    visible: root.calendars.length > 0
    width: parent.width
    text: root.tr("settings.barColumnHint")
    color: Qt.rgba(root.foreground.r, root.foreground.g, root.foreground.b, 0.50)
    font.family: root.fontFamily
    font.pixelSize: Style.font.caption
    wrapMode: Text.WordWrap
  }

  // The column titles, each centred over its switch in the rows below.
  Item {
    visible: root.calendars.length > 0
    width: parent.width
    height: barTitle.implicitHeight

    ToggleSwitch {
      id: sizer
      visible: false
      trackHeight: root.switchHeight
    }

    Text {
      id: barTitle
      anchors.right: parent.right
      anchors.rightMargin: Style.space(4)
      width: sizer.implicitWidth
      horizontalAlignment: Text.AlignHCenter
      text: root.tr("settings.columnBar")
      color: Qt.rgba(root.foreground.r, root.foreground.g, root.foreground.b, 0.55)
      font.family: root.fontFamily
      font.pixelSize: Style.font.caption
    }

    Text {
      anchors.right: barTitle.left
      anchors.rightMargin: Style.space(4)
      width: sizer.implicitWidth
      horizontalAlignment: Text.AlignHCenter
      text: root.tr("settings.columnPanel")
      color: Qt.rgba(root.foreground.r, root.foreground.g, root.foreground.b, 0.55)
      font.family: root.fontFamily
      font.pixelSize: Style.font.caption
    }
  }

  Repeater {
    model: root.calendars

    CalendarRow {
      required property var modelData

      foreground: root.foreground
      fontFamily: root.fontFamily
      switchHeight: root.switchHeight
      label: modelData.name
      swatch: modelData.color
      note: String(root.counts[modelData.id] || 0)
      shown: !Model.hasCalendar(root.hiddenCalendars, modelData.id)
      quiet: Model.hasCalendar(root.quietCalendars, modelData.id)
      pickerOpen: root.activeColorCalendarId === modelData.id
      colorTooltip: root.tr("settings.pickCalendarColor")
      onPanelToggled: root.calendarToggled(modelData.id)
      onBarToggled: root.quietToggled(modelData.id)
      onColorClicked: function(anchorItem) { root.colorPickerRequested(modelData, anchorItem) }
    }
  }

  Item { width: 1; height: Style.space(8) }

  SettingsCaption {
    foreground: root.foreground
    fontFamily: root.fontFamily
    text: root.tr("settings.alsoShow")
  }

  ToggleRow {
    foreground: root.foreground
    fontFamily: root.fontFamily
    label: root.tr("settings.workingLocation")
    hint: root.tr("settings.workingLocationHint")
    checked: root.showWorkingLocation
    onActivated: root.workingLocationToggled()
  }

  ToggleRow {
    // Every row here reads "on means shown". Phrasing this one as "Hide ..."
    // inverted that and made the page contradict itself.
    foreground: root.foreground
    fontFamily: root.fontFamily
    label: root.tr("settings.declined")
    hint: root.tr("settings.declinedHint")
    checked: !root.hideDeclined
    onActivated: root.hideDeclinedToggled()
  }
}
