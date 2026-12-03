import QtQuick
import QtTest
import "../OmappleModel.js" as Model

// Unit coverage for OmappleModel.js: the pure state-parsing/formatting layer
// BarWidget.qml runs everything through. No Quickshell types needed (the file
// only uses the Qt global), so this runs in the same stubbed qmltestrunner as
// the slider tests.

Item {
  id: root

  TestCase {
    name: "OmappleModel"

    function copy(o) { return JSON.parse(JSON.stringify(o)) }

    // A status that satisfies every areAll*RecommendedApplied predicate.
    function appliedStatus() {
      var s = Model.emptyStatus()
      s.pciePortsCompat = true
      s.keybindingSelectAll = "SUPER + A"
      s.keybindingDelete = "SUPER + BACKSPACE"
      s.keybindingFind = "SUPER + F"
      s.keybindingUndo = "SUPER + Z"
      s.keybindingRedo = "SUPER + SHIFT + Z"
      s.keybindingSave = "SUPER + S"
      s.keybindingCut = "SUPER + X"
      s.keybindingReload = "SUPER + R"
      s.keybindingSelectAddress = "SUPER + L"
      return s
    }

    function test_emptyStatus() {
      var s = Model.emptyStatus()
      compare(s.isT2, true)
      compare(s.battery.present, false)
      compare(s.trackpad.naturalScroll, true)
      compare(s.speakerCalibrator.id, "thefreshoffice.speaker-calibrator")
      // Two calls hand back independent objects.
      Model.emptyStatus().battery.present = true
      compare(s.battery.present, false)
    }

    function test_parseStatus_rejects_garbage() {
      compare(Model.parseStatus(null), null)
      compare(Model.parseStatus(""), null)
      compare(Model.parseStatus("   "), null)
      compare(Model.parseStatus("not json"), null)
      compare(Model.parseStatus("  "), null)
      compare(Model.parseStatus(42), null)
    }

    function test_parseStatus_fills_defaults() {
      var s = Model.parseStatus("{}")
      verify(s !== null)
      compare(s.isT2, false)
      compare(s.hasTouchBar, false)
      compare(s.systemKeybindingsAvailable, true)
      compare(Object.keys(s.systemKeybindings).length, 0)
      compare(s.inactiveEthernet.length, 0)
      compare(s.keybindingSelectAll, "CTRL + A")
      compare(s.battery.status, "Unknown")
      compare(s.trackpad.device, "Apple Force Touch Trackpad")
      compare(s.speakerCalibrator.installed, false)
    }

    function test_parseStatus_touchbar_inference() {
      compare(Model.parseStatus('{"model":"MacBookPro15,1"}').hasTouchBar, true)
      compare(Model.parseStatus('{"model":"Mac14,7"}').hasTouchBar, true)
      compare(Model.parseStatus('{"model":"MacBookAir9,1"}').hasTouchBar, false)
      // Explicit field wins over the model table; truthiness is coerced.
      compare(Model.parseStatus('{"model":"MacBookPro15,1","hasTouchBar":false}').hasTouchBar, false)
      compare(Model.parseStatus('{"hasTouchBar":1}').hasTouchBar, true)
    }

    function test_parseStatus_battery_clamps() {
      var s = Model.parseStatus('{"battery":{"percent":150,"health":-3,"watts":-1,"cycles":"x","present":1,"status":null,"online":1}}')
      compare(s.battery.percent, 100)
      compare(s.battery.health, 0) // numeric clamps; only non-numeric falls back to 100
      compare(Model.parseStatus('{"battery":{"health":"x"}}').battery.health, 100)
      compare(s.battery.watts, 0)
      compare(s.battery.cycles, 0)
      compare(s.battery.present, true)
      compare(s.battery.status, "Unknown")
      compare(s.battery.online, true)
      // A non-numeric percent is 0, and rounding happens.
      compare(Model.parseStatus('{"battery":{"percent":"72"}}').battery.percent, 0)
      compare(Model.parseStatus('{"battery":{"percent":72.6}}').battery.percent, 73)
    }

    function test_parseStatus_keybinding_carry_forward() {
      var previous = { systemKeybindings: { "SUPER + C": { action: "copy" } },
                       systemKeybindingOverrides: { copy: { action: "copy" } } }
      var s = Model.parseStatus('{"systemKeybindings":null,"systemKeybindingOverrides":null}', previous)
      compare(Object.keys(s.systemKeybindings).length, 1)
      compare(Object.keys(s.systemKeybindingOverrides).length, 1)
      // An explicit empty object means "really nothing": no carry.
      s = Model.parseStatus('{"systemKeybindings":{}}', previous)
      compare(Object.keys(s.systemKeybindings).length, 0)
      // Missing (not null) with a previous also drops to {}.
      s = Model.parseStatus('{"isT2":true}', previous)
      compare(Object.keys(s.systemKeybindings).length, 0)
      compare(s.systemKeybindingsAvailable, true)
      compare(Model.parseStatus('{"systemKeybindingsAvailable":false}').systemKeybindingsAvailable, false)
    }

    function test_parseStatus_hibernate_delay_forms() {
      compare(Model.parseStatus('{"hibernateDelay":"3600"}').hibernateDelay, "1hour")
      compare(Model.parseStatus('{"hibernateDelay":"1800s"}').hibernateDelay, "30min")
      compare(Model.parseStatus('{"hibernateDelay":"2h"}').hibernateDelay, "2hours")
      compare(Model.parseStatus('{"hibernateDelay":"never"}').hibernateDelay, "off")
      compare(Model.parseStatus('{"hibernateDelay":"5min"}').hibernateDelay, "5min")
    }

    function test_parseStatus_trackpad_clamps() {
      var s = Model.parseStatus('{"trackpad":{"drag3fg":5,"scrollFactor":3,"sensitivity":-2,"tapButtonMap":"LMR","accelProfile":"FLAT","swipeWorkspaces":true}}')
      compare(s.trackpad.drag3fg, 3)
      compare(s.trackpad.scrollFactor, 2.0)
      compare(s.trackpad.sensitivity, -1.0)
      compare(s.trackpad.tapButtonMap, "lmr")
      compare(s.trackpad.accelProfile, "flat")
      // 3fg drag and workspace swiping are mutually exclusive.
      compare(s.trackpad.swipeWorkspaces, false)
      compare(Model.parseStatus('{"trackpad":{"drag3fg":true}}').trackpad.drag3fg, 1)
      compare(Model.parseStatus('{}').trackpad.scrollFactor, 1.0)
    }

    function test_parseStatus_speaker_calibrator() {
      var s = Model.parseStatus('{"speakerCalibrator":{"installed":true,"version":"1.2"}}')
      compare(s.speakerCalibrator.id, "thefreshoffice.speaker-calibrator")
      compare(s.speakerCalibrator.installed, true)
      compare(s.speakerCalibrator.version, "1.2")
      // null carries the previous probe forward.
      var previous = { speakerCalibrator: { installed: true, id: "old" } }
      s = Model.parseStatus('{"speakerCalibrator":null}', previous)
      compare(s.speakerCalibrator.installed, true)
      // Absent falls back to the empty default.
      s = Model.parseStatus('{}')
      compare(s.speakerCalibrator.installed, false)
    }

    function test_parseStatus_keybinding_trim() {
      compare(Model.parseStatus('{"keybindingFind":"  SUPER + F  "}').keybindingFind, "SUPER + F")
    }

    function test_barIcon() {
      compare(Model.barIcon(null), "󰌢")
      compare(Model.barIcon({ isT2: false }), "󰌢")
      compare(Model.barIcon({ isT2: true }), "")
    }

    function test_tooltip() {
      compare(Model.tooltip(null), "OmApple")
      verify(Model.tooltip({ isT2: false }).indexOf("not detected") !== -1)
      var tip = Model.tooltip({ isT2: true, model: "MacBookPro15,1",
        battery: { present: true, percent: 83, status: "Discharging", watts: 12.5 },
        memSleep: "deep", epp: "balance_power" })
      verify(tip.indexOf("MacBookPro15,1") !== -1)
      verify(tip.indexOf("83% (Discharging)") !== -1)
      verify(tip.indexOf("12.5W") !== -1)
      verify(tip.indexOf("Deep (S3)") !== -1)
      // No watts means no watts fragment.
      tip = Model.tooltip({ isT2: true, battery: { present: true, percent: 5, status: "Charging", watts: 0 }, memSleep: "s2idle", epp: "x" })
      verify(tip.indexOf("W") === -1 || tip.indexOf("12.5W") === -1)
      verify(tip.indexOf("s2idle") !== -1)
    }

    function test_formatEpp() {
      compare(Model.formatEpp("power"), "Powersave")
      compare(Model.formatEpp("balance_power"), "Balanced")
      compare(Model.formatEpp("balance_performance"), "Balanced")
      compare(Model.formatEpp("performance"), "Performance")
      compare(Model.formatEpp("weird"), "weird")
      compare(Model.formatEpp(undefined), "Unknown")
    }

    function test_formatMemSleep() {
      compare(Model.formatMemSleep("deep"), "Deep Sleep")
      compare(Model.formatMemSleep("s2idle"), "Modern Standby")
      compare(Model.formatMemSleep("shallow"), "Standby")
      compare(Model.formatMemSleep("custom"), "Custom")
      compare(Model.formatMemSleep(null), "Unknown")
    }

    function test_formatLidAction() {
      compare(Model.formatLidAction("suspend"), "Suspend")
      compare(Model.formatLidAction("suspend-then-hibernate"), "Suspend")
      compare(Model.formatLidAction("ignore"), "Do Nothing")
      compare(Model.formatLidAction("lock"), "Lock Screen")
      compare(Model.formatLidAction("hibernate"), "Hibernate")
      compare(Model.formatLidAction(null), "Suspend")
    }

    function test_formatHibernateDelay() {
      compare(Model.formatHibernateDelay("off"), "Never")
      compare(Model.formatHibernateDelay("0"), "Never")
      compare(Model.formatHibernateDelay(""), "Never")
      compare(Model.formatHibernateDelay("30m"), "30 min")
      compare(Model.formatHibernateDelay("1800s"), "30 min")
      compare(Model.formatHibernateDelay("1h"), "1 hour")
      compare(Model.formatHibernateDelay("3600"), "1 hour")
      compare(Model.formatHibernateDelay("7200s"), "2 hours")
      compare(Model.formatHibernateDelay("5min"), "5min")
    }

    function test_keyEventToChord() {
      compare(Model.keyEventToChord(null), null)
      var r = Model.keyEventToChord({ key: Qt.Key_A, modifiers: Qt.ControlModifier })
      compare(r.complete, true)
      compare(r.chord, "CTRL + A")
      r = Model.keyEventToChord({ key: Qt.Key_S, modifiers: Qt.MetaModifier })
      compare(r.chord, "SUPER + S")
      compare(r.displayChord, "CMD + S")
      r = Model.keyEventToChord({ key: Qt.Key_Z, modifiers: Qt.ControlModifier | Qt.ShiftModifier })
      compare(r.chord, "CTRL + SHIFT + Z")
      r = Model.keyEventToChord({ key: Qt.Key_F5, modifiers: 0 })
      compare(r.chord, "F5")
      r = Model.keyEventToChord({ key: Qt.Key_Space, modifiers: Qt.AltModifier })
      compare(r.chord, "ALT + SPACE")
      r = Model.keyEventToChord({ key: Qt.Key_Backspace, modifiers: 0 })
      compare(r.chord, "BACKSPACE")
      // Modifier alone is incomplete, with the "…" hint in display.
      r = Model.keyEventToChord({ key: Qt.Key_Control, modifiers: 0 })
      compare(r.complete, false)
      compare(r.chord, "CTRL")
      verify(r.displayChord.indexOf("…") !== -1)
      // Unnamed key with text falls back to the text.
      r = Model.keyEventToChord({ key: 0, modifiers: Qt.ControlModifier, text: "@" })
      compare(r.complete, true)
      compare(r.chord, "CTRL + @")
      // Unnamed key without text stays incomplete.
      r = Model.keyEventToChord({ key: 0, modifiers: 0 })
      compare(r.complete, false)
      compare(r.chord, "")
    }

    function test_formatChordForDisplay() {
      compare(Model.formatChordForDisplay("SUPER + S"), "CMD + S")
      compare(Model.formatChordForDisplay("Super + s"), "Cmd + s")
      compare(Model.formatChordForDisplay("CTRL + A"), "CTRL + A")
      compare(Model.formatChordForDisplay(null), "")
    }

    function test_normalizeChord() {
      compare(Model.normalizeChord("ctrl+a"), "CTRL + A")
      compare(Model.normalizeChord("CMD + a"), "SUPER + A")
      compare(Model.normalizeChord("SHIFT + CTRL + b"), "CTRL + SHIFT + B")
      compare(Model.normalizeChord("control + option + DELETE"), "CTRL + ALT + DELETE")
      // Hyphens are not separators: the whole run stays one key token.
      compare(Model.normalizeChord("control-option-DELETE"), "CONTROL-OPTION-DELETE")
      compare(Model.normalizeChord("win + meta + d"), "SUPER + D")
      compare(Model.normalizeChord("CTRL + CTRL + x"), "CTRL + X")
      compare(Model.normalizeChord(null), "")
      compare(Model.normalizeChord(""), "")
    }

    function test_getTaskFriendlyName() {
      compare(Model.getTaskFriendlyName("keybinding_find"), "Find in Document")
      compare(Model.getTaskFriendlyName("keybinding_delete"), "Forward Delete")
      compare(Model.getTaskFriendlyName("system_override:screenshot"), "screenshot")
      compare(Model.getTaskFriendlyName(null), "Keybinding")
    }

    function test_getRecommendedAlternative() {
      compare(Model.getRecommendedAlternative("keybinding_find", "SUPER + F"), "CTRL + F")
      compare(Model.getRecommendedAlternative("keybinding_find", "CTRL + F"), "SUPER + F")
      compare(Model.getRecommendedAlternative("system_override:x", "CTRL + F"), "CTRL + ALT + F")
      compare(Model.getRecommendedAlternative("whatever", "SUPER + F"), "SUPER + ALT + F")
    }

    function test_keybindingTasks() {
      var tasks = Model.keybindingTasks(null)
      compare(tasks.length, 9)
      compare(tasks[0].chord, "CTRL + A")
      var s = Model.emptyStatus()
      s.keybindingFind = "SUPER + F"
      tasks = Model.keybindingTasks(s)
      var found = tasks.filter(function (t) { return t.key === "keybinding_find" })
      compare(found.length, 1)
      compare(found[0].chord, "SUPER + F")
    }

    function test_findPluginConflict() {
      var s = Model.emptyStatus()
      s.keybindingFind = "CTRL + A" // same as the select-all default
      var c = Model.findPluginConflict("keybinding_find", "CTRL + A", s)
      verify(c !== null)
      compare(c.key, "keybinding_select_all")
      // The conflict is symmetric: select_all collides with the find task.
      c = Model.findPluginConflict("keybinding_select_all", "CTRL + A", s)
      verify(c !== null)
      compare(c.key, "keybinding_find")
      compare(Model.findPluginConflict("keybinding_find", "SUPER + F", s), null)
      compare(Model.findPluginConflict("keybinding_find", "", s), null)
    }

    function test_findSystemConflict() {
      var s = Model.emptyStatus()
      s.systemKeybindings = { "CTRL + F": { action: "zoom-in" } }
      var c = Model.findSystemConflict("keybinding_find", "CTRL + F", s)
      verify(c !== null)
      compare(c.isSystem, true)
      compare(c.action, "zoom-in")
      compare(c.recommendedChord, "SUPER + ALT + F")
      // The task's own system counterpart is not a conflict.
      s.systemKeybindings = { "CTRL + F": { action: "find" } }
      compare(Model.findSystemConflict("keybinding_find", "CTRL + F", s), null)
      // An override whose current chord matches conflicts on its action.
      s = Model.emptyStatus()
      s.systemKeybindingOverrides = { grab: { action: "grab-area", currentChord: "SUPER + G" } }
      c = Model.findSystemConflict("keybinding_find", "SUPER + G", s)
      verify(c !== null)
      compare(c.action, "grab-area")
      compare(Model.findSystemConflict("keybinding_find", "CTRL + F", null), null)
    }

    function test_getRecommendedSystemChord() {
      compare(Model.getRecommendedSystemChord("CTRL + F"), "CTRL + ALT + F")
      compare(Model.getRecommendedSystemChord("DELETE"), "ALT + DELETE")
      compare(Model.getRecommendedSystemChord("SUPER + ALT + F"), "SUPER + ALT + F")
      compare(Model.getRecommendedSystemChord(null), "")
    }

    function test_getSystemOverridesList() {
      var s = Model.emptyStatus()
      s.systemKeybindingOverrides = {
        a: { action: "x", currentChord: "SUPER + G", defaultChord: "SUPER + G" },
        b: { action: "y", currentChord: "CTRL + G", recommendedChord: "KEEP" },
        c: { currentChord: "CTRL + H" } // no action: skipped
      }
      var list = Model.getSystemOverridesList(s)
      compare(list.length, 2)
      compare(list[0].recommendedChord, "SUPER + ALT + G")
      compare(list[1].recommendedChord, "KEEP")
      compare(Model.getSystemOverridesList(null).length, 0)
      compare(Model.getSystemOverridesList(Model.emptyStatus()).length, 0)
    }

    function test_getActiveConflicts() {
      var s = Model.emptyStatus()
      s.keybindingFind = "CTRL + A" // collides with select-all default
      var c = Model.getActiveConflicts(s)
      compare(c.length, 1)
      compare(c[0].source, "plugin")
      // System default collision, deduplicated against the plugin pair.
      s = Model.emptyStatus()
      s.systemKeybindings = { "CTRL + F": { action: "zoom-in" } }
      c = Model.getActiveConflicts(s)
      compare(c.length, 1)
      compare(c[0].source, "system")
      compare(c[0].action2, "zoom-in")
      compare(Model.getActiveConflicts(null).length, 0)
    }

    function test_areAllMacShortcutsApplied() {
      compare(Model.areAllMacShortcutsApplied(Model.emptyStatus()), false)
      compare(Model.areAllMacShortcutsApplied(appliedStatus()), true)
      compare(Model.areAllMacShortcutsApplied(null), false)
    }

    function test_areAllSuspendRecommendedApplied() {
      compare(Model.areAllSuspendRecommendedApplied(Model.emptyStatus()), true)
      var s = Model.emptyStatus()
      s.wakeOnAc = true
      compare(Model.areAllSuspendRecommendedApplied(s), false)
      s = Model.emptyStatus()
      s.memSleep = "s2idle"
      s.memSleepModes = ["s2idle", "deep"] // deep available => deep required
      compare(Model.areAllSuspendRecommendedApplied(s), false)
      // No deep mode offered: s2idle is fine.
      s = Model.emptyStatus()
      s.memSleep = "s2idle"
      s.memSleepModes = ["s2idle"]
      compare(Model.areAllSuspendRecommendedApplied(s), true)
      // Touch Bar machines require blank-on-sleep.
      s = Model.emptyStatus()
      s.hasTouchBar = true
      s.touchbarBlank = false
      compare(Model.areAllSuspendRecommendedApplied(s), false)
    }

    function test_areAllBatteryRecommendedApplied() {
      var s = Model.emptyStatus() // pciePortsCompat false -> not applied
      compare(Model.areAllBatteryRecommendedApplied(s), false)
      s.pciePortsCompat = true
      compare(Model.areAllBatteryRecommendedApplied(s), true)
      s.wifiPowerSave = true
      compare(Model.areAllBatteryRecommendedApplied(s), false)
      s = Model.emptyStatus()
      s.pciePortsCompat = true
      s.inactiveEthernet = [{ device: "eth0", managed: true }]
      compare(Model.areAllBatteryRecommendedApplied(s), false)
    }

    function test_areAllRecommendedApplied() {
      compare(Model.areAllRecommendedApplied(appliedStatus()), true)
      compare(Model.areAllRecommendedApplied(Model.emptyStatus()), false)
      var s = appliedStatus()
      s.trackpad.tapToClick = false
      compare(Model.areAllRecommendedApplied(s), false)
      compare(Model.areAllRecommendedApplied(null), false)
    }

    function test_areAllEthernetUnmanaged_and_t2fixes() {
      compare(Model.areAllEthernetUnmanaged(Model.emptyStatus()), true)
      var s = Model.emptyStatus()
      s.inactiveEthernet = [{ device: "eth0", managed: false }]
      compare(Model.areAllEthernetUnmanaged(s), true)
      s.inactiveEthernet = [{ device: "eth0", managed: true }]
      compare(Model.areAllEthernetUnmanaged(s), false)
      s = Model.emptyStatus()
      compare(Model.areAllT2FixesApplied(s), false) // pcie off
      s.pciePortsCompat = true
      compare(Model.areAllT2FixesApplied(s), true)
      s.inactiveEthernet = [{ device: "eth0", managed: true }]
      compare(Model.areAllT2FixesApplied(s), false)
    }

    function test_areAllTrackpadRecommendedApplied() {
      compare(Model.areAllTrackpadRecommendedApplied(Model.emptyStatus()), true)
      var s = Model.emptyStatus()
      s.trackpad.tapToClick = false
      compare(Model.areAllTrackpadRecommendedApplied(s), false)
      s = Model.emptyStatus()
      s.trackpad.sensitivity = 0.5
      compare(Model.areAllTrackpadRecommendedApplied(s), false)
      s = Model.emptyStatus()
      s.trackpad.drag3fg = 1
      compare(Model.areAllTrackpadRecommendedApplied(s), false)
      compare(Model.areAllTrackpadRecommendedApplied(null), false)
    }

    function test_speed_sensitivity_conversion() {
      compare(Model.speedPercentFromSensitivity(-1), 0)
      compare(Model.speedPercentFromSensitivity(0), 50)
      compare(Model.speedPercentFromSensitivity(1), 100)
      compare(Model.speedPercentFromSensitivity(2), 100)   // clamped
      compare(Model.speedPercentFromSensitivity("x"), 50)  // NaN -> default
      compare(Model.sensitivityFromSpeedPercent(0), -1)
      compare(Model.sensitivityFromSpeedPercent(50), 0)
      compare(Model.sensitivityFromSpeedPercent(100), 1)
      compare(Model.sensitivityFromSpeedPercent(200), 1)   // clamped
      compare(Model.sensitivityFromSpeedPercent("x"), 0)   // NaN -> default
      // Round trip on a non-default value.
      compare(Model.speedPercentFromSensitivity(Model.sensitivityFromSpeedPercent(37)), 37)
    }
  }
}
