import QtQuick
import qs.Commons
import qs.Ui

// The OLED Care switch: a 3x3 grid whose top-left square is solid and whose
// other squares fade along the pixel-shift spiral. Click toggles pixel shift,
// right-click toggles bar auto-hide. The grid dims while pixel shift is off.
BarWidget {
  id: root
  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  // This plugin's own service (Service.qml), whatever id it was installed under.
  readonly property var service: bar && bar.shell && bar.shell.serviceFor ? bar.shell.serviceFor(moduleName) : null
  readonly property bool shiftOn: service ? service.shiftOn : false
  readonly property bool autoHideOn: service ? service.autoHideOn : false

  // Grid cells in spiral order from the top-left, and their opacity along it.
  readonly property var spiral: [0, 1, 2, 5, 8, 7, 6, 3, 4]
  readonly property var fade: [1.0, 0.9, 0.8, 0.7, 0.6, 0.5, 0.4, 0.3, 0.2]
  function cellOpacity(cell) { return fade[spiral.indexOf(cell)] }

  // The service can't see the bar's popups itself: hand it this bar, so a
  // revealed bar stays while one of its popups or panels is open.
  property var registeredWith: null
  function register() {
    if (registeredWith === service) return
    if (registeredWith) registeredWith.removeWidgetBar(bar)
    registeredWith = service && service.addWidgetBar ? service : null
    if (registeredWith) registeredWith.addWidgetBar(bar)
  }
  onServiceChanged: register()
  Component.onCompleted: register()
  Component.onDestruction: if (registeredWith) registeredWith.removeWidgetBar(bar)

  Translations { id: strings; directory: Qt.resolvedUrl("i18n") }

  WidgetButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: ""
    hasVisualContent: true
    fixedWidth: Style.bar.iconSlot
    tooltipText: !root.service ? strings.t("tooltip.loading")
      : strings.t("tooltip")
          .arg(root.shiftOn ? (root.service.windowShiftAvailable ? strings.t("on") : root.service.shiftProblem === "failed" ? strings.t("on.failed") : strings.t("on.noGaps")) : strings.t("off"))
          .arg(root.autoHideOn ? strings.t("on") : strings.t("off"))
    onPressed: function(mouseButton) {
      if (!root.service) return
      if (mouseButton === Qt.RightButton) root.service.setAutoHide(!root.autoHideOn)
      else if (mouseButton === Qt.LeftButton) root.service.setShift(!root.shiftOn)
    }
  }

  Grid {
    id: icon
    readonly property real size: Math.round(Style.font.body * 0.85)
    readonly property real gap: Math.max(1, Math.round(size / 9))
    anchors.centerIn: button
    columns: 3
    spacing: gap
    opacity: root.shiftOn ? 1 : 0.35
    Behavior on opacity { NumberAnimation { duration: Style.duration(180); easing.type: Easing.OutCubic } }

    Repeater {
      model: 9
      Rectangle {
        required property int index
        width: (icon.size - 2 * icon.gap) / 3
        height: width
        radius: Math.max(0.5, width / 5)
        color: button.foreground
        opacity: root.cellOpacity(index)
      }
    }
  }
}
