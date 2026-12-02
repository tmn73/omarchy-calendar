import QtQuick
import qs.Commons
import qs.Commons as Commons
import qs.Ui

import "Strings.js" as Strings

// The General section of Settings: the language, the first day of the week,
// and the state of the Google account: whether the panel may write, and
// whether the sync runs.
Column {
  id: root

  property color foreground: Commons.Color.foreground
  property string fontFamily: Style.font.family
  // The resolved display language ("en" | "pt").
  property string language: "en"
  // The stored setting ("auto" | "en" | "pt"), not the resolved language.
  property string languageSetting: "auto"
  property bool weekStartsMonday: true
  property bool showLunarDates: false
  property string lunarCalendar: "vietnamese"

  // True when the events file lists a calendar the panel may write to.
  property bool canWrite: false
  property bool writeSetupCopied: false
  property string syncState: "missing"
  property string setupCommand: ""
  property bool setupCommandCopied: false
  property int eventCount: 0
  property string sourceLabel: ""
  property string syncedAt: ""
  // [{ email, primary }]: Google accounts the last sync could not read. The
  // sync goes on without them, so "Last sync" alone would look healthy.
  property var failedAccounts: []

  signal languagePicked(string value)
  signal weekStartToggled()
  signal lunarDatesToggled()
  signal lunarCalendarPicked(string value)
  signal writeSetupCopyRequested()
  signal setupCommandCopyRequested()

  readonly property color faint: Qt.rgba(foreground.r, foreground.g, foreground.b, 0.50)

  function tr(key, args) {
    return Strings.tr(root.language, key, args)
  }

  spacing: Style.space(8)

  ChoiceGroup {
    foreground: root.foreground
    fontFamily: root.fontFamily
    label: root.tr("settings.language")
    hint: root.tr("settings.languageHint")
    options: Strings.languageOptions(root.language)
    value: root.languageSetting
    onChosen: function(value) { root.languagePicked(value) }
  }

  Item { width: 1; height: Style.space(8) }

  ToggleRow {
    foreground: root.foreground
    fontFamily: root.fontFamily
    label: root.tr("settings.weekMonday")
    hint: root.tr("settings.weekMondayHint")
    checked: root.weekStartsMonday
    onActivated: root.weekStartToggled()
  }

  Item { width: 1; height: Style.space(8) }

  ToggleRow {
    foreground: root.foreground
    fontFamily: root.fontFamily
    label: root.tr("settings.lunarDates")
    hint: root.tr("settings.lunarDatesHint")
    checked: root.showLunarDates
    onActivated: root.lunarDatesToggled()
  }

  Dropdown {
    id: lunarCalendarDropdown
    width: parent.width
    foreground: root.foreground
    fontFamily: root.fontFamily
    label: root.tr("settings.lunarCalendar")
    options: [
      { value: "vietnamese", label: root.tr("lunar.vietnamese") },
      { value: "chinese", label: root.tr("lunar.chinese") },
      { value: "korean", label: root.tr("lunar.korean") }
    ]
    value: root.lunarCalendar
    enabled: root.showLunarDates
    opacity: enabled ? 1 : 0.4
    onEnabledChanged: if (!enabled && popupOpen) close()
    onChanged: function(value) {
      if (root.showLunarDates) root.lunarCalendarPicked(value)
      // Dropdown assigns value on selection; restore the stored-setting binding.
      lunarCalendarDropdown.value = Qt.binding(function() { return root.lunarCalendar })
    }
  }

  Item { width: 1; height: Style.space(8) }

  SettingsCaption {
    foreground: root.foreground
    fontFamily: root.fontFamily
    text: root.tr("settings.account")
  }

  // The panel cannot turn writing on by itself: it needs a Google sign-in
  // in a terminal. So the row shows the state and hands over the command.
  ToggleRow {
    foreground: root.foreground
    fontFamily: root.fontFamily
    label: root.tr("settings.write")
    hint: root.tr(root.canWrite
      ? "settings.writeOn"
      : root.writeSetupCopied ? "settings.writeCopied" : "settings.writeOff")
    checked: root.canWrite
    onActivated: if (!root.canWrite) root.writeSetupCopyRequested()
  }

  Column {
    width: parent.width
    leftPadding: Style.space(4)
    spacing: Style.space(1)

    Text {
      text: root.tr("settings.sync")
      color: root.foreground
      font.family: root.fontFamily
      font.pixelSize: Style.font.bodySmall
    }

    Text {
      readonly property bool missing: root.syncState === "missing"

      width: parent.width - parent.leftPadding
      // Concatenates sourceLabel, which is whatever wrote the events file.
      textFormat: Text.PlainText
      wrapMode: Text.WordWrap
      color: missing && syncHover.hovered ? root.foreground : root.faint
      font.family: root.fontFamily
      font.pixelSize: Style.font.caption
      text: {
        if (missing)
          return root.tr(root.setupCommandCopied ? "sync.copied" : "settings.syncMissing", [root.setupCommand])
        if (root.syncState === "version") return root.tr("settings.syncVersion")

        var lines = [Strings.trn(root.language, "settings.syncEvents", root.eventCount, [root.eventCount, root.sourceLabel])]
        lines.push(root.syncState === "stale"
          ? root.tr("settings.syncStale")
          : root.tr("settings.syncLast", [root.syncedAt]))
        var failed = root.failedAccounts || []
        for (var i = 0; i < failed.length; i++) {
          var email = String(failed[i].email || "")
          if (failed[i].primary === true)
            lines.push(email ? root.tr("settings.syncPrimaryFailed", [email]) : root.tr("settings.syncFirstAccountFailed"))
          else
            lines.push(root.tr("settings.syncAccountFailed", [email]))
        }
        return lines.join("\n")
      }

      HoverHandler {
        id: syncHover
        enabled: parent.missing
        cursorShape: Qt.PointingHandCursor
      }

      TapHandler {
        enabled: parent.missing
        onTapped: root.setupCommandCopyRequested()
      }
    }
  }
}
