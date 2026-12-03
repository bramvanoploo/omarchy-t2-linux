import QtQuick
import QtTest
import ".."

Item {
  id: root
  width: 300
  height: 40

  Component {
    id: sliderComponent
    OmappleSlider {
      width: 300
      height: 40
    }
  }

  Component {
    id: scrollComponent
    Flickable {
      width: 300
      height: 100
      contentWidth: 300
      contentHeight: 900
      Item {
        x: 0
        y: 800
        width: 300
        height: 40
        OmappleSlider {
          objectName: "scrollTestSlider"
          anchors.fill: parent
        }
      }
    }
  }

  TestCase {
    id: testCase
    name: "OmappleSlider"
    when: windowShown

    property var slider

    SignalSpy { id: movedSpy; signalName: "moved" }
    SignalSpy { id: releasedSpy; signalName: "released" }
    SignalSpy { id: rightClickedSpy; signalName: "rightClicked" }

    function init() {
      slider = createTemporaryObject(sliderComponent, root)
      verify(!!slider, "Component exists")
    }

    function test_defaults() {
      compare(slider.value, 0)
      compare(slider.liveValue, 0)
      compare(slider.minimum, 0)
      compare(slider.maximum, 1)
      compare(slider.step, 0.05)
      compare(slider.integer, false)
      compare(slider.dragging, false)
      compare(slider.tickCount, 0)
    }

    function test_press_snaps_to_step() {
      movedSpy.target = slider
      movedSpy.clear()
      mousePress(slider, 100, 20)
      tryCompare(movedSpy, "count", 1)
      verify(Math.abs(slider.liveValue - 0.35) < 1e-6, "snapped to 0.35, got " + slider.liveValue)
      mouseRelease(slider, 100, 20)
    }

    function test_drag_emits_moved_and_released() {
      movedSpy.target = slider
      movedSpy.clear()
      releasedSpy.target = slider
      releasedSpy.clear()
      mousePress(slider, 60, 20)
      mouseMove(slider, 150, 20)
      mouseRelease(slider, 150, 20)
      tryCompare(movedSpy, "count", 2)
      tryCompare(releasedSpy, "count", 1)
      tryCompare(slider, "liveValue", 0.5)
      tryCompare(slider, "dragging", false)
    }

    // MouseArea keeps the grab after press, so releasing outside the item
    // still lands in onReleased; the value is just clamped to the range.
    function test_out_of_bounds_clamps() {
      releasedSpy.target = slider
      releasedSpy.clear()
      mousePress(slider, 100, 20)
      mouseMove(slider, -10, -10)
      mouseRelease(slider, -10, -10)
      tryCompare(slider, "dragging", false)
      tryCompare(releasedSpy, "count", 1)
      verify(Math.abs(slider.liveValue - 0) < 1e-6, "clamped to 0, got " + slider.liveValue)
    }

    function test_integer_snaps_to_whole() {
      slider.integer = true
      mousePress(slider, 200, 20)
      tryCompare(slider, "liveValue", 1)
      mouseRelease(slider, 200, 20)
    }

    function test_step_zero_keeps_exact() {
      slider.step = 0
      mousePress(slider, 100, 20)
      verify(Math.abs(slider.liveValue - 100 / 300) < 1e-6, "kept exact, got " + slider.liveValue)
      mouseRelease(slider, 100, 20)
    }

    function test_right_click() {
      rightClickedSpy.target = slider
      rightClickedSpy.clear()
      mouseClick(slider, 100, 20, Qt.RightButton)
      tryCompare(rightClickedSpy, "count", 1)
    }

    // QtTest on this build can't synthesize special keys (keyToAscii drops
    // arrow/Home/End as Key(0)), so the keyboard actions are tested directly;
    // the Keys.* bindings are declarative glue.
    function test_keyboard_step_by() {
      movedSpy.target = slider
      releasedSpy.target = slider
      movedSpy.clear()
      releasedSpy.clear()
      slider.integer = true
      slider.minimum = 0
      slider.maximum = 10
      slider.value = 3
      slider.stepBy(1)
      compare(slider.liveValue, 4)
      slider.stepBy(-2)
      compare(slider.liveValue, 2)
      slider.commit(slider.maximum)
      compare(slider.liveValue, 10)
      slider.commit(slider.minimum)
      compare(slider.liveValue, 0)
      compare(releasedSpy.count, 4)
      compare(movedSpy.count, 4)
    }

    function test_keyboard_step_snap() {
      slider.step = 0.05
      slider.value = 0.35
      slider.stepBy(1)
      verify(Math.abs(slider.liveValue - 0.4) < 1e-6, "snapped, got " + slider.liveValue)
    }

    function test_step_zero_stepby_uses_range_unit() {
      slider.step = 0
      slider.minimum = 0
      slider.maximum = 100
      slider.value = 50
      slider.stepBy(1)
      verify(Math.abs(slider.liveValue - 55) < 1e-6, "unit = range/20, got " + slider.liveValue)
    }

    function test_value_syncs_live_value() {
      slider.value = 42
      compare(slider.liveValue, 42)
      slider.dragging = true
      slider.value = 7
      compare(slider.liveValue, 42) // no external sync mid-drag
      slider.dragging = false
    }

    function test_progress() {
      slider.minimum = 10
      slider.maximum = 210
      slider.value = 110
      verify(Math.abs(slider.progress - 0.5) < 1e-6, "got " + slider.progress)
      slider.value = 999
      compare(slider.progress, 1) // clamped
    }

    function test_input_blocked_swallow() {
      slider.integer = true
      slider.maximum = 10
      slider.value = 5
      slider.inputBlocked = true
      slider.stepBy(1)
      slider.commit(9)
      compare(slider.liveValue, 5)
      slider.inputBlocked = false
    }

    // Flickable does not scroll to keyboard focus; the parent-walk in
    // onActiveFocusChanged must find the Flickable and ensureVisible.
    function test_focus_scrolls_into_view() {
      const f = createTemporaryObject(scrollComponent, root)
      verify(!!f, "scroll fixture created")
      const sl = findChild(f, "scrollTestSlider")
      verify(!!sl, "inner slider found")
      sl.forceActiveFocus()
      tryCompare(sl, "activeFocus", true)
      tryCompare(f, "contentY", 740)
    }
  }
}
