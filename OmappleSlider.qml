import QtQuick
import qs.Commons
import qs.Commons as Commons
import qs.Ui

Item {
  id: root

  property QtObject bar: null
  property real value: 0
  property real minimum: 0
  property real maximum: 1
  property real step: 0.05
  property bool integer: false
  property color trackColor: bar ? Style.selectedFillFor(bar.foreground, Commons.Color.accent) : Commons.Color.background
  property color fillColor: bar ? bar.foreground : Commons.Color.foreground
  property color knobColor: bar ? bar.foreground : Commons.Color.foreground
  property bool dragging: false
  property real trackHeight: Math.max(4, Math.round(Style.spacing.controlHeight * 0.11))
  property real knobSize: Math.max(14, Math.round(Style.spacing.controlHeight * 0.38))
  property real liveValue: value

  property int tickCount: 0
  property color tickColor: bar ? bar.background : Commons.Color.background

  onValueChanged: if (!dragging) liveValue = value

  signal moved(real value)
  signal released(real value)
  signal rightClicked()

  // Keyboard operation mirrors qs.Ui Toggle's (the custom settings rows this
  // sits in only lay out children, so the slider owns its own keys).
  activeFocusOnTab: true
  Accessible.role: Accessible.Slider
  // Set by call sites while a blocking overlay is up: keyboard commits must
  // not drift the knob (mouse is already covered by the overlay).
  property bool inputBlocked: false

  function commit(v) {
    if (root.inputBlocked) return
    // shortcut: arrow auto-repeat commits per keypress (bounded by min/max);
    // helper writes are atomic+idempotent, so no debounce is needed.
    if (root.step > 0 && !root.integer) v = Math.round(v / root.step) * root.step
    v = Math.max(root.minimum, Math.min(root.maximum, v))
    root.liveValue = v
    root.moved(v)
    root.released(v)
  }
  function stepBy(n) {
    const unit = root.integer ? 1 : (root.step > 0 ? root.step : root.range / 20)
    commit(root.liveValue + n * unit)
  }
  Keys.onLeftPressed: stepBy(-1)
  Keys.onDownPressed: stepBy(-1)
  Keys.onRightPressed: stepBy(1)
  Keys.onUpPressed: stepBy(1)
  // Home/End via onPressed: Qt Quick's Keys has onHomePressed but no onEndPressed.
  Keys.onPressed: function(event) {
    if (event.key === Qt.Key_Home) { commit(root.minimum); event.accepted = true }
    else if (event.key === Qt.Key_End) { commit(root.maximum); event.accepted = true }
  }

  // Flickable does not scroll to keyboard focus; bring ourselves into view
  // (nearest flickable first, so nested scroll areas behave).
  onActiveFocusChanged: {
    if (!activeFocus) return
    let p = root.parent
    while (p) {
      if (typeof p.ensureVisible === "function") { // ListView
        const pt = root.mapToItem(p.contentItem, 0, 0)
        p.ensureVisible(pt.x, pt.y, root.width, root.height)
        return
      }
      if (p.contentY !== undefined && p.contentHeight !== undefined) { // Flickable (no ensureVisible)
        const pt = root.mapToItem(p.contentItem, 0, 0)
        let y = p.contentY
        if (pt.y < y) y = pt.y
        else if (pt.y + root.height > y + p.height) y = pt.y + root.height - p.height
        p.contentY = Math.max(0, Math.min(y, p.contentHeight - p.height))
        return
      }
      p = p.parent
    }
  }

  implicitWidth: Style.space(200)
  implicitHeight: Math.max(Style.space(22), knobSize + Style.spacing.md)

  readonly property real range: Math.max(0.0001, maximum - minimum)
  readonly property real progress: Math.max(0, Math.min(1, (liveValue - minimum) / range))
  readonly property bool _hot: mouseArea.containsMouse || root.dragging

  Rectangle {
    id: track
    anchors.verticalCenter: parent.verticalCenter
    anchors.left: parent.left
    anchors.right: parent.right
    height: root.trackHeight
    radius: height / 2
    color: root.trackColor
  }

  Rectangle {
    id: fill
    anchors.verticalCenter: track.verticalCenter
    anchors.left: track.left
    height: track.height
    radius: track.radius
    color: root.fillColor
    width: track.width * root.progress

    Behavior on width {
      enabled: !root.dragging
      NumberAnimation { duration: 140; easing.type: Easing.OutCubic }
    }
  }

  Repeater {
    model: root.tickCount > 1 ? root.tickCount : 0
    Rectangle {
      required property int index
      width: Math.max(1, Style.space(2))
      height: root.trackHeight + Style.space(4)
      radius: 1
      color: root.tickColor
      anchors.verticalCenter: track.verticalCenter
      x: Math.max(0, Math.min(track.width - width,
                              track.width * (index / (root.tickCount - 1)) - width / 2))
    }
  }

  BorderSurface {
    id: knob
    width: root.knobSize
    height: root.knobSize
    radius: root.knobSize / 2
    color: root.knobColor
    // BorderSurface wires border.color/width from borderSpec; go through it
    // (direct border.* assignments would clobber that wiring).
    borderSpec: Border.flat(
      root.activeFocus ? Commons.Color.accent
        : root.bar ? root.bar.background : Commons.Color.background,
      Math.max(1, Style.space(2)))
    anchors.verticalCenter: track.verticalCenter
    x: Math.max(0, Math.min(track.width - width, track.width * root.progress - width / 2))
    scale: root._hot ? 1.15 : 1.0

    Behavior on x {
      enabled: !root.dragging
      NumberAnimation { duration: 140; easing.type: Easing.OutCubic }
    }

    Behavior on scale {
      NumberAnimation { duration: 110; easing.type: Easing.OutCubic }
    }
  }

  MouseArea {
    id: mouseArea
    anchors.fill: parent
    hoverEnabled: true
    cursorShape: Qt.PointingHandCursor
    acceptedButtons: Qt.LeftButton | Qt.RightButton

    function valueFromX(x) {
      if (track.width <= 0) return root.value
      var clamped = Math.max(0, Math.min(track.width, x))
      var raw = root.minimum + (clamped / track.width) * root.range
      if (root.integer) {
        raw = Math.round(raw)
      } else if (root.step > 0) {
        var inv = 1.0 / root.step
        raw = Math.round(raw * inv) / inv
      }
      return Math.max(root.minimum, Math.min(root.maximum, raw))
    }

    onPressed: function(mouse) {
      if (mouse.button !== Qt.LeftButton) return
      root.dragging = true
      var next = valueFromX(mouse.x)
      root.liveValue = next
      root.moved(next)
    }
    onClicked: function(mouse) {
      if (mouse.button === Qt.RightButton) root.rightClicked()
    }
    onPositionChanged: function(mouse) {
      if (!root.dragging) return
      var next = valueFromX(mouse.x)
      root.liveValue = next
      root.moved(next)
    }
    onReleased: function(mouse) {
      if (mouse.button !== Qt.LeftButton) return
      root.dragging = false
      var finalVal = root.liveValue
      root.released(finalVal)
    }
    onCanceled: root.dragging = false
    onWheel: function(wheel) {
      // Ignore wheel events on the slider so scrolling propagates to the parent Flickable
      wheel.accepted = false
    }
  }
}
