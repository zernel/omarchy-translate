import QtQuick
import qs.Ui

// A permanent translator button in the bar. Clicking it toggles the same
// overlay the ALT + Z shortcut opens.
BarWidget {
  id: root
  moduleName: "zernel.translate"

  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  BarIconButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    // nf-md-translate, present in the JetBrainsMono Nerd Font the bar uses.
    text: "\uf05ca"
    tooltipText: "翻译 (ALT + Z)"
    onPressed: function(mouseButton) {
      if (!root.bar) return
      if (mouseButton === Qt.RightButton)
        root.bar.run("omarchy-shell shell summon zernel.translate '{\"mode\":\"settings\"}'")
      else
        root.bar.run("omarchy-shell shell toggle zernel.translate '{\"mode\":\"new\"}'")
    }
  }
}
