import QtQuick
import qs.Commons
import qs.Commons as Commons

Text {
  property bool subdued: false
  textFormat: Text.PlainText
  color: subdued ? Util.alpha(Commons.Color.popups.text, 0.86) : Commons.Color.popups.text
  font.family: Style.font.family
  font.pixelSize: Style.font.bodySmall
  wrapMode: Text.Wrap
}
