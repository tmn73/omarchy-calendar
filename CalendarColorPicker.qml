import QtQuick
import qs.Commons
import qs.Commons as Commons
import qs.Ui

import "Model.js" as Model
import "Strings.js" as Strings

// Popover for a calendar's dot colour: theme presets, SV/hue pickers and hex.
// Emits commit: false while dragging so the caller waits for release to save.
Item {
  id: root

  property bool opened: false
  property string calendarId: ""
  property string calendarName: ""
  property string colorSpec: ""
  property string defaultColor: ""
  property var themePalette: ({})
  property color foreground: Commons.Color.foreground
  property string fontFamily: Style.font.family
  property string language: "en"
  property real anchorX: 0
  property real anchorY: 0
  property real anchorWidth: Style.space(20)
  property real anchorHeight: 0

  signal colorPicked(string calendarId, string spec, bool commit)
  signal colorReset(string calendarId)
  signal editingFinished()

  property real hue: 0
  property real sat: 0
  property real val: 0.5
  property string previewHex: root.foregroundHex()
  property bool dirty: false
  property bool syncingText: false
  property bool suppressBlurCommit: false
  property bool hexInvalid: false
  property string hoveredPresetKey: ""

  readonly property bool hasOverride: root.colorSpec !== ""
  readonly property string activeThemeKey: root.colorSpec.indexOf("theme:") === 0 ? root.colorSpec.substring(6) : ""
  readonly property bool dragging: svMouse.pressed || hueMouse.pressed
  readonly property bool hexFocused: hexField.activeFocus
  readonly property color faint: Qt.rgba(root.foreground.r, root.foreground.g, root.foreground.b, 0.50)

  anchors.fill: parent
  visible: opened || card.opacity > 0
  z: 50

  function tr(key, args) {
    return Strings.tr(root.language, key, args)
  }

  function presetLabel(key) {
    return root.tr("color.preset." + key)
  }

  function foregroundHex() {
    var c = root.foreground
    var toHex = function(v) {
      var n = Math.max(0, Math.min(255, Math.round(v * 255)))
      return (n < 16 ? "0" : "") + n.toString(16)
    }
    return "#" + toHex(c.r) + toHex(c.g) + toHex(c.b)
  }

  function setHexText(hex) {
    root.syncingText = true
    hexField.text = hex
    root.syncingText = false
    root.hexInvalid = false
  }

  function presetHex(key) {
    if (root.themePalette && root.themePalette[key]) return Model.normalizeHexColor(root.themePalette[key], true)
    if (root.themePalette && root.themePalette.accent) return Model.normalizeHexColor(root.themePalette.accent, true)
    return root.foregroundHex()
  }

  function syncFromHex(hex) {
    var normalized = Model.normalizeHexColor(hex, true) || root.foregroundHex()
    var hsv = Model.hexToHsv(normalized)
    root.hue = hsv.h
    root.sat = hsv.s
    root.val = hsv.v
    root.previewHex = normalized
    root.setHexText(normalized)
  }

  function openFor(cal, ax, ay, aw, ah) {
    var item = cal || {}
    var w = ah === undefined ? Style.space(20) : aw
    var h = ah === undefined ? aw : ah
    root.calendarId = String(item.id || "")
    root.calendarName = String(item.name || item.id || "")
    root.colorSpec = Model.normalizeCalendarColorSpec(item.colorSpec)
    root.defaultColor = Model.normalizeHexColor(item.defaultColor || "", true)
    root.anchorX = ax
    root.anchorY = ay
    root.anchorWidth = Number(w) > 0 ? Number(w) : Style.space(20)
    root.anchorHeight = Number(h) >= 0 ? Number(h) : 0
    root.dirty = false
    root.hoveredPresetKey = ""
    root.syncFromHex(item.color || item.defaultColor || root.presetHex("accent"))
    root.opened = true
  }

  function close(cancelEdit) {
    if (!root.opened) return
    var hadFocus = hexField.activeFocus
    if (!cancelEdit && hadFocus) {
      root.commitHexText(false)
    }
    if (root.dirty) {
      root.colorPicked(root.calendarId, root.previewHex, true)
      root.dirty = false
    }
    root.opened = false
    if (hadFocus) {
      root.suppressBlurCommit = true
      hexField.focus = false
      root.suppressBlurCommit = false
      root.editingFinished()
    }
    root.hoveredPresetKey = ""
  }

  function pickSv(mx, my, commit) {
    var w = Math.max(1, svBox.width)
    var h = Math.max(1, svBox.height)
    root.sat = Math.max(0, Math.min(1, mx / w))
    root.val = Math.max(0, Math.min(1, 1 - my / h))
    var hex = Model.hsvToHex(root.hue, root.sat, root.val)
    root.previewHex = hex
    root.colorSpec = hex
    root.setHexText(hex)
    root.dirty = !commit
    root.colorPicked(root.calendarId, hex, commit)
  }

  function pickHue(mx, commit) {
    var span = Math.max(1, hueRow.width - hueThumb.width)
    var ratio = (mx - hueThumb.width / 2) / span
    root.hue = Math.max(0, Math.min(0.9999, ratio))
    var hex = Model.hsvToHex(root.hue, root.sat, root.val)
    root.previewHex = hex
    root.colorSpec = hex
    root.setHexText(hex)
    root.dirty = !commit
    root.colorPicked(root.calendarId, hex, commit)
  }

  function commitHexText(closeOnValid) {
    var full = Model.normalizeHexColor(hexField.text, true)
    if (!full) {
      root.hexInvalid = true
      return false
    }
    // Untouched text is not a choice: saving it would pin a theme colour or undo a reset.
    if (full === root.previewHex && !root.dirty) {
      root.setHexText(full)
      if (closeOnValid) root.close(true)
      return true
    }
    root.syncFromHex(full)
    root.colorSpec = full
    root.dirty = false
    root.colorPicked(root.calendarId, full, true)
    if (closeOnValid) root.close(true)
    return true
  }

  onThemePaletteChanged: {
    if (root.opened && root.activeThemeKey !== "" && !root.dirty) {
      var next = root.themePalette && root.themePalette[root.activeThemeKey]
      if (next) root.syncFromHex(next)
    }
  }

  MouseArea {
    anchors.fill: parent
    enabled: root.opened
    acceptedButtons: Qt.LeftButton | Qt.RightButton | Qt.MiddleButton
    onPressed: root.close()
    onWheel: function(wheel) { wheel.accepted = true }
  }

  BorderSurface {
    id: card

    readonly property real pad: Style.space(8)
    readonly property real gap: Style.space(4)
    readonly property real belowY: root.anchorY + root.anchorHeight + gap
    readonly property real aboveY: root.anchorY - height - gap
    readonly property bool fitsBelow: belowY + height <= root.height - pad
    readonly property bool fitsAbove: aboveY >= pad

    width: Style.space(256)
    height: cardCol.implicitHeight + Style.space(20)
    x: (fitsBelow || fitsAbove)
      ? Math.max(pad, Math.min(root.width - width - pad, root.anchorX))
      : Math.max(pad, Math.min(root.width - width - pad, root.anchorX + root.anchorWidth + Style.space(6)))
    y: fitsBelow
      ? belowY
      : fitsAbove
        ? aboveY
        : Math.max(pad, Math.min(Math.max(pad, root.height - height - pad), root.anchorY - Style.space(8)))

    color: Commons.Color.popups.background
    borderSpec: Border.localOrSurfaceSpec("popups", "border", Commons.Color.popups.border,
                                          Commons.Color.popups.border, Style.normalBorderWidth)
    radius: Style.cornerRadius

    opacity: root.opened ? 1 : 0
    scale: root.opened ? 1 : 0.96
    transformOrigin: card.fitsBelow ? Item.TopLeft : card.fitsAbove ? Item.BottomLeft : Item.Left

    Behavior on opacity {
      NumberAnimation {
        duration: Style.duration(root.opened ? 150 : 100)
        easing.type: Easing.Bezier
        easing.bezierCurve: Style.easeOut
      }
    }

    Behavior on scale {
      NumberAnimation {
        duration: Style.duration(root.opened ? 150 : 100)
        easing.type: Easing.Bezier
        easing.bezierCurve: Style.easeOut
      }
    }

    // Stops clicks inside from reaching the dismiss backdrop.
    MouseArea {
      anchors.fill: parent
      hoverEnabled: true
      acceptedButtons: Qt.LeftButton | Qt.RightButton | Qt.MiddleButton
      onWheel: function(wheel) { wheel.accepted = true }
    }

    Column {
      id: cardCol
      anchors.fill: parent
      anchors.margins: Style.space(10)
      spacing: Style.space(10)

      Item {
        width: parent.width
        height: Math.max(headerName.implicitHeight, resetButton.height)

        Rectangle {
          id: previewDot
          anchors.left: parent.left
          anchors.verticalCenter: parent.verticalCenter
          width: Style.space(10)
          height: width
          radius: width / 2
          color: root.previewHex
          border.width: Style.spacing.hairline
          border.color: Util.alpha(root.foreground, 0.22)
        }

        Text {
          id: headerName
          anchors.left: previewDot.right
          anchors.leftMargin: Style.space(7)
          anchors.right: resetButton.visible ? resetButton.left : parent.right
          anchors.rightMargin: resetButton.visible ? Style.space(6) : 0
          anchors.verticalCenter: parent.verticalCenter
          textFormat: Text.PlainText
          text: root.calendarName
          color: root.foreground
          font.family: root.fontFamily
          font.pixelSize: Style.font.bodySmall
          font.bold: true
          elide: Text.ElideRight
        }

        Rectangle {
          id: resetButton
          visible: root.hasOverride
          anchors.right: parent.right
          anchors.verticalCenter: parent.verticalCenter
          height: Style.space(20)
          width: resetRow.implicitWidth + Style.space(10)
          radius: height / 2
          color: resetMouse.containsMouse
            ? Style.hoverFillFor(root.foreground, Commons.Color.accent)
            : Util.alpha(root.foreground, 0.06)
          border.width: Style.spacing.hairline
          border.color: Util.alpha(root.foreground, 0.14)

          Row {
            id: resetRow
            anchors.centerIn: parent
            spacing: Style.space(4)

            Rectangle {
              visible: root.defaultColor !== ""
              anchors.verticalCenter: parent.verticalCenter
              width: Style.space(7)
              height: width
              radius: width / 2
              color: root.defaultColor || "transparent"
              border.width: Style.spacing.hairline
              border.color: Util.alpha(root.foreground, 0.25)
            }

            Text {
              anchors.verticalCenter: parent.verticalCenter
              text: root.tr("color.reset")
              color: root.foreground
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
            }
          }

          MouseArea {
            id: resetMouse
            anchors.fill: parent
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            onClicked: {
              root.colorSpec = ""
              root.dirty = false
              root.syncFromHex(root.defaultColor || root.foregroundHex())
              root.colorReset(root.calendarId)
            }
          }

          PanelToolTip {
            visible: resetMouse.containsMouse
            text: root.tr("color.resetTip")
            fontFamily: root.fontFamily
          }
        }
      }

      Column {
        width: parent.width
        spacing: Style.space(6)

        Item {
          width: parent.width
          height: presetCaption.implicitHeight

          Text {
            id: presetCaption
            anchors.left: parent.left
            anchors.verticalCenter: parent.verticalCenter
            text: root.tr("color.themePresets").toUpperCase()
            color: root.faint
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
            font.bold: true
            font.letterSpacing: 0.8
          }

          Text {
            anchors.right: parent.right
            anchors.left: presetCaption.right
            anchors.leftMargin: Style.space(6)
            anchors.verticalCenter: parent.verticalCenter
            horizontalAlignment: Text.AlignRight
            elide: Text.ElideRight
            textFormat: Text.PlainText
            text: {
              if (root.hoveredPresetKey !== "") return root.presetLabel(root.hoveredPresetKey)
              if (root.activeThemeKey !== "") return root.presetLabel(root.activeThemeKey)
              return ""
            }
            color: root.hoveredPresetKey !== "" || root.activeThemeKey !== ""
              ? Util.alpha(root.foreground, 0.78)
              : root.faint
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
          }
        }

        Grid {
          width: parent.width
          columns: 10
          columnSpacing: Math.max(Style.space(2), (width - Style.space(18) * 10) / 9)

          Repeater {
            model: Model.THEME_COLOR_PRESETS

            Item {
              id: swatchItem
              required property var modelData
              readonly property string swatchHex: root.presetHex(modelData.key)
              readonly property bool active: root.activeThemeKey === modelData.key

              width: Style.space(18)
              height: width

              Rectangle {
                anchors.centerIn: parent
                width: parent.width
                height: width
                radius: width / 2
                color: swatchItem.swatchHex
                border.width: swatchItem.active ? Style.space(2) : Style.spacing.hairline
                border.color: swatchItem.active ? root.foreground : Util.alpha(root.foreground, 0.25)
                scale: swatchMouse.containsMouse ? 1.12 : 1.0

                Behavior on scale {
                  NumberAnimation {
                    duration: Style.duration(100)
                    easing.type: Easing.Bezier
                    easing.bezierCurve: Style.easeOut
                  }
                }
              }

              MouseArea {
                id: swatchMouse
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onEntered: root.hoveredPresetKey = swatchItem.modelData.key
                onExited: if (root.hoveredPresetKey === swatchItem.modelData.key) root.hoveredPresetKey = ""
                onClicked: {
                  var spec = "theme:" + swatchItem.modelData.key
                  root.colorSpec = spec
                  root.dirty = false
                  root.syncFromHex(swatchItem.swatchHex)
                  root.colorPicked(root.calendarId, spec, true)
                }
              }

              PanelToolTip {
                visible: swatchMouse.containsMouse
                text: Strings.tr(root.language, "color.presetTooltip", [Strings.tr(root.language, swatchItem.modelData.labelKey)])
                fontFamily: root.fontFamily
              }
            }
          }
        }
      }

      Column {
        width: parent.width
        spacing: Style.space(8)

        Text {
          text: root.tr("color.custom").toUpperCase()
          color: root.faint
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
          font.bold: true
          font.letterSpacing: 0.8
        }

        Item {
          id: svBox
          width: parent.width
          height: Style.space(124)

          Rectangle {
            anchors.fill: parent
            radius: Style.cornerRadius
            color: Qt.hsva(root.hue, 1, 1, 1)
          }

          Rectangle {
            anchors.fill: parent
            radius: Style.cornerRadius
            gradient: Gradient {
              orientation: Gradient.Horizontal
              GradientStop { position: 0.0; color: "#ffffffff" }
              GradientStop { position: 1.0; color: "#00ffffff" }
            }
          }

          Rectangle {
            anchors.fill: parent
            radius: Style.cornerRadius
            gradient: Gradient {
              orientation: Gradient.Vertical
              GradientStop { position: 0.0; color: "#00000000" }
              GradientStop { position: 1.0; color: "#ff000000" }
            }
          }

          Rectangle {
            anchors.fill: parent
            radius: Style.cornerRadius
            color: "transparent"
            border.width: Style.spacing.hairline
            border.color: Util.alpha(root.foreground, 0.18)
          }

          Rectangle {
            x: root.sat * svBox.width - width / 2
            y: (1 - root.val) * svBox.height - height / 2
            width: Style.space(12)
            height: width
            radius: width / 2
            color: root.previewHex
            border.width: Style.space(2)
            border.color: "#ffffff"

            Rectangle {
              anchors.fill: parent
              anchors.margins: -1
              radius: width / 2
              color: "transparent"
              border.width: Style.spacing.hairline
              border.color: Qt.rgba(0, 0, 0, 0.45)
            }
          }

          MouseArea {
            id: svMouse
            anchors.fill: parent
            preventStealing: true
            cursorShape: Qt.CrossCursor
            onPressed: function(mouse) {
              if (hexField.activeFocus) {
                root.suppressBlurCommit = true
                hexField.focus = false
                root.suppressBlurCommit = false
              }
              root.pickSv(mouse.x, mouse.y, false)
            }
            onPositionChanged: function(mouse) {
              if (pressed) root.pickSv(mouse.x, mouse.y, false)
            }
            onReleased: function(mouse) {
              root.pickSv(mouse.x, mouse.y, true)
            }
            onCanceled: {
              if (root.dirty) {
                root.colorPicked(root.calendarId, root.previewHex, true)
                root.dirty = false
              }
            }
          }
        }

        Item {
          id: hueRow
          width: parent.width
          height: Style.space(16)

          Rectangle {
            id: hueTrack
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            height: Style.space(10)
            radius: height / 2
            border.width: Style.spacing.hairline
            border.color: Util.alpha(root.foreground, 0.18)

            gradient: Gradient {
              orientation: Gradient.Horizontal
              GradientStop { position: 0.0 / 6.0; color: "#ff0000" }
              GradientStop { position: 1.0 / 6.0; color: "#ffff00" }
              GradientStop { position: 2.0 / 6.0; color: "#00ff00" }
              GradientStop { position: 3.0 / 6.0; color: "#00ffff" }
              GradientStop { position: 4.0 / 6.0; color: "#0000ff" }
              GradientStop { position: 5.0 / 6.0; color: "#ff00ff" }
              GradientStop { position: 6.0 / 6.0; color: "#ff0000" }
            }
          }

          Rectangle {
            id: hueThumb
            x: root.hue * (hueRow.width - width)
            anchors.verticalCenter: parent.verticalCenter
            width: Style.space(14)
            height: width
            radius: width / 2
            color: Qt.hsva(root.hue, 1, 1, 1)
            border.width: Style.space(2)
            border.color: "#ffffff"

            Rectangle {
              anchors.fill: parent
              anchors.margins: -1
              radius: width / 2
              color: "transparent"
              border.width: Style.spacing.hairline
              border.color: Qt.rgba(0, 0, 0, 0.35)
            }
          }

          MouseArea {
            id: hueMouse
            anchors.fill: parent
            preventStealing: true
            cursorShape: Qt.PointingHandCursor
            onPressed: function(mouse) {
              if (hexField.activeFocus) {
                root.suppressBlurCommit = true
                hexField.focus = false
                root.suppressBlurCommit = false
              }
              root.pickHue(mouse.x, false)
            }
            onPositionChanged: function(mouse) {
              if (pressed) root.pickHue(mouse.x, false)
            }
            onReleased: function(mouse) {
              root.pickHue(mouse.x, true)
            }
            onCanceled: {
              if (root.dirty) {
                root.colorPicked(root.calendarId, root.previewHex, true)
                root.dirty = false
              }
            }
          }
        }

        Row {
          width: parent.width
          spacing: Style.space(6)

          Rectangle {
            width: hexField.implicitHeight
            height: width
            radius: Style.cornerRadius
            color: root.previewHex
            border.width: Style.spacing.hairline
            border.color: Util.alpha(root.foreground, 0.22)
          }

          TextField {
            id: hexField
            width: parent.width - hexField.implicitHeight - parent.spacing
            placeholderText: "#rrggbb"
            maximumLength: 16
            foreground: root.foreground
            accent: root.hexInvalid ? Commons.Color.urgent : Commons.Color.accent
            color: root.hexInvalid ? Commons.Color.urgent : root.foreground
            font.family: root.fontFamily
            font.pixelSize: Style.font.bodySmall
            verticalPadding: Style.space(4)
            horizontalPadding: Style.space(8)
            Accessible.name: root.tr("color.hexLabel")

            background: BorderSurface {
              color: Style.controlFill(hexField.activeFocus, hexField.hovered, root.foreground, Commons.Color.accent)
              borderSpec: root.hexInvalid
                ? Border.flat(Commons.Color.urgent, Style.normalBorderWidth)
                : Border.controlSpec(hexField.activeFocus ? "focus" : (hexField.hovered ? "hover" : "normal"), root.foreground, Commons.Color.accent, Commons.Color.urgent)
              radius: Style.cornerRadius
            }

            onTextEdited: {
              if (root.syncingText) return
              var cleaned = Model.sanitizeHexInput(text)
              if (cleaned !== text) {
                var nextCursor = Math.max(0, Math.min(cleaned.length, cursorPosition + (cleaned.length - text.length)))
                root.syncingText = true
                text = cleaned
                cursorPosition = nextCursor
                root.syncingText = false
              }
              var full = Model.normalizeHexColor(cleaned, false)
              if (full) {
                var hsv = Model.hexToHsv(full)
                root.hue = hsv.h
                root.sat = hsv.s
                root.val = hsv.v
                root.previewHex = full
                root.colorSpec = full
                root.dirty = false
                root.hexInvalid = false
                root.colorPicked(root.calendarId, full, true)
              } else {
                root.hexInvalid = false
              }
            }

            Keys.onReturnPressed: function(event) {
              root.commitHexText(true)
              event.accepted = true
            }

            Keys.onEnterPressed: function(event) {
              root.commitHexText(true)
              event.accepted = true
            }

            Keys.onEscapePressed: function(event) {
              root.setHexText(root.previewHex)
              event.accepted = true
              root.close(true)
            }

            onActiveFocusChanged: {
              if (!activeFocus && root.opened && !root.suppressBlurCommit) {
                var full = Model.normalizeHexColor(text, true)
                if (full) {
                  if (full !== root.previewHex) {
                    root.commitHexText(false)
                  } else {
                    root.setHexText(full)
                  }
                } else {
                  root.setHexText(root.previewHex)
                }
                root.editingFinished()
              }
            }
          }
        }
      }
    }
  }
}
