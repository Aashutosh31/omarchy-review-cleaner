import QtQuick
import QtQuick.Window
import QtQuick.Controls as Controls
import qs.Commons
import qs.Commons as Commons

Flickable {
  id: view
  default property alias sections: stack.data
  clip: true
  boundsBehavior: Flickable.StopAtBounds
  contentWidth: width
  contentHeight: stack.implicitHeight
  flickableDirection: Flickable.VerticalFlick
  activeFocusOnTab: true

  function scrollBy(delta) {
    contentY = Math.max(0, Math.min(contentHeight - height, contentY + delta))
  }

  Connections {
    target: view.Window.window
    function onActiveFocusItemChanged() {
      var item = view.Window.window.activeFocusItem
      var ancestor = item
      while (ancestor && ancestor !== stack) ancestor = ancestor.parent
      if (!ancestor) return
      var top = item.mapToItem(view.contentItem, 0, 0).y
      if (top < view.contentY) view.scrollBy(top - view.contentY)
      else if (top + item.height > view.contentY + view.height)
        view.scrollBy(top + item.height - view.contentY - view.height)
    }
  }

  Keys.onPressed: function(event) {
    if (event.key === Qt.Key_PageDown) scrollBy(height * 0.9)
    else if (event.key === Qt.Key_PageUp) scrollBy(-height * 0.9)
    else if (event.key === Qt.Key_Home) contentY = 0
    else if (event.key === Qt.Key_End) contentY = Math.max(0, contentHeight - height)
    else if (event.key === Qt.Key_Down) scrollBy(Style.space(36))
    else if (event.key === Qt.Key_Up) scrollBy(-Style.space(36))
    else return
    event.accepted = true
  }

  Column {
    id: stack
    width: Math.max(0, view.width - Style.space(9))
    spacing: Style.space(9)
  }

  Controls.ScrollBar.vertical: Controls.ScrollBar {
    width: Style.space(7)
    policy: Controls.ScrollBar.AsNeeded
    visible: size < 1
    background: Item {}
    contentItem: Rectangle {
      radius: width / 2
      color: Util.alpha(Commons.Color.popups.text, 0.40)
    }
  }
}
