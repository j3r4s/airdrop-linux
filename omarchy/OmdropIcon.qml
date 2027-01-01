import QtQuick
import QtQuick.Shapes
import qs.Commons
import qs.Commons as Commons

// AirDrop-style mark: rings around a dot, open at the bottom. Drawn as a Shape
// so it follows the bar's foreground colour.
Item {
  id: root

  property color color: Commons.Color.foreground
  property real iconSize: Style.font.icon
  property bool crossed: false

  // Drifting, while the radio gate runs. It sways and sinks rather than
  // spinning: the wait is 15-60s and a spinner that long reads as a hang,
  // where drift reads as travel.
  property bool drifting: false

  implicitWidth: iconSize
  implicitHeight: iconSize

  Item {
    property real sway: 0
    property real tilt: 0

    anchors.centerIn: parent
    anchors.verticalCenterOffset: Style.reduceMotion ? 0 : sway
    rotation: Style.reduceMotion ? 0 : tilt
    width: 24
    height: 24
    scale: root.iconSize / 24 * 1.25

    // verticalCenterOffset, not y: the item is anchored with centerIn, and an
    // animation on y silently loses to the anchor. Two loops of different
    // length, so they never resolve together and it reads as drift. Each loop
    // ends back at rest, because alwaysRunToEnd finishes the loop in progress
    // when drifting stops: a loop ending at its far swing left the icon
    // tilted in the panel for as long as it stayed open.
    SequentialAnimation on sway {
      running: root.drifting && !Style.reduceMotion
      loops: Animation.Infinite
      alwaysRunToEnd: true
      NumberAnimation { to: 1.6; duration: 750; easing.type: Easing.OutSine }
      NumberAnimation { to: -1.6; duration: 1500; easing.type: Easing.InOutSine }
      NumberAnimation { to: 0; duration: 750; easing.type: Easing.InSine }
    }

    SequentialAnimation on tilt {
      running: root.drifting && !Style.reduceMotion
      loops: Animation.Infinite
      alwaysRunToEnd: true
      NumberAnimation { to: 4; duration: 950; easing.type: Easing.OutSine }
      NumberAnimation { to: -4; duration: 1900; easing.type: Easing.InOutSine }
      NumberAnimation { to: 0; duration: 950; easing.type: Easing.InSine }
    }

    Shape {
      preferredRendererType: Shape.CurveRenderer
      anchors.fill: parent

      ShapePath {
        strokeColor: root.color
        fillColor: "transparent"
        strokeWidth: 1.7
        capStyle: ShapePath.RoundCap
        PathSvg { path: "M4.93 21.03A11 11 0 1 1 19.07 21.03" }
      }

      ShapePath {
        strokeColor: root.color
        fillColor: "transparent"
        strokeWidth: 1.7
        capStyle: ShapePath.RoundCap
        PathSvg { path: "M7.24 18.27A7.4 7.4 0 1 1 16.76 18.27" }
      }

      ShapePath {
        strokeColor: root.color
        fillColor: "transparent"
        strokeWidth: 1.7
        capStyle: ShapePath.RoundCap
        PathSvg { path: "M9.49 15.59A3.9 3.9 0 1 1 14.51 15.59" }
      }

      ShapePath {
        strokeColor: "transparent"
        fillColor: root.color
        PathSvg { path: "M10.4 12.6a1.6 1.6 0 1 0 3.2 0a1.6 1.6 0 1 0 -3.2 0z" }
      }

      // Struck through while the radio support is missing. Kept as its own
      // path with a real `d` at all times -- an empty path string takes the
      // whole Shape down with it.
      ShapePath {
        strokeColor: root.crossed ? root.color : "transparent"
        fillColor: "transparent"
        strokeWidth: 1.7
        capStyle: ShapePath.RoundCap
        PathSvg { path: "M3 21 21 3" }
      }
    }
  }
}
