import QtQuick
import QtQuick.Controls
import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "OmappleModel.js" as Model

BarWidget {
  id: root
  moduleName: "bramvanoploo.omarchy-t2-linux"

  property bool opened: false
  property var status: Model.emptyStatus()
  property int activeTab: 0
  readonly property string currentTabId: (tabs && tabs[activeTab] ? tabs[activeTab].id : "battery")
  property bool applying: false
  property string lastNotice: ""
  property bool limineUpdating: false
  property bool pluginActionTimedOut: false
  property bool rebootConfirmOpen: false
  property bool recommendedConfirmOpen: false
  property bool t2FixesConfirmOpen: false
  property bool speakerCalConfirmOpen: false
  property bool openedViaBarButton: false
  property bool keyRecorderOpen: false
  property string keyRecorderTaskKey: ""
  property string keyRecorderTaskName: ""
  property string keyRecorderRecordedChord: ""
  property string keyRecorderDisplayChord: ""
  property bool keyRecorderComplete: false
  property bool keyRecorderConflict: false
  property string keyRecorderConflictAction: ""
  property string keyRecorderRecommendedChord: ""
  property bool conflictDialogOpen: false
  property string conflictTargetTaskKey: ""
  property string conflictTargetTaskName: ""
  property string conflictTargetChord: ""
  property string conflictDisplacedTaskKey: ""
  property string conflictDisplacedTaskName: ""
  property string conflictDisplacedChord: ""
  property string conflictRecommendedChord: ""
  property bool conflictIsSystem: false
  property string conflictSystemAction: ""
  property string conflictSystemDefaultChord: ""
  property string conflictSystemDispatcher: ""
  property string conflictSystemArg: ""
  property string pendingConflictSystemAction: ""
  property string pendingConflictSystemDefaultChord: ""
  property string pendingConflictSystemDispatcher: ""
  property string pendingConflictSystemArg: ""
  property string pendingConflictTargetTaskKey: ""
  property string pendingConflictTargetChord: ""

  readonly property string pluginDir: Qt.resolvedUrl(".").toString().replace(/^file:\/\//, "").replace(/\/$/, "")
  readonly property string helper: pluginDir + "/scripts/omapple-helper"
  readonly property string pluginVersion: (root.status && root.status.version) ? String(root.status.version) : "1.3.0"

  readonly property color foreground: bar ? bar.foreground : Commons.Color.foreground
  readonly property color accent: Commons.Color.accent
  // The shell's Commons color singleton always defines warning,
  // so no `|| accent` fallback is needed.
  readonly property color warning: Commons.Color.warning
  readonly property color dim: Qt.darker(foreground, 1.45)
  readonly property color hairline: Util.alpha(foreground, 0.12)
  readonly property string fontFamily: bar ? bar.fontFamily : Style.font.family

  readonly property var tabs: [
    { id: "battery", title: "Battery life", icon: "󰁹", desc: "Energy & power settings" },
    { id: "suspend", title: "Suspend behaviour", icon: "󰤄", desc: "Sleep states & lid actions" },
    { id: "keybindings", title: "Keybindings", icon: "󰌌", desc: "Keyboard shortcuts & layout" },
    { id: "trackpad", title: "Trackpad", icon: "󱑣", desc: "Pointer & gesture controls" },
    { id: "sound", title: "Sound", icon: "󰕾", desc: "Audio devices & configuration" },
    { id: "plugins", title: "Plugins", icon: "󰏓", desc: "Apple community plugins" }
  ]

  property var pluginList: []
  property bool pluginsLoading: false
  property string pluginActionStatus: ""
  property string activePluginOpId: ""
  property int pluginsFetchStamp: 0
  property int pluginsFetchMinInterval: 300000
  property string pluginFilterQuery: ""
  property int pluginFilterMode: 0 // 0: All Apple Plugins, 1: Installed
  property bool filterT2Only: false
  // Cached from the status payload so the plugin list does not re-filter on
  // every poll: reading root.status here made each status write rebind every
  // plugin delegate under the cursor.
  property bool statusIsT2: true

  readonly property var filteredPlugins: {
    var list = root.pluginList || []
    if (root.filterT2Only && root.statusIsT2) {
      list = list.filter(function(p) { return Boolean(p && (p.isT2 || p.isExactT2)) })
    }
    if (root.pluginFilterMode === 1) {
      list = list.filter(function(p) { return Boolean(p && p.installed) })
    }
    if (root.pluginFilterQuery && root.pluginFilterQuery.trim() !== "") {
      var q = root.pluginFilterQuery.trim().toLowerCase()
      list = list.filter(function(p) {
        if (!p) return false
        return (p.name && p.name.toLowerCase().indexOf(q) !== -1) ||
               (p.id && p.id.toLowerCase().indexOf(q) !== -1) ||
               (p.description && p.description.toLowerCase().indexOf(q) !== -1) ||
               (p.author && p.author.toLowerCase().indexOf(q) !== -1)
      })
    }
    return list
  }

  // One tooltip for the ten shortcut rows instead of ten copies.
  function keybindingTooltip(row) {
    return row.isCustom
      ? ("Custom shortcut: " + Model.formatChordForDisplay(row.cur) + "\nClick to re-record")
      : "Record custom key combination"
  }

  function setTaskChord(statusObj, taskKey, chord) {
    var propMap = {
      keybinding_select_all: "keybindingSelectAll",
      keybinding_delete: "keybindingDelete",
      keybinding_find: "keybindingFind",
      keybinding_undo: "keybindingUndo",
      keybinding_redo: "keybindingRedo",
      keybinding_save: "keybindingSave",
      keybinding_cut: "keybindingCut",
      keybinding_reload: "keybindingReload",
      keybinding_select_address: "keybindingSelectAddress"
    }
    var prop = propMap[taskKey]
    if (!prop || !statusObj) return false
    statusObj[prop] = chord
    return true
  }

  // The keybindings tab is hidden with visible:, not a Loader, so its models
  // still re-evaluate on every status write. Both of these walk the shortcut
  // records, so they only run while that tab is the one on screen.
  readonly property var systemOverridesList: root.currentTabId === "keybindings" && root.status
    ? Model.getSystemOverridesList(root.status) : []
  readonly property var activeConflicts: root.currentTabId === "keybindings" && root.status
    ? Model.getActiveConflicts(root.status) : []

  // Stop-then-start for the shared action process: Quickshell ignores a new
  // command while a process is running, so an unguarded start silently drops
  // whatever was just clicked.
  function runAction(cmd) {
    if (actionProc.running) actionProc.running = false
    actionProc.command = cmd
    actionProc.running = true
  }

  function refresh() {
    if (statusProc.running) return
    // The keybinding map is 58 KB of the 61 KB payload and only the keybindings
    // tab reads it; speaker-calibrator probes only matter on the sound tab.
    var cmd = ["bash", helper, "status"]
    if (root.currentTabId === "keybindings") cmd.push("--keys")
    else if (root.currentTabId === "sound") cmd.push("--sound")
    statusProc.command = cmd
    statusProc.running = true
  }

  function applyStatus(raw) {
    if (!raw || typeof raw !== "string" || !raw.trim()) return
    var parsed = Model.parseStatus(raw, root.status)
    if (parsed) {
      root.statusIsT2 = parsed.isT2
      status = parsed
      if (root.opened && root.openedViaBarButton && parsed.isT2 && !parsed.t2FixesPromptShown && !Model.areAllT2FixesApplied(parsed) && !root.limineUpdating && !root.rebootConfirmOpen) {
        root.t2FixesConfirmOpen = true
      } else if (root.opened && parsed.isT2 && !parsed.recommendedPromptShown && !root.limineUpdating && !root.rebootConfirmOpen && !root.t2FixesConfirmOpen) {
        root.recommendedConfirmOpen = true
      }
    }
  }

  function applyPlugins(raw) {
    if (!raw || typeof raw !== "string" || !raw.trim()) return
    try {
      var parsed = JSON.parse(raw)
      if (parsed && parsed.plugins) {
        root.pluginList = parsed.plugins
      }
    } catch (e) {
      console.warn("Plugins JSON parse error:", e)
    }
  }

  function handleBarIconClick() {
    if (!root.opened) {
      root.openedViaBarButton = true
      root.open()
      if (root.status && root.status.isT2 && !root.status.t2FixesPromptShown && !Model.areAllT2FixesApplied(root.status) && !root.limineUpdating && !root.rebootConfirmOpen) {
        root.t2FixesConfirmOpen = true
      }
    } else {
      root.close()
    }
  }

  function toggle() {
    opened ? close() : open()
  }

  function open() {
    opened = true
    refresh()
    if (root.tabs[root.activeTab] && root.tabs[root.activeTab].id === "plugins") {
      fetchPlugins(true)
    } else {
      fetchPlugins(false)
    }
  }

  function close() {
    if (root.limineUpdating) return
    if (t2FixesConfirmOpen) {
      dismissT2FixesPrompt()
    }
    opened = false
    openedViaBarButton = false
    t2FixesConfirmOpen = false
  }

  function togglePciePortsCompat(enable) {
    if (root.limineUpdating) return
    root.limineUpdating = true
    if (root.status) {
      var s = Object.assign({}, root.status)
      s.pciePortsCompat = enable
      root.status = s
    }
    noticeTimer.stop()
    root.lastNotice = "Updating Limine boot configuration (limine-update)…"
    limineProc.command = ["bash", helper, "set", "pcie_ports_compat", enable ? "on" : "off"]
    limineProc.running = true
  }

  function setMemSleep(mode) {
    if (root.limineUpdating) return
    root.limineUpdating = true
    if (root.status) {
      var s = Object.assign({}, root.status)
      s.memSleep = mode
      root.status = s
    }
    noticeTimer.stop()
    root.lastNotice = "Updating Limine boot configuration (limine-update)…"
    limineProc.command = ["bash", helper, "set", "mem_sleep", mode]
    limineProc.running = true
  }

  function applyT2Fixes() {
    t2FixesConfirmOpen = false
    if (root.limineUpdating || limineProc.running) return
    if (actionProc.running) actionProc.running = false

    var pcieAlreadyApplied = Boolean(root.status && root.status.pciePortsCompat)
    var ethAlreadyApplied = Model.areAllEthernetUnmanaged(root.status)

    if (pcieAlreadyApplied && ethAlreadyApplied) {
      noticeTimer.stop()
      root.lastNotice = "All T2 fixes are already applied."
      noticeTimer.restart()
      return
    }

    if (root.status) {
      var s = Object.assign({}, root.status)
      s.t2FixesPromptShown = true
      if (!pcieAlreadyApplied) {
        s.pciePortsCompat = true
      }
      if (!ethAlreadyApplied && s.inactiveEthernet) {
        s.inactiveEthernet = s.inactiveEthernet.map(function(item) {
          return { device: item.device, managed: false, state: "unmanaged" }
        })
      }
      root.status = s
    }

    noticeTimer.stop()

    if (!pcieAlreadyApplied) {
      root.limineUpdating = true
      root.lastNotice = "Applying T2 fixes (updating Limine boot configuration)…"
      if (ethAlreadyApplied) {
        limineProc.command = ["bash", helper, "apply-t2-fixes", "--skip-eth"]
      } else {
        limineProc.command = ["bash", helper, "apply-t2-fixes"]
      }
      limineProc.running = true
    } else {
      if (actionProc.running) actionProc.running = false
      root.applying = true
      root.lastNotice = "Applying T2 ethernet fixes…"
      runAction(["bash", helper, "apply-t2-fixes", "--skip-pcie"])
    }
  }

  function applyRecommendedOptions() {
    recommendedConfirmOpen = false
    if (root.limineUpdating) return

    if (root.status && Model.areAllRecommendedApplied(root.status)) {
      root.lastNotice = "All recommended options are already applied."
      noticeTimer.restart()
      return
    }

    var isT2Detected = Boolean(root.status && root.status.isT2)
    var memNeedsUpdate = Boolean(root.status && root.status.memSleepModes && root.status.memSleepModes.indexOf("deep") !== -1 && root.status.memSleep !== "deep")
    var pcieNeedsUpdate = Boolean(isT2Detected && !root.status.pciePortsCompat)

    if (root.status) {
      var s = Object.assign({}, root.status)
      s.memSleep = "deep"
      s.lidAction = "suspend"
      s.clamshellMode = true
      s.wakeOnLid = true
      s.wakeOnAc = false
      s.hibernateDelay = "off"
      s.touchbarBlank = true
      s.wifiPowerSave = false
      s.audioPowerSave = true
      s.usbAutosuspend = true
      s.kbdTimeout = "1m"
      if (isT2Detected) s.pciePortsCompat = true
      s.recommendedPromptShown = true
      s.t2FixesPromptShown = true
      s.keybindingSelectAll = "SUPER + A"
      s.keybindingDelete = "SUPER + BACKSPACE"
      s.keybindingFind = "SUPER + F"
      delete s.keybindingFullscreen
      s.keybindingUndo = "SUPER + Z"
      s.keybindingRedo = "SUPER + SHIFT + Z"
      s.keybindingSave = "SUPER + S"
      s.keybindingCut = "SUPER + X"
      s.keybindingReload = "SUPER + R"
      s.keybindingSelectAddress = "SUPER + L"

      var tp = Object.assign({}, s.trackpad || Model.emptyStatus().trackpad)
      tp.naturalScroll = true
      tp.tapToClick = true
      tp.clickfingerBehavior = true
      tp.disableWhileTyping = true
      tp.scrollFactor = 1.0
      tp.middleButtonEmulation = false
      tp.tapAndDrag = true
      tp.dragLock = false
      tp.drag3fg = 0
      tp.tapButtonMap = "lrm"
      tp.flipX = false
      tp.flipY = false
      tp.sensitivity = 0.0
      tp.accelProfile = "adaptive"
      tp.leftHanded = false
      tp.swipeWorkspaces = true
      s.trackpad = tp

      var ov = Object.assign({}, s.systemKeybindingOverrides || {})
      var recChords = ["SUPER + A", "SUPER + BACKSPACE", "SUPER + F", "SUPER + Z", "SUPER + SHIFT + Z", "SUPER + S", "SUPER + X", "SUPER + R", "SUPER + L"]
      var recTaskNames = ["selectall", "forwarddelete", "delete", "find", "findindocument", "undo", "redo", "save", "cut", "universalcut", "reload", "selectaddress", "focusaddressbar", "selectaddressbar"]
      if (s.systemKeybindings) {
        for (var rc = 0; rc < recChords.length; rc++) {
          var rNorm = Model.normalizeChord(recChords[rc])
          var sysKeys = Object.keys(s.systemKeybindings)
          for (var sk = 0; sk < sysKeys.length; sk++) {
            var sysChord = sysKeys[sk]
            if (Model.normalizeChord(sysChord) === rNorm) {
              var sItem = s.systemKeybindings[sysChord]
              if (!sItem) continue
              var sAct = sItem.action || ""
              var sActNorm = sAct.toLowerCase().replace(/\s+/g, "")
              if (recTaskNames.indexOf(sActNorm) === -1) {
                var recAlt = sItem.recommendedChord || ("SUPER + ALT + " + rNorm.split("+").pop().trim())
                ov[sAct] = {
                  action: sAct,
                  defaultChord: sItem.defaultChord || sysChord,
                  currentChord: recAlt,
                  recommendedChord: recAlt,
                  dispatcher: sItem.dispatcher || "exec",
                  arg: sItem.arg || ""
                }
              }
            }
          }
        }
      }
      s.systemKeybindingOverrides = ov

      if (s.inactiveEthernet) {
        s.inactiveEthernet = s.inactiveEthernet.map(function(item) {
          return { device: item.device, managed: false, state: "unmanaged" }
        })
      }
      root.status = s
    }

    noticeTimer.stop()
    root.lastNotice = "Applying recommended power, suspend, trackpad, and keybinding settings…"
    if (memNeedsUpdate || pcieNeedsUpdate) {
      root.limineUpdating = true
      var cmd = ["bash", helper, "apply-recommended"]
      if (!isT2Detected) cmd.push("--skip-pcie")
      limineProc.command = cmd
      limineProc.running = true
    } else {
      if (actionProc.running) actionProc.running = false
      root.applying = true
      var cmd2 = ["bash", helper, "apply-recommended", "--skip-limine"]
      if (!isT2Detected) cmd2.push("--skip-pcie")
      runAction(cmd2)
    }
  }

  function applyRecommendedSuspend() {
    if (root.limineUpdating || limineProc.running) return
    noticeTimer.stop()

    if (root.status && Model.areAllSuspendRecommendedApplied(root.status)) {
      root.lastNotice = "Recommended suspend settings are already applied."
      noticeTimer.restart()
      return
    }

    var memNeedsUpdate = Boolean(root.status && root.status.memSleepModes && root.status.memSleepModes.indexOf("deep") !== -1 && root.status.memSleep !== "deep")

    if (root.status) {
      var s = Object.assign({}, root.status)
      if (s.memSleepModes && s.memSleepModes.indexOf("deep") !== -1) {
        s.memSleep = "deep"
      }
      s.lidAction = "suspend"
      s.clamshellMode = true
      s.wakeOnLid = true
      s.wakeOnAc = false
      s.hibernateDelay = "off"
      s.touchbarBlank = true
      root.status = s
    }

    root.lastNotice = "Applying recommended suspend settings…"
    if (memNeedsUpdate) {
      root.limineUpdating = true
      limineProc.command = ["bash", helper, "apply-recommended-suspend"]
      limineProc.running = true
    } else {
      if (actionProc.running) actionProc.running = false
      root.applying = true
      runAction(["bash", helper, "apply-recommended-suspend", "--skip-limine"])
    }
  }

  function resetSuspendToDefaults() {
    if (root.limineUpdating || limineProc.running) return
    root.limineUpdating = true
    noticeTimer.stop()

    if (root.status) {
      var s = Object.assign({}, root.status)
      if (s.memSleepModes && s.memSleepModes.indexOf("s2idle") !== -1) {
        s.memSleep = "s2idle"
      }
      s.lidAction = "suspend"
      s.clamshellMode = false
      s.wakeOnLid = false
      s.wakeOnAc = true
      s.hibernateDelay = "off"
      s.touchbarBlank = false
      root.status = s
    }

    root.lastNotice = "Restoring suspend settings to defaults…"
    limineProc.command = ["bash", helper, "reset-suspend-to-defaults"]
    limineProc.running = true
  }

  function applyRecommendedBattery() {
    if (root.limineUpdating || limineProc.running) return
    noticeTimer.stop()

    if (root.status && Model.areAllBatteryRecommendedApplied(root.status)) {
      root.lastNotice = "Recommended battery settings are already applied."
      noticeTimer.restart()
      return
    }

    var isT2Detected = Boolean(root.status && root.status.isT2)
    var pcieNeedsUpdate = Boolean(isT2Detected && !root.status.pciePortsCompat)

    if (root.status) {
      var s = Object.assign({}, root.status)
      s.wifiPowerSave = false
      s.audioPowerSave = true
      s.usbAutosuspend = true
      if (isT2Detected) s.pciePortsCompat = true
      s.kbdTimeout = "1m"
      if (s.inactiveEthernet) {
        s.inactiveEthernet = s.inactiveEthernet.map(function(item) {
          return { device: item.device, managed: false, state: "unmanaged" }
        })
      }
      root.status = s
    }

    root.lastNotice = "Applying recommended battery life settings…"
    if (pcieNeedsUpdate) {
      root.limineUpdating = true
      var cmd = ["bash", helper, "apply-recommended-battery"]
      if (!isT2Detected) cmd.push("--skip-pcie")
      limineProc.command = cmd
      limineProc.running = true
    } else {
      if (actionProc.running) actionProc.running = false
      root.applying = true
      var cmd = ["bash", helper, "apply-recommended-battery", "--skip-limine"]
      if (!isT2Detected) cmd.push("--skip-pcie")
      runAction(cmd)
    }
  }

  function resetBatteryToDefaults() {
    if (root.limineUpdating || limineProc.running) return
    root.limineUpdating = true
    noticeTimer.stop()

    if (root.status) {
      var s = Object.assign({}, root.status)
      s.wifiPowerSave = true
      s.audioPowerSave = false
      s.usbAutosuspend = false
      if (s.isT2) s.pciePortsCompat = false
      s.kbdTimeout = "off"
      if (s.inactiveEthernet) {
        s.inactiveEthernet = s.inactiveEthernet.map(function(item) {
          return { device: item.device, managed: true, state: "managed" }
        })
      }
      root.status = s
    }

    root.lastNotice = "Restoring battery settings to defaults…"
    limineProc.command = ["bash", helper, "reset-battery-to-defaults"]
    limineProc.running = true
  }

  function applyRecommendedTrackpad() {
    noticeTimer.stop()
    if (root.status && Model.areAllTrackpadRecommendedApplied(root.status)) {
      root.lastNotice = "Recommended trackpad settings are already applied."
      noticeTimer.restart()
      return
    }
    if (root.status) {
      var s = Object.assign({}, root.status)
      var tp = Object.assign({}, s.trackpad || Model.emptyStatus().trackpad)
      tp.naturalScroll = true
      tp.tapToClick = true
      tp.clickfingerBehavior = true
      tp.disableWhileTyping = true
      tp.scrollFactor = 1.0
      tp.middleButtonEmulation = false
      tp.tapAndDrag = true
      tp.dragLock = false
      tp.drag3fg = 0
      tp.tapButtonMap = "lrm"
      tp.flipX = false
      tp.flipY = false
      tp.sensitivity = 0.0
      tp.accelProfile = "adaptive"
      tp.leftHanded = false
      tp.swipeWorkspaces = true
      s.trackpad = tp
      root.status = s
    }
    root.lastNotice = "Applying recommended trackpad defaults…"
    if (actionProc.running) actionProc.running = false
    root.applying = true
    runAction(["bash", helper, "apply-recommended-trackpad"])
  }

  function resetTrackpadToDefaults() {
    noticeTimer.stop()
    if (root.status) {
      var s = Object.assign({}, root.status)
      var tp = Object.assign({}, s.trackpad || Model.emptyStatus().trackpad)
      tp.naturalScroll = false
      tp.tapToClick = true
      tp.clickfingerBehavior = true
      tp.disableWhileTyping = true
      tp.scrollFactor = 0.4
      tp.middleButtonEmulation = false
      tp.tapAndDrag = true
      tp.dragLock = false
      tp.drag3fg = 0
      tp.tapButtonMap = "lrm"
      tp.flipX = false
      tp.flipY = false
      tp.sensitivity = 0.0
      tp.accelProfile = "adaptive"
      tp.leftHanded = false
      tp.swipeWorkspaces = true
      s.trackpad = tp
      root.status = s
    }
    root.lastNotice = "Restoring trackpad settings to defaults…"
    runAction(["bash", helper, "reset-trackpad-to-defaults"])
  }

  function restartTrackpad() {
    noticeTimer.stop()
    root.lastNotice = "Restarting trackpad driver…"
    runAction(["bash", helper, "restart-trackpad"])
  }

  function reloadAudioServices() {
    noticeTimer.stop()
    root.lastNotice = "Reloading PipeWire & WirePlumber audio services…"
    if (actionProc.running) actionProc.running = false
    root.applying = true
    runAction(["bash", helper, "restart-audio"])
  }

  function runPromptSetting(key, val) {
    if (promptProc.running) promptProc.running = false
    promptProc.command = ["bash", helper, "set", key, val]
    promptProc.running = true
  }

  function dismissRecommendedPrompt() {
    if (root.status && !root.status.recommendedPromptShown) {
      var s = Object.assign({}, root.status)
      s.recommendedPromptShown = true
      root.status = s
    }
    runPromptSetting("recommended_prompt_shown", "true")
  }

  function dismissT2FixesPrompt() {
    if (root.status && !root.status.t2FixesPromptShown) {
      var s = Object.assign({}, root.status)
      s.t2FixesPromptShown = true
      root.status = s
    }
    runPromptSetting("t2_fixes_prompt_shown", "true")
  }

  function setOption(key, val) {
    if (key === "mem_sleep") {
      setMemSleep(val)
      return
    }
    applying = true
    noticeTimer.stop()
    lastNotice = "Applying " + key + "…"

    // Optimistically update status for instant UI feedback
    if (root.status) {
      var s = Object.assign({}, root.status)
      if (key === "epp") {
        s.epp = val
      } else if (key === "aspm") {
        s.aspm = val
      } else if (key === "wifi_powersave") {
        s.wifiPowerSave = (val === "on" || val === "true")
      } else if (key === "pcie_ports_compat") {
        s.pciePortsCompat = (val === "on" || val === "true")
      } else if (key === "ethernet_managed") {
        var parts = String(val).split(":")
        var ethDev = parts[0]
        var isEthManaged = (parts[1] === "yes" || parts[1] === "true" || parts[1] === "on")
        if (s.inactiveEthernet) {
          s.inactiveEthernet = s.inactiveEthernet.map(function(item) {
            if (item.device === ethDev) {
              return { device: item.device, managed: isEthManaged, state: isEthManaged ? "disconnected" : "unmanaged" }
            }
            return item
          })
        }
      } else if (key === "audio_powersave") {
        s.audioPowerSave = (val === "true" || val === "on")
      } else if (key === "usb_autosuspend") {
        s.usbAutosuspend = (val === "true" || val === "on")
      } else if (key === "wake_lid") {
        s.wakeOnLid = (val === "on" || val === "true")
      } else if (key === "wake_ac") {
        s.wakeOnAc = (val === "on" || val === "true")
      } else if (key === "touchbar_blank") {
        s.touchbarBlank = (val === "true" || val === "on")
      } else if (key === "lid_action") {
        s.lidAction = val
      } else if (key === "clamshell") {
        s.clamshellMode = (val === "true" || val === "on")
      } else if (key === "hibernate_delay") {
        s.hibernateDelay = val
      } else if (key === "kbd_timeout") {
        s.kbdTimeout = val
      } else if (key === "recommended_prompt_shown") {
        s.recommendedPromptShown = (val === "true" || val === "on")
      } else if (key === "keybinding_select_all") {
        s.keybindingSelectAll = val
      } else if (key === "keybinding_delete") {
        s.keybindingDelete = val
      } else if (key === "keybinding_find") {
        s.keybindingFind = val
      } else if (key === "keybinding_undo") {
        s.keybindingUndo = val
      } else if (key === "keybinding_redo") {
        s.keybindingRedo = val
      } else if (key === "keybinding_save") {
        s.keybindingSave = val
      } else if (key === "keybinding_cut") {
        s.keybindingCut = val
      } else if (key === "keybinding_reload") {
        s.keybindingReload = val
      } else if (key === "keybinding_select_address") {
        s.keybindingSelectAddress = val
      } else if (key.indexOf("trackpad_") === 0) {
        var tpKey = key.slice(9)
        var tp = Object.assign({}, s.trackpad || Model.emptyStatus().trackpad)
        if (tpKey === "natural_scroll") tp.naturalScroll = (val === "true" || val === "1" || val === "on")
        else if (tpKey === "tap_to_click") tp.tapToClick = (val === "true" || val === "1" || val === "on")
        else if (tpKey === "clickfinger_behavior") tp.clickfingerBehavior = (val === "true" || val === "1" || val === "on")
        else if (tpKey === "disable_while_typing") tp.disableWhileTyping = (val === "true" || val === "1" || val === "on")
        else if (tpKey === "middle_button_emulation") tp.middleButtonEmulation = (val === "true" || val === "1" || val === "on")
        else if (tpKey === "tap_and_drag") tp.tapAndDrag = (val === "true" || val === "1" || val === "on")
        else if (tpKey === "drag_lock") tp.dragLock = (val === "true" || val === "1" || val === "on")
        else if (tpKey === "drag_3fg") {
          tp.drag3fg = Number(val) || 0
          if (tp.drag3fg > 0) tp.swipeWorkspaces = false
        }
        else if (tpKey === "tap_button_map") tp.tapButtonMap = String(val)
        else if (tpKey === "scroll_factor") tp.scrollFactor = Number(val) || 1.0
        else if (tpKey === "sensitivity") tp.sensitivity = Number(val) || 0.0
        else if (tpKey === "accel_profile") tp.accelProfile = String(val)
        else if (tpKey === "left_handed") tp.leftHanded = (val === "true" || val === "1" || val === "on")
        else if (tpKey === "flip_x") tp.flipX = (val === "true" || val === "1" || val === "on")
        else if (tpKey === "flip_y") tp.flipY = (val === "true" || val === "1" || val === "on")
        else if (tpKey === "swipe_workspaces") {
          tp.swipeWorkspaces = (val === "true" || val === "1" || val === "on")
          if (tp.swipeWorkspaces) tp.drag3fg = 0
        }
        s.trackpad = tp
      }
      root.status = s
    }

    runAction(["bash", helper, "set", key, String(val)])
  }

  function fetchPlugins(force) {
    if (pluginsProc.running) return
    // The plugins tab fetches whenever the widget opens. Throttle forced
    // refreshes so open/close churn cannot become a request flood; the helper
    // cache TTL covers the rest.
    var now = Date.now()
    if (force && root.pluginsFetchStamp > 0
        && (now - root.pluginsFetchStamp) < root.pluginsFetchMinInterval) {
      force = false
    }
    root.pluginsFetchStamp = now
    root.pluginsLoading = true
    var args = ["bash", helper, "plugins-list"]
    if (force) args.push("--force-refresh")
    pluginsProc.command = args
    pluginsProc.running = true
    pluginsFetchWatchdog.restart()
  }

  function resolvePluginRepoUrl(repoUrl, installCommand) {
    var raw = String(repoUrl || installCommand || "").trim()
    if (raw.indexOf("omarchy plugin add") === 0) {
      var parts = raw.split(/\s+/)
      raw = parts.length > 3 ? parts[3] : ""
    }
    raw = raw.replace(/\s+--.*$/, "").trim()
    if (raw.indexOf("https://github.com/") === 0 || raw.indexOf("git@github.com:") === 0) {
      return raw
    }
    if (/^[A-Za-z0-9_.-]+\/[A-Za-z0-9_.-]+$/.test(raw)) {
      return "https://github.com/" + raw + ".git"
    }
    return ""
  }

  function installPlugin(repoUrl, pluginId) {
    if (pluginActionProc.running || !pluginId) return
    var safeRepo = resolvePluginRepoUrl(repoUrl, repoUrl)
    if (!safeRepo) {
      root.pluginActionStatus = "Install refused: repository URL must be a GitHub repository URL."
      return
    }
    root.activePluginOpId = pluginId
    root.pluginActionStatus = "Installing " + (pluginId || safeRepo) + "..."
    pluginActionProc.command = ["bash", helper, "plugin-install", safeRepo, pluginId]
    pluginActionProc.running = true
    pluginActionWatchdog.restart()
  }

  function updatePlugin(pluginId) {
    if (pluginActionProc.running || !pluginId) return
    root.activePluginOpId = pluginId
    root.pluginActionStatus = "Updating " + pluginId + "..."
    pluginActionProc.command = ["bash", helper, "plugin-update", pluginId]
    pluginActionProc.running = true
    pluginActionWatchdog.restart()
  }

  function removePlugin(pluginId) {
    if (pluginActionProc.running || !pluginId) return
    root.activePluginOpId = pluginId
    root.pluginActionStatus = "Removing " + pluginId + "..."
    pluginActionProc.command = ["bash", helper, "plugin-remove", pluginId]
    pluginActionProc.running = true
    pluginActionWatchdog.restart()
  }

  function togglePlugin(pluginId, enable) {
    if (pluginActionProc.running || !pluginId) return
    root.activePluginOpId = pluginId
    root.pluginActionStatus = (enable ? "Enabling " : "Disabling ") + pluginId + "..."

    // Optimistically update plugin state in memory for immediate knob flip
    if (root.pluginList) {
      var updated = []
      for (var i = 0; i < root.pluginList.length; i++) {
        var item = Object.assign({}, root.pluginList[i])
        if (item.id === pluginId) {
          item.enabled = enable
        }
        updated.push(item)
      }
      root.pluginList = updated
    }

    pluginActionProc.command = ["bash", helper, "plugin-toggle", pluginId, enable ? "enable" : "disable"]
    pluginActionProc.running = true
    pluginActionWatchdog.restart()
  }

  function openSpeakerCalibrator() {
    root.speakerCalConfirmOpen = true
  }

  function launchSpeakerCalibrator(setVolume50) {
    root.speakerCalConfirmOpen = false
    root.close()
    if (setVolume50) {
      speakerCalOpenProc.command = ["bash", helper, "open-speaker-calibrator", "50%"]
    } else {
      speakerCalOpenProc.command = ["bash", helper, "open-speaker-calibrator"]
    }
    speakerCalOpenProc.running = true
  }

  Process {
    id: speakerCalOpenProc
    command: ["bash", helper, "open-speaker-calibrator"]
  }

  function openExternalUrl(url) {
    var safe = String(url || "").trim()
    if (!/^https?:\/\/[^\s]+$/i.test(safe)) {
      root.lastNotice = "External URL blocked: only http(s) links are supported."
      noticeTimer.restart()
      return
    }
    root.close()
    urlOpenProc.command = ["bash", helper, "open-url", safe]
    urlOpenProc.running = true
  }

  Process {
    id: urlOpenProc
  }

  IpcHandler {
    target: "bramvanoploo.omarchy-t2-linux"
    function open(): void { root.open() }
    function close(): void { root.close() }
    function show(): void { root.open() }
    function hide(): void { root.close() }
    function toggle(): void { root.toggle() }
    function showRebootDialog(): void {
      if (root.limineUpdating || limineProc.running) return
      root.open()
      root.rebootConfirmOpen = true
    }
    function showRecommendedDialog(): void {
      if (root.limineUpdating || limineProc.running) return
      root.open()
      root.recommendedConfirmOpen = true
    }
    function applyRecommendedOptions(): void { root.applyRecommendedOptions() }
    function showT2FixesDialog(): void {
      if (root.limineUpdating || limineProc.running) return
      root.open()
      root.t2FixesConfirmOpen = true
    }
    function applyT2Fixes(): void { root.applyT2Fixes() }
    function selectTab(index: int): void {
      if (!root.tabs || index < 0 || index >= root.tabs.length) return
      root.activeTab = index
      if (root.tabs[index] && root.tabs[index].id === "plugins" && root.opened) {
        root.fetchPlugins(true)
      } else if (root.tabs[index] && root.tabs[index].id === "sound" && root.opened) {
        root.refresh()
      }
    }
    function setPluginFilter(query: string): void { root.pluginFilterQuery = query }
    function setPluginMode(mode: int): void { root.pluginFilterMode = mode }
    function setT2Filter(enable: bool): void { root.filterT2Only = enable }
    function scroll(y: real): void { flickable.contentY = y }
    function refreshPlugins(): void { root.fetchPlugins(true) }
    function togglePlugin(pluginId: string, enable: bool): void { root.togglePlugin(pluginId, enable) }
    function setOption(key: string, val: string): void { root.setOption(key, val) }
    function setMemSleep(mode: string): void { root.setMemSleep(mode) }
    function refresh(): void { root.refresh() }
    function scrollContent(y: real): void { flickable.contentY = y }
  }

  function openKeyRecorder(taskKey, taskName) {
    root.keyRecorderTaskKey = taskKey
    root.keyRecorderTaskName = taskName
    root.keyRecorderRecordedChord = ""
    root.keyRecorderDisplayChord = ""
    root.keyRecorderComplete = false
    root.keyRecorderConflict = false
    root.keyRecorderConflictAction = ""
    root.keyRecorderRecommendedChord = ""
    root.keyRecorderOpen = true
    Qt.callLater(function() {
      if (typeof keyRecorderCatcher !== "undefined" && keyRecorderCatcher) {
        keyRecorderCatcher.forceActiveFocus()
      }
    })
  }

  function confirmKeyRecording() {
    if (!root.keyRecorderComplete || !root.keyRecorderRecordedChord) return
    var chord = root.keyRecorderRecordedChord
    var task = root.keyRecorderTaskKey

    // 0. Check for conflicts before committing!
    var conflictFound = false
    var conflictAction = ""
    var conflictRec = ""

    // Check if conflicting with pending target task chord
    if (root.pendingConflictTargetChord && Model.normalizeChord(chord) === Model.normalizeChord(root.pendingConflictTargetChord)) {
      conflictFound = true
      conflictAction = Model.getTaskFriendlyName(root.pendingConflictTargetTaskKey)
      if (root.pendingConflictSystemDefaultChord) {
        conflictRec = Model.getRecommendedSystemChord(root.pendingConflictSystemDefaultChord)
      } else {
        conflictRec = Model.getRecommendedSystemChord(chord)
      }
    }

    if (!conflictFound) {
      var pConflict = Model.findPluginConflict(task, chord, root.status)
      if (pConflict) {
        conflictFound = true
        conflictAction = pConflict.name
        conflictRec = Model.getRecommendedAlternative(task, chord)
      }
    }

    if (!conflictFound) {
      var sConflict = Model.findSystemConflict(task, chord, root.status)
      if (sConflict) {
        conflictFound = true
        conflictAction = sConflict.action
        conflictRec = sConflict.recommendedChord || Model.getRecommendedAlternative(task, chord)
      }
    }

    if (conflictFound) {
      if (task.indexOf("system_override:") === 0) {
        var actName = task.substring("system_override:".length)
        if (root.status && root.status.systemKeybindingOverrides && root.status.systemKeybindingOverrides[actName] && root.status.systemKeybindingOverrides[actName].recommendedChord) {
          conflictRec = root.status.systemKeybindingOverrides[actName].recommendedChord
        }
      }
      if (!conflictRec || !conflictRec.trim()) {
        conflictRec = Model.getRecommendedSystemChord(chord)
      }
      root.keyRecorderConflict = true
      root.keyRecorderConflictAction = conflictAction
      root.keyRecorderRecommendedChord = conflictRec
      return
    }

    // 1. If recording for a system override
    if (task.indexOf("system_override:") === 0) {
      var action = task.substring("system_override:".length)
      root.keyRecorderOpen = false

      // If resolving a conflict from a pending target task
      if (root.pendingConflictTargetTaskKey && root.pendingConflictTargetChord) {
        var tKey = root.pendingConflictTargetTaskKey
        var tChord = root.pendingConflictTargetChord
        var sDef = root.pendingConflictSystemDefaultChord || chord
        var sDisp = root.pendingConflictSystemDispatcher || "exec"
        var sArg = root.pendingConflictSystemArg || ""

        root.pendingConflictTargetTaskKey = ""
        root.pendingConflictTargetChord = ""
        root.pendingConflictSystemAction = ""

        if (actionProc.running) actionProc.running = false
        root.applying = true

        if (root.status) {
          var s = Object.assign({}, root.status)
          root.setTaskChord(s, tKey, tChord)

          var ov = Object.assign({}, s.systemKeybindingOverrides || {})
          var recChord = (ov[action] && ov[action].recommendedChord) ? ov[action].recommendedChord : Model.getRecommendedSystemChord(sDef || chord);
          ov[action] = {
            action: action,
            defaultChord: sDef,
            currentChord: chord,
            recommendedChord: recChord,
            dispatcher: sDisp,
            arg: sArg
          }
          s.systemKeybindingOverrides = ov
          root.status = s
        }

        root.lastNotice = "Assigned " + Model.getTaskFriendlyName(tKey) + " (" + Model.formatChordForDisplay(tChord) + ") and set " + action + " to " + Model.formatChordForDisplay(chord)
        noticeTimer.restart()

        runAction(["bash", helper, "set-keybinding-with-system-override", tKey, tChord, action, chord, sDef, sDisp, sArg, recChord])
        return
      }

      // Standalone system override recording from changed system shortcuts list
      root.setSystemKeybinding(action, chord, root.pendingConflictSystemDefaultChord, root.pendingConflictSystemDispatcher, root.pendingConflictSystemArg)
      return
    }

    // 2. If resolving a pending intra-plugin conflict
    if (root.pendingConflictTargetTaskKey && root.pendingConflictTargetChord) {
      var tKey2 = root.pendingConflictTargetTaskKey
      var tChord2 = root.pendingConflictTargetChord
      root.pendingConflictTargetTaskKey = ""
      root.pendingConflictTargetChord = ""
      root.keyRecorderOpen = false

      if (actionProc.running) actionProc.running = false
      root.applying = true

      if (root.status) {
        var s2 = Object.assign({}, root.status)
        root.setTaskChord(s2, task, chord)
        root.setTaskChord(s2, tKey2, tChord2)

        root.status = s2
      }

      root.lastNotice = "Updated " + Model.getTaskFriendlyName(tKey2) + " (" + Model.formatChordForDisplay(tChord2) + ") and " + Model.getTaskFriendlyName(task) + " (" + Model.formatChordForDisplay(chord) + ")"
      noticeTimer.restart()

      runAction(["bash", helper, "set-keybindings", task, chord, tKey2, tChord2])
      return
    }

    // 3. Normal plugin key recording
    root.keyRecorderOpen = false
    root.setOption(task, chord)
    root.lastNotice = "Keybinding for " + Model.getTaskFriendlyName(task) + " set to " + Model.formatChordForDisplay(chord)
    noticeTimer.restart()
  }

  function applyKeyRecorderRecommended() {
    var recChord = root.keyRecorderRecommendedChord
    var task = root.keyRecorderTaskKey
    root.keyRecorderConflict = false
    root.keyRecorderOpen = false

    if (!recChord || !task) return

    // 1. If recording for a system override
    if (task.indexOf("system_override:") === 0) {
      var action = task.substring("system_override:".length)

      // If resolving a conflict from a pending target task
      if (root.pendingConflictTargetTaskKey && root.pendingConflictTargetChord) {
        var tKey = root.pendingConflictTargetTaskKey
        var tChord = root.pendingConflictTargetChord
        var sDef = root.pendingConflictSystemDefaultChord || root.keyRecorderRecordedChord
        var sDisp = root.pendingConflictSystemDispatcher || "exec"
        var sArg = root.pendingConflictSystemArg || ""

        root.pendingConflictTargetTaskKey = ""
        root.pendingConflictTargetChord = ""
        root.pendingConflictSystemAction = ""

        if (actionProc.running) actionProc.running = false
        root.applying = true

        if (root.status) {
          var s = Object.assign({}, root.status)
          root.setTaskChord(s, tKey, tChord)

          var ov = Object.assign({}, s.systemKeybindingOverrides || {})
          ov[action] = {
            action: action,
            defaultChord: sDef,
            currentChord: recChord,
            recommendedChord: recChord,
            dispatcher: sDisp,
            arg: sArg
          }
          s.systemKeybindingOverrides = ov
          root.status = s
        }

        root.lastNotice = "Assigned " + Model.getTaskFriendlyName(tKey) + " (" + Model.formatChordForDisplay(tChord) + ") and set " + action + " to " + Model.formatChordForDisplay(recChord)
        noticeTimer.restart()

        runAction(["bash", helper, "set-keybinding-with-system-override", tKey, tChord, action, recChord, sDef, sDisp, sArg, recChord])
        return
      }

      // Standalone system override recording from changed system shortcuts list
      root.setSystemKeybinding(action, recChord, root.pendingConflictSystemDefaultChord, root.pendingConflictSystemDispatcher, root.pendingConflictSystemArg, recChord)
      return
    }

    // 2. If resolving a pending intra-plugin conflict
    if (root.pendingConflictTargetTaskKey && root.pendingConflictTargetChord) {
      var tKey2 = root.pendingConflictTargetTaskKey
      var tChord2 = root.pendingConflictTargetChord
      root.pendingConflictTargetTaskKey = ""
      root.pendingConflictTargetChord = ""

      if (actionProc.running) actionProc.running = false
      root.applying = true

      if (root.status) {
        var s2 = Object.assign({}, root.status)
        root.setTaskChord(s2, task, recChord)
        root.setTaskChord(s2, tKey2, tChord2)

        root.status = s2
      }

      root.lastNotice = "Updated " + Model.getTaskFriendlyName(tKey2) + " (" + Model.formatChordForDisplay(tChord2) + ") and " + Model.getTaskFriendlyName(task) + " (" + Model.formatChordForDisplay(recChord) + ")"
      noticeTimer.restart()

      runAction(["bash", helper, "set-keybindings", task, recChord, tKey2, tChord2])
      return
    }

    // 3. Normal plugin key recording
    root.setOption(task, recChord)
    root.lastNotice = "Keybinding for " + Model.getTaskFriendlyName(task) + " set to " + Model.formatChordForDisplay(recChord)
    noticeTimer.restart()
  }

  function checkAndApplyKeybinding(taskKey, newChord) {
    // 1. Check intra-plugin conflicts
    var pluginConflict = Model.findPluginConflict(taskKey, newChord, root.status)
    if (pluginConflict) {
      root.conflictIsSystem = false
      root.conflictTargetTaskKey = taskKey
      root.conflictTargetTaskName = Model.getTaskFriendlyName(taskKey)
      root.conflictTargetChord = newChord
      root.conflictDisplacedTaskKey = pluginConflict.key
      root.conflictDisplacedTaskName = pluginConflict.name
      root.conflictDisplacedChord = pluginConflict.chord
      root.conflictRecommendedChord = Model.getRecommendedAlternative(pluginConflict.key, newChord)
      root.conflictDialogOpen = true
      Qt.callLater(function() {
        if (typeof conflictDialogCatcher !== "undefined" && conflictDialogCatcher) {
          conflictDialogCatcher.forceActiveFocus()
        }
      })
      return
    }

    // 2. Check system default keybinding conflicts
    var systemConflict = Model.findSystemConflict(taskKey, newChord, root.status)
    if (systemConflict) {
      root.conflictIsSystem = true
      root.conflictTargetTaskKey = taskKey
      root.conflictTargetTaskName = Model.getTaskFriendlyName(taskKey)
      root.conflictTargetChord = newChord
      root.conflictDisplacedTaskKey = "system_override:" + systemConflict.action
      root.conflictDisplacedTaskName = systemConflict.action
      root.conflictDisplacedChord = systemConflict.currentChord
      root.conflictRecommendedChord = systemConflict.recommendedChord
      root.conflictSystemAction = systemConflict.action
      root.conflictSystemDefaultChord = systemConflict.defaultChord || systemConflict.currentChord
      root.conflictSystemDispatcher = systemConflict.dispatcher
      root.conflictSystemArg = systemConflict.arg
      root.conflictDialogOpen = true
      Qt.callLater(function() {
        if (typeof conflictDialogCatcher !== "undefined" && conflictDialogCatcher) {
          conflictDialogCatcher.forceActiveFocus()
        }
      })
      return
    }

    root.setOption(taskKey, newChord)
    root.lastNotice = "Keybinding for " + Model.getTaskFriendlyName(taskKey) + " set to " + Model.formatChordForDisplay(newChord)
    noticeTimer.restart()
  }

  function resolveConflictWithRecommended() {
    var targetKey = root.conflictTargetTaskKey
    var targetChord = root.conflictTargetChord
    var displacedKey = root.conflictDisplacedTaskKey
    var displacedName = root.conflictDisplacedTaskName
    var displacedChord = root.conflictRecommendedChord
    var isSys = root.conflictIsSystem
    root.conflictDialogOpen = false

    if (!targetKey || !targetChord || !displacedName || !displacedChord) return

    if (actionProc.running) actionProc.running = false
    root.applying = true
    noticeTimer.stop()

    if (isSys) {
      var sysAction = root.conflictSystemAction
      var sysDef = root.conflictSystemDefaultChord || root.conflictDisplacedChord
      var sysDisp = root.conflictSystemDispatcher
      var sysArg = root.conflictSystemArg

      if (root.status) {
        var s = Object.assign({}, root.status)
        root.setTaskChord(s, targetKey, targetChord)

        var recChord = (displacedChord && displacedChord.trim()) ? displacedChord : Model.getRecommendedSystemChord(sysDef || targetChord);
        var overrides = Object.assign({}, s.systemKeybindingOverrides || {})
        overrides[sysAction] = {
          action: sysAction,
          defaultChord: sysDef,
          currentChord: displacedChord,
          recommendedChord: recChord,
          dispatcher: sysDisp,
          arg: sysArg
        }
        s.systemKeybindingOverrides = overrides
        root.status = s
      }

      root.lastNotice = "Assigned " + root.conflictTargetTaskName + " (" + Model.formatChordForDisplay(targetChord) + ") and moved " + sysAction + " to " + Model.formatChordForDisplay(displacedChord)
      noticeTimer.restart()

      runAction(["bash", helper, "set-keybinding-with-system-override", targetKey, targetChord, sysAction, displacedChord, sysDef, sysDisp, sysArg, recChord])
    } else {
      if (root.status) {
        var s2 = Object.assign({}, root.status)
        root.setTaskChord(s2, displacedKey, displacedChord)
        root.setTaskChord(s2, targetKey, targetChord)

        root.status = s2
      }

      root.lastNotice = "Updated " + root.conflictTargetTaskName + " (" + Model.formatChordForDisplay(targetChord) + ") and " + displacedName + " (" + Model.formatChordForDisplay(displacedChord) + ")"
      noticeTimer.restart()

      runAction(["bash", helper, "set-keybindings", displacedKey, displacedChord, targetKey, targetChord])
    }
  }

  function resolveConflictWithCustom() {
    var targetKey = root.conflictTargetTaskKey
    var targetChord = root.conflictTargetChord
    var displacedKey = root.conflictDisplacedTaskKey
    var displacedName = root.conflictDisplacedTaskName
    var isSys = root.conflictIsSystem
    root.conflictDialogOpen = false

    root.pendingConflictTargetTaskKey = targetKey
    root.pendingConflictTargetChord = targetChord

    if (isSys) {
      root.pendingConflictSystemAction = root.conflictSystemAction
      root.pendingConflictSystemDefaultChord = root.conflictDisplacedChord
      root.pendingConflictSystemDispatcher = root.conflictSystemDispatcher
      root.pendingConflictSystemArg = root.conflictSystemArg
      root.openKeyRecorder("system_override:" + root.conflictSystemAction, displacedName)
    } else {
      root.pendingConflictSystemAction = ""
      root.openKeyRecorder(displacedKey, displacedName)
    }
  }

  function openSystemKeyRecorder(action, defaultChord, dispatcher, arg) {
    root.pendingConflictSystemAction = action
    root.pendingConflictSystemDefaultChord = defaultChord || ""
    root.pendingConflictSystemDispatcher = dispatcher || "exec"
    root.pendingConflictSystemArg = arg || ""
    root.pendingConflictTargetTaskKey = ""
    root.pendingConflictTargetChord = ""
    root.openKeyRecorder("system_override:" + action, action)
  }

  function resetSystemKeybinding(action) {
    if (!action) return
    if (actionProc.running) actionProc.running = false
    root.applying = true

    if (root.status && root.status.systemKeybindingOverrides) {
      var s = Object.assign({}, root.status)
      var ov = Object.assign({}, s.systemKeybindingOverrides)
      delete ov[action]
      s.systemKeybindingOverrides = ov
      root.status = s
    }

    root.lastNotice = "Restored " + action + " to system default"
    noticeTimer.restart()

    runAction(["bash", helper, "reset-system-keybinding", action])
  }

  function setSystemKeybinding(action, newChord, defaultChord, dispatcher, arg, recommendedChord) {
    if (!action || !newChord) return
    if (actionProc.running) actionProc.running = false
    root.applying = true

    var effectiveDef = defaultChord || ((root.status && root.status.systemKeybindingOverrides && root.status.systemKeybindingOverrides[action]) ? root.status.systemKeybindingOverrides[action].defaultChord : newChord)
    var recChord = (recommendedChord && recommendedChord.trim()) ? recommendedChord : (((root.status && root.status.systemKeybindingOverrides && root.status.systemKeybindingOverrides[action] && root.status.systemKeybindingOverrides[action].recommendedChord) ? root.status.systemKeybindingOverrides[action].recommendedChord : "") || Model.getRecommendedSystemChord(effectiveDef || newChord))

    if (root.status) {
      var s = Object.assign({}, root.status)
      var ov = Object.assign({}, s.systemKeybindingOverrides || {})
      ov[action] = {
        action: action,
        defaultChord: effectiveDef,
        currentChord: newChord,
        recommendedChord: recChord,
        dispatcher: dispatcher || "exec",
        arg: arg || ""
      }
      s.systemKeybindingOverrides = ov
      root.status = s
    }

    root.lastNotice = "Updated " + action + " to " + Model.formatChordForDisplay(newChord)
    noticeTimer.restart()

    runAction(["bash", helper, "set-system-keybinding", action, newChord, effectiveDef || "", dispatcher || "exec", arg || "", recChord || ""])
  }

  function cancelConflictDialog() {
    root.conflictDialogOpen = false
    root.pendingConflictTargetTaskKey = ""
    root.pendingConflictTargetChord = ""
    root.pendingConflictSystemAction = ""
    root.lastNotice = "Keybinding change cancelled."
    noticeTimer.restart()
  }

  function triggerConflictResolution(conflict) {
    if (!conflict) return
    var isSys = (conflict.source === "system")
    root.conflictIsSystem = isSys
    root.conflictTargetTaskKey = conflict.taskKey1
    root.conflictTargetTaskName = conflict.action1
    root.conflictTargetChord = conflict.chord1 || conflict.chord
    root.conflictDisplacedTaskKey = isSys ? ("system_override:" + conflict.action2) : conflict.taskKey2
    root.conflictDisplacedTaskName = conflict.action2
    root.conflictDisplacedChord = conflict.chord2 || conflict.defaultChord || conflict.chord
    root.conflictRecommendedChord = conflict.recommendedChord
    if (isSys) {
      root.conflictSystemAction = conflict.action2
      root.conflictSystemDefaultChord = conflict.defaultChord || conflict.chord2 || conflict.chord
      root.conflictSystemDispatcher = conflict.dispatcher || "exec"
      root.conflictSystemArg = conflict.arg || ""
    } else {
      root.conflictSystemAction = ""
      root.conflictSystemDefaultChord = ""
    }
    root.conflictDialogOpen = true
    Qt.callLater(function() {
      if (typeof conflictDialogCatcher !== "undefined" && conflictDialogCatcher) {
        conflictDialogCatcher.forceActiveFocus()
      }
    })
  }

  function applyRecommendedKeybindings() {
    noticeTimer.stop()
    if (root.status && Model.areAllMacShortcutsApplied(root.status)) {
      root.lastNotice = "Recommended keybindings are already applied."
      noticeTimer.restart()
      return
    }

    if (actionProc.running) actionProc.running = false
    root.applying = true

    if (root.status) {
      var s = Object.assign({}, root.status)
      s.keybindingSelectAll = "SUPER + A"
      s.keybindingDelete = "SUPER + BACKSPACE"
      s.keybindingFind = "SUPER + F"
      delete s.keybindingFullscreen
      s.keybindingUndo = "SUPER + Z"
      s.keybindingRedo = "SUPER + SHIFT + Z"
      s.keybindingSave = "SUPER + S"
      s.keybindingCut = "SUPER + X"
      s.keybindingReload = "SUPER + R"
      s.keybindingSelectAddress = "SUPER + L"

      var ov = Object.assign({}, s.systemKeybindingOverrides || {})
      var recChords = ["SUPER + A", "SUPER + BACKSPACE", "SUPER + F", "SUPER + Z", "SUPER + SHIFT + Z", "SUPER + S", "SUPER + X", "SUPER + R", "SUPER + L"]
      var recTaskNames = ["selectall", "forwarddelete", "delete", "find", "findindocument", "undo", "redo", "save", "cut", "universalcut", "reload", "selectaddress", "focusaddressbar", "selectaddressbar"]
      if (s.systemKeybindings) {
        for (var rc = 0; rc < recChords.length; rc++) {
          var rNorm = Model.normalizeChord(recChords[rc])
          var sysKeys = Object.keys(s.systemKeybindings)
          for (var sk = 0; sk < sysKeys.length; sk++) {
            var sysChord = sysKeys[sk]
            if (Model.normalizeChord(sysChord) === rNorm) {
              var sItem = s.systemKeybindings[sysChord]
              if (!sItem) continue
              var sAct = sItem.action || ""
              var sActNorm = sAct.toLowerCase().replace(/\s+/g, "")
              if (recTaskNames.indexOf(sActNorm) === -1) {
                var recAlt = sItem.recommendedChord || ("SUPER + ALT + " + rNorm.split("+").pop().trim())
                ov[sAct] = {
                  action: sAct,
                  defaultChord: sItem.defaultChord || sysChord,
                  currentChord: recAlt,
                  recommendedChord: recAlt,
                  dispatcher: sItem.dispatcher || "exec",
                  arg: sItem.arg || ""
                }
              }
            }
          }
        }
      }
      s.systemKeybindingOverrides = ov
      root.status = s
    }

    root.lastNotice = "Applied recommended Mac shortcuts."
    noticeTimer.restart()

    runAction(["bash", helper, "apply-recommended-keybindings"])
  }

  function resetKeybindingsToDefaults() {
    if (actionProc.running) actionProc.running = false
    root.applying = true
    noticeTimer.stop()

    if (root.status) {
      var s = Object.assign({}, root.status)
      s.keybindingSelectAll = "CTRL + A"
      s.keybindingDelete = "DELETE"
      s.keybindingFind = "CTRL + F"
      delete s.keybindingFullscreen
      s.keybindingUndo = "CTRL + Z"
      s.keybindingRedo = "CTRL + SHIFT + Z"
      s.keybindingSave = "CTRL + S"
      s.keybindingCut = "CTRL + X"
      s.keybindingReload = "CTRL + R"
      s.keybindingSelectAddress = "CTRL + L"
      s.systemKeybindingOverrides = {}
      root.status = s
    }

    root.lastNotice = "Restored keybindings to system defaults."
    noticeTimer.restart()

    runAction(["bash", helper, "reset-keybindings-to-defaults"])
  }


  // Vertical-bar contract: the qs.Ui BarWidget base injects vertical/barSize,
  // and BarIconButton's implicit sizes already mirror barSize on the cross
  // axis — pin the same values explicitly here rather than trust the button's
  // internals on left/right bars. The panel is a centered overlay window, so
  // nothing in this widget depends on root.fixedEdge.
  implicitWidth: vertical ? barSize : button.implicitWidth
  implicitHeight: vertical ? button.implicitHeight : barSize

  onActiveTabChanged: {
    if (root.tabs[root.activeTab] && root.tabs[root.activeTab].id === "plugins" && opened) {
      root.fetchPlugins(true)
    }
    // The keybinding map and speaker-calibrator probe are only fetched while
    // their tabs are open, so switching to them asks for them straight away.
    if ((root.currentTabId === "keybindings" || root.currentTabId === "sound") && opened) {
      refreshTimer.restart()
    }
  }

  onOpenedChanged: {
    if (opened) {
      refresh()
      if (root.tabs[root.activeTab] && root.tabs[root.activeTab].id === "plugins") {
        fetchPlugins(true)
      } else {
        fetchPlugins(false)
      }
      if (root.openedViaBarButton && root.status && root.status.isT2 && !root.status.t2FixesPromptShown && !Model.areAllT2FixesApplied(root.status) && !root.limineUpdating && !root.rebootConfirmOpen) {
        root.t2FixesConfirmOpen = true
      } else if (root.status && root.status.isT2 && !root.status.recommendedPromptShown && !root.limineUpdating && !root.rebootConfirmOpen && !root.t2FixesConfirmOpen) {
        root.recommendedConfirmOpen = true
      }
    } else {
      if (root.t2FixesConfirmOpen) {
        root.dismissT2FixesPrompt()
      }
      root.openedViaBarButton = false
      root.t2FixesConfirmOpen = false
      root.keyRecorderOpen = false
      root.conflictDialogOpen = false
      root.lastNotice = ""
      noticeTimer.stop()
    }
  }

  Component.onCompleted: {
    refresh()
    fetchPlugins()
    // If the shell died while the recorder was open, Hyprland is still inside
    // the omapple_record submap and normal keys look dead. Clear it.
    exitRecordSubmap()
  }

  Component.onDestruction: {
    if (root.keyRecorderOpen) {
      root.exitRecordSubmap()
    }
  }

  // Process to fetch JSON status
  Process {
    id: statusProc
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: root.applyStatus(text)
    }
    onStarted: statusWatchdog.restart()
    onExited: function(exitCode) {
      statusWatchdog.stop()
      // Without this a failed or half-written payload keeps the previous
      // status on screen with no sign that it went stale.
      if (exitCode !== 0) {
        root.lastNotice = "Status check failed (exit code " + exitCode + ")."
        noticeTimer.restart()
      }
    }
  }

  // A full status run forks python/jq/nmcli/iw and probes CPU, NetworkManager
  // and limine. The closed panel only shows the battery, so poll that alone.
  Process {
    id: batteryProc
    command: ["bash", helper, "battery"]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: root.applyBattery(text)
    }
  }

  function applyBattery(raw) {
    if (!raw || !raw.trim() || !root.status) return
    try {
      var bat = JSON.parse(raw)
      if (!bat || typeof bat !== "object") return
      var s = Object.assign({}, root.status)
      s.battery = bat
      root.status = s
    } catch (e) {
      console.warn("Battery JSON parse error:", e)
    }
  }

  function refreshBattery() {
    if (!batteryProc.running) batteryProc.running = true
  }

  // Wall-clock ceilings. A stalled D-Bus call, a pkexec waiting for an agent
  // that is not running, or a hyprctl socket that never answers would else
  // pin the applying state on screen until the shell restarts.
  Timer {
    id: statusWatchdog
    interval: 15000
    repeat: false
    onTriggered: {
      if (statusProc.running) statusProc.running = false
      root.lastNotice = "Status check timed out."
      noticeTimer.restart()
    }
  }

  // Process that only records that a start-up prompt was dismissed. It is kept
  // off actionProc so closing the panel cannot cut an apply in half.
  Process {
    id: promptProc
    stderr: StdioCollector { waitForEnd: true }
  }

  // Process to execute mutation actions
  Process {
    id: actionProc
    stderr: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        if (text && text.trim().length > 0) {
          console.warn("T2 action error:", text)
        }
      }
    }
    onStarted: actionWatchdog.restart()
    onExited: function(exitCode) {
      actionWatchdog.stop()
      root.applying = false
      if (exitCode === 0) {
        root.lastNotice = "Changes saved."
      } else {
        root.lastNotice = "Operation cancelled or failed."
      }
      noticeTimer.restart()
      refreshTimer.restart()
    }
  }

  // A settings write or a pkexec'd apply should finish in well under a minute;
  // hyprctl reloads and audio restarts are the slowest part of this path.
  Timer {
    id: actionWatchdog
    interval: 60000
    repeat: false
    onTriggered: {
      if (actionProc.running) actionProc.running = false
      root.applying = false
      root.lastNotice = "Operation timed out."
      noticeTimer.restart()
    }
  }

  // Process to execute bootloader update (limine-update)
  Process {
    id: limineProc
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        root.lastNotice = "Boot configuration updated."
      }
    }
    stderr: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        if (text && text.trim().length > 0) {
          console.warn("limine-update output:", text)
        }
      }
    }
    onStarted: limineWatchdog.restart()
    onExited: function(exitCode) {
      limineWatchdog.stop()
      root.limineUpdating = false
      if (exitCode === 0) {
        root.lastNotice = "Limine boot configuration updated successfully."
        root.rebootConfirmOpen = true
      } else {
        root.lastNotice = "limine-update failed (exit code " + exitCode + ")."
      }
      noticeTimer.restart()
      refreshTimer.restart()
    }
  }

  // Boot entry rewrites are slow and can block on a disk that is not there;
  // without a ceiling limineUpdating would keep the panel busy forever.
  Timer {
    id: limineWatchdog
    interval: 300000
    repeat: false
    onTriggered: {
      if (limineProc.running) limineProc.running = false
      root.limineUpdating = false
      root.lastNotice = "Boot configuration update timed out."
      noticeTimer.restart()
    }
  }

  // Process to reboot computer
  Process {
    id: rebootProc
    command: ["systemctl", "reboot"]
  }

  // Process to fetch plugins catalog
  Process {
    id: pluginsProc
    stdout: StdioCollector {
      id: pluginsStdout
      waitForEnd: true
      onStreamFinished: {
        root.pluginsLoading = false
        root.applyPlugins(pluginsStdout.text)
      }
    }
    onExited: function(exitCode) {
      pluginsFetchWatchdog.stop()
      root.pluginsLoading = false
    }
  }

  // Wall-clock ceiling for a catalog fetch. The helper bounds the response
  // size and its own read budget (CATALOG_FETCH_BUDGET, 45 s); this sits above
  // that so the helper always wins the race and removes its own temp file -
  // killing it mid-write used to leave a ~13 MB orphan in the cache dir.
  Timer {
    id: pluginsFetchWatchdog
    interval: 50000
    repeat: false
    onTriggered: {
      if (pluginsProc.running) {
        pluginsProc.running = false
      }
      if (root.pluginsLoading) {
        root.pluginsLoading = false
        root.lastNotice = "Plugin catalog request timed out. Using cached results."
        noticeTimer.restart()
      }
    }
  }

  // Ceiling for install/update/remove/toggle. Git clones are slow, so this
  // only fires on a genuinely stuck operation.
  Timer {
    id: pluginActionWatchdog
    interval: 180000
    repeat: false
    onTriggered: {
      if (pluginActionProc.running) {
        root.pluginActionTimedOut = true
        pluginActionProc.running = false
        root.activePluginOpId = ""
        root.pluginActionStatus = "Plugin operation timed out."
      }
    }
  }

  // Process to execute plugin actions
  Process {
    id: pluginActionProc
    stdout: StdioCollector {
      id: pluginActionStdout
      waitForEnd: true
    }
    stderr: StdioCollector {
      id: pluginActionStderr
      waitForEnd: true
    }
    onStarted: {
      root.pluginActionTimedOut = false
      pluginActionWatchdog.restart()
    }
    onExited: function(exitCode) {
      pluginActionWatchdog.stop()
      if (root.pluginActionTimedOut) {
        root.pluginActionTimedOut = false
        return
      }
      var opId = root.activePluginOpId
      root.activePluginOpId = ""
      var msg = ""
      if (pluginActionStdout.text && pluginActionStdout.text.trim()) {
        try {
          var res = JSON.parse(pluginActionStdout.text)
          if (res.message) msg = res.message
          else if (res.error) msg = res.error
        } catch (e) {
          msg = pluginActionStdout.text.trim()
        }
      }
      if (!msg && pluginActionStderr.text && pluginActionStderr.text.trim()) {
        msg = pluginActionStderr.text.trim()
      }
      if (exitCode === 0) {
        root.pluginActionStatus = msg || "Plugin operation completed successfully."
      } else {
        root.pluginActionStatus = msg || ("Plugin operation failed (exit code " + exitCode + ").")
      }
      root.fetchPlugins(true)
      root.refresh()
    }
  }


  // Process to manage key recording compositor submap
  Process {
    id: submapProc
  }

  function enterRecordSubmap() {
    if (submapProc.running) submapProc.running = false
    submapProc.command = ["bash", helper, "start-key-record"]
    submapProc.running = true
  }

  function exitRecordSubmap() {
    if (submapProc.running) submapProc.running = false
    submapProc.command = ["bash", helper, "stop-key-record"]
    submapProc.running = true
  }

  onKeyRecorderOpenChanged: {
    if (root.keyRecorderOpen) {
      root.enterRecordSubmap()
    } else {
      root.exitRecordSubmap()
    }
  }

  Timer {
    id: refreshTimer
    interval: 600
    repeat: false
    onTriggered: root.refresh()
  }

  Timer {
    id: noticeTimer
    interval: 6000
    repeat: false
    onTriggered: root.lastNotice = ""
  }

  Timer {
    // Poll cost is a full helper run (hardware probes + JSON), so the closed
    // interval is deliberately long: the panel refreshes on open, on tab
    // change and after every action anyway.
    interval: root.opened ? 4000 : 60000
    running: true
    repeat: true
    onTriggered: root.opened ? root.refresh() : root.refreshBattery()
  }

  // --- Bar Icon Button ---
  // Keyboard-capable variant of qs.Ui ToggleSwitch. The shell's own `Toggle`
  // row owns keyboard/focus for labeled rows; this panel's cards keep custom
  // layouts (sliders, badges beside the switch), so the switch takes on the
  // same keys, focus ring (via hasCursor) and accessible role itself. Call
  // sites pass the toggle action through `action` instead of onToggled.
  component KbdSwitch: ToggleSwitch {
    id: kbd
    signal activated()
    // Mouse is blocked by the limine overlay's MouseArea; Keys handlers sit
    // on this item and would bypass it, so mirror the overlay's condition.
    readonly property bool overlayBlocked: root.limineUpdating || limineProc.running
    activeFocusOnTab: true
    // Ring tracks activeFocus like qs.Ui Toggle's does: it stays up while the
    // switch holds focus, keyboard or click alike.
    hasCursor: activeFocus
    Accessible.role: Accessible.CheckBox
    onToggled: activated()
    // isAutoRepeat guard: Space auto-repeats on Linux, and holding it would
    // flip-flop the setting ~30x/s and end on an indeterminate value.
    Keys.onSpacePressed: function(event) { if (!event.isAutoRepeat && !busy && !overlayBlocked) activated() }
    Keys.onReturnPressed: function(event) { if (!event.isAutoRepeat && !busy && !overlayBlocked) activated() }
    Keys.onEnterPressed: function(event) { if (!event.isAutoRepeat && !busy && !overlayBlocked) activated() }

    // Flickable does not scroll to keyboard focus; bring ourselves into view.
    onActiveFocusChanged: {
      if (!activeFocus) return
      let p = kbd.parent
      while (p) {
        if (typeof p.ensureVisible === "function") { // ListView
          const pt = kbd.mapToItem(p.contentItem, 0, 0)
          p.ensureVisible(pt.x, pt.y, kbd.width, kbd.height)
          return
        }
        if (p.contentY !== undefined && p.contentHeight !== undefined) { // Flickable (no ensureVisible)
          const pt = kbd.mapToItem(p.contentItem, 0, 0)
          let y = p.contentY
          if (pt.y < y) y = pt.y
          else if (pt.y + kbd.height > y + p.height) y = pt.y + kbd.height - p.height
          p.contentY = Math.max(0, Math.min(y, p.contentHeight - p.height))
          return
        }
        p = p.parent
      }
    }
  }

  BarIconButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: Model.barIcon(root.status)
    tooltipText: Model.tooltip(root.status)
    onPressed: function(btn) {
      root.handleBarIconClick()
    }
  }

  // --- Main Settings Panel Window (Overlay, Centered, Large) ---
  PanelWindow {
    id: centerPanelWindow
    visible: root.opened
    screen: button && button.QsWindow && button.QsWindow.window ? button.QsWindow.window.screen : null
    anchors { top: true; bottom: true; left: true; right: true }
    color: "transparent"
    WlrLayershell.namespace: "omarchy-t2-panel"
    WlrLayershell.layer: WlrLayer.Overlay
    WlrLayershell.keyboardFocus: root.opened ? WlrKeyboardFocus.Exclusive : WlrKeyboardFocus.None
    exclusionMode: ExclusionMode.Ignore

    onVisibleChanged: {
      if (visible) {
        Qt.callLater(function() {
          if (centerPanelWindow.visible) panelKeyCatcher.forceActiveFocus()
        })
      }
    }

    Item {
      id: panelKeyCatcher
      anchors.fill: parent
      focus: true

      // Enter fade; opacity-only so nothing re-layouts, and at rest opacity
      // stays 1 (no subtree compositing) - only the 250 ms fade costs.
      // shortcut: exit stays instant - PanelWindow flips `visible` with
      // root.opened, so an exit fade would need delayed-unhide state.
      OpacityAnimator {
        target: panelKeyCatcher
        from: 0; to: 1
        duration: 250
        easing.type: Easing.OutCubic
        running: root.opened
      }

      Keys.onPressed: function(event) {
        if (root.keyRecorderOpen) {
          event.accepted = false
          return
        }
        if (root.limineUpdating || limineProc.running) {
          event.accepted = true
          return
        }
        if (root.rebootConfirmOpen) {
          if (event.key === Qt.Key_Escape) {
            root.rebootConfirmOpen = false
            event.accepted = true
            return
          }
        }
        if (root.t2FixesConfirmOpen) {
          if (event.key === Qt.Key_Escape) {
            root.t2FixesConfirmOpen = false
            root.dismissT2FixesPrompt()
            event.accepted = true
            return
          }
        }
        if (root.recommendedConfirmOpen) {
          if (event.key === Qt.Key_Escape) {
            root.recommendedConfirmOpen = false
            root.dismissRecommendedPrompt()
            event.accepted = true
            return
          }
        }
        if (root.conflictDialogOpen) {
          if (event.key === Qt.Key_Escape) {
            root.cancelConflictDialog()
            event.accepted = true
            return
          }
          if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
            root.resolveConflictWithRecommended()
            event.accepted = true
            return
          }
        }
        if (root.speakerCalConfirmOpen) {
          if (event.key === Qt.Key_Escape) {
            root.speakerCalConfirmOpen = false
            event.accepted = true
            return
          }
          if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
            root.launchSpeakerCalibrator(true)
            event.accepted = true
            return
          }
        }
        if (event.key === Qt.Key_Escape) {
          root.close()
          event.accepted = true
        }
      }

      // Backdrop scrim: Clicking outside closes the panel
      Rectangle {
        anchors.fill: parent
        color: Qt.rgba(0, 0, 0, 0.65)

        MouseArea {
          anchors.fill: parent
          onClicked: {
            if (!root.limineUpdating && !limineProc.running && !root.rebootConfirmOpen && !root.recommendedConfirmOpen && !root.t2FixesConfirmOpen && !root.keyRecorderOpen && !root.conflictDialogOpen && !root.speakerCalConfirmOpen) {
              root.close()
            }
          }
        }

        // Centered Card (Large, 968x682)
        BorderSurface {
          id: mainCard
          anchors.centerIn: parent
          width: Math.min(Style.space(968), parent.width - Style.space(48))
          height: Math.min(Style.space(682), parent.height - Style.space(48))
          color: Commons.Color.popups.background
          borderSpec: Border.flat(Commons.Color.accent, Style.normalBorderWidth)
          radius: Style.cornerRadius

          // Click absorption so clicks inside card don't dismiss backdrop
          MouseArea {
            anchors.fill: parent
            onClicked: {}
          }

          Item {
            id: panelInner
            anchors.fill: parent
            anchors.margins: Style.space(24)

            Column {
              id: panelMainCol
              anchors.fill: parent
              spacing: Style.space(14)

              // Panel Header
              Item {
                id: panelHeader
                width: parent.width
                height: Style.space(42)

                Row {
                  anchors.left: parent.left
                  anchors.verticalCenter: parent.verticalCenter
                  spacing: Style.space(14)

                  Rectangle {
                    width: Style.space(38)
                    height: Style.space(38)
                    radius: Style.cornerRadius
                    color: Util.alpha(Commons.Color.accent, 0.16)
                    anchors.verticalCenter: parent.verticalCenter

                    Text {
                      anchors.centerIn: parent
                      text: ""
                      color: Commons.Color.accent
                      font.family: root.fontFamily
                      font.pixelSize: Style.font.title
                    }
                  }

                  Column {
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: Style.space(2)

                    Row {
                      spacing: Style.space(6)

                      Text {
                        id: omappleTitle
                        text: "OmApple"
                        color: root.foreground
                        font.family: root.fontFamily
                        font.pixelSize: Style.font.title
                        font.bold: true
                      }

                      Text {
                        text: "v" + (root.pluginVersion.startsWith("v") ? root.pluginVersion.slice(1) : root.pluginVersion)
                        color: root.dim
                        font.family: root.fontFamily
                        font.pixelSize: Style.font.caption
                        font.bold: true
                        anchors.baseline: omappleTitle.baseline
                      }
                    }

                    Text {
                      text: root.status.model + " · " + root.status.chip
                      color: root.dim
                      font.family: root.fontFamily
                      font.pixelSize: Style.font.caption
                    }
                  }
                }

                Row {
                  anchors.right: parent.right
                  anchors.verticalCenter: parent.verticalCenter
                  spacing: Style.space(8)

                  PanelActionButton {
                    iconText: "󰑐"
                    tooltipText: "Refresh hardware readings"
                    foreground: root.foreground
                    fontFamily: root.fontFamily
                    fontSize: Style.font.subtitle
                    size: Style.space(30)
                    enabled: !root.limineUpdating
                    onClicked: root.refresh()
                  }

                  PanelActionButton {
                    iconText: "󰅖"
                    tooltipText: "Close panel (Esc)"
                    foreground: root.foreground
                    fontFamily: root.fontFamily
                    fontSize: Style.font.subtitle
                    size: Style.space(30)
                    enabled: !root.limineUpdating
                    onClicked: root.close()
                  }
                }
              }

              PanelSeparator {
                id: panelSep
                width: parent.width
                foreground: root.foreground
              }

              // Two-column layout: Left = Vertical Tabs, Right = Category Content
              Row {
                id: bodyRow
                width: parent.width
                height: parent.height - panelHeader.height - panelSep.height - (panelMainCol.spacing * 2)
                spacing: Style.space(20)

              // -------------------------------------------------------------
              // Left Sidebar: Vertical Tabs & Hardware Info
              // -------------------------------------------------------------
              Item {
                id: verticalTabsCol
                width: Style.space(242)
                height: parent.height

                // Top: Navigation Tabs
                Column {
                  id: navTabsCol
                  anchors.left: parent.left
                  anchors.right: parent.right
                  anchors.top: parent.top
                  spacing: Style.space(8)

                  Repeater {
                    model: root.tabs

                    delegate: BorderSurface {
                      id: tabButton
                      width: navTabsCol.width
                      height: Style.space(54)
                      radius: Style.cornerRadius

                      readonly property bool active: root.activeTab === index
                      readonly property bool hovered: tabMouseArea.containsMouse

                      color: active
                        ? Style.selectedFillFor(root.foreground, root.accent)
                        : (hovered ? Style.hoverFillFor(root.foreground, root.accent) : "transparent")

                      borderSpec: active
                        ? Border.flat(root.accent, Style.normalBorderWidth)
                        : (hovered ? Border.controlSpec("hover-cursor", root.foreground, root.accent) : Border.controlSpec("normal", root.foreground, root.accent))

                      // Left active accent strip
                      Rectangle {
                        anchors.left: parent.left
                        anchors.leftMargin: Style.space(3)
                        anchors.verticalCenter: parent.verticalCenter
                        width: Style.space(4)
                        height: Style.space(34)
                        radius: 2
                        color: root.accent
                        visible: tabButton.active
                      }

                      Row {
                        anchors.fill: parent
                        anchors.leftMargin: Style.space(14)
                        anchors.rightMargin: Style.space(12)
                        spacing: Style.space(12)

                        Text {
                          anchors.verticalCenter: parent.verticalCenter
                          text: modelData.icon
                          color: tabButton.active ? root.accent : root.foreground
                          font.family: root.fontFamily
                          font.pixelSize: Style.font.title
                        }

                        Column {
                          anchors.verticalCenter: parent.verticalCenter
                          width: parent.width - Style.space(42)
                          spacing: Style.space(2)

                          Text {
                            width: parent.width
                            text: modelData.title
                            color: tabButton.active ? root.foreground : root.dim
                            font.family: root.fontFamily
                            font.pixelSize: Style.font.body
                            font.bold: tabButton.active
                            elide: Text.ElideRight
                          }

                          Text {
                            width: parent.width
                            text: modelData.desc
                            color: Qt.darker(root.foreground, 1.55)
                            font.family: root.fontFamily
                            font.pixelSize: Style.font.caption
                            elide: Text.ElideRight
                          }
                        }
                      }

                      MouseArea {
                        id: tabMouseArea
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: {
                          root.activeTab = index
                          if (root.tabs[index] && root.tabs[index].id === "plugins") {
                            root.fetchPlugins(true)
                          } else if (root.tabs[index] && root.tabs[index].id === "sound") {
                            root.refresh()
                          }
                        }
                      }
                    }
                  }
                }

                // Bottom: "Apply T2 fixes only" + "Apply recommended options" button + T2 Subsystem summary
                Column {
                  id: sidebarFooterCol
                  anchors.left: parent.left
                  anchors.right: parent.right
                  anchors.bottom: parent.bottom
                  spacing: Style.space(8)

                  Button {
                    id: applyT2FixesBtn
                    visible: Boolean(root.status && root.status.isT2 && !Model.areAllT2FixesApplied(root.status))
                    width: parent.width
                    height: Style.space(36)
                    text: "Apply T2 fixes only"
                    iconText: ""
                    bordered: true
                    accent: root.accent
                    fontSize: Style.font.bodySmall
                    horizontalPadding: Style.space(8)
                    onClicked: {
                      root.t2FixesConfirmOpen = true
                    }
                  }

                  Button {
                    id: applyRecommendedBtn
                    width: parent.width
                    height: Style.space(36)
                    text: "Apply recommended options"
                    iconText: "󰁨"
                    bordered: true
                    accent: root.accent
                    fontSize: Style.font.bodySmall
                    horizontalPadding: Style.space(8)
                    onClicked: {
                      root.recommendedConfirmOpen = true
                    }
                  }

                  // Hardware Summary in sidebar footer
                  BorderSurface {
                    width: parent.width
                    implicitHeight: hwSummaryCol.implicitHeight + Style.space(20)
                    height: implicitHeight
                    color: Util.alpha(root.foreground, 0.04)
                    radius: Style.cornerRadius

                    Column {
                      id: hwSummaryCol
                      anchors.left: parent.left
                      anchors.right: parent.right
                      anchors.top: parent.top
                      anchors.margins: Style.space(10)
                      spacing: Style.space(4)

                      Text {
                        text: (root.status && root.status.isT2) ? "T2 SUBSYSTEM" : ((root.status && root.status.isApple) ? "APPLE HARDWARE" : "SYSTEM HARDWARE")
                        color: root.accent
                        font.family: root.fontFamily
                        font.pixelSize: Style.font.caption
                        font.bold: true
                        font.letterSpacing: 0.8
                      }

                      Text {
                        text: "Model: " + (root.status.model || "Unknown Device")
                        color: root.dim
                        font.family: root.fontFamily
                        font.pixelSize: Style.font.caption
                        elide: Text.ElideRight
                        width: parent.width
                      }

                      // T2 Case: Kernel & Chip details
                      Text {
                        visible: Boolean(root.status && root.status.isT2)
                        text: "Kernel: " + (root.status.kernel || "T2 Patched")
                        color: root.dim
                        font.family: root.fontFamily
                        font.pixelSize: Style.font.caption
                        elide: Text.ElideRight
                        width: parent.width
                      }

                      Text {
                        visible: Boolean(root.status && root.status.isT2)
                        text: "Chip: " + (root.status.chip || "Apple T2 (106b:1801)")
                        color: root.dim
                        font.family: root.fontFamily
                        font.pixelSize: Style.font.caption
                        elide: Text.ElideRight
                        width: parent.width
                      }

                      // Non-T2 Case: CPU, Platform, and Kernel
                      Text {
                        visible: !Boolean(root.status && root.status.isT2)
                        text: "CPU: " + (root.status.cpu || "Standard Processor")
                        color: root.dim
                        font.family: root.fontFamily
                        font.pixelSize: Style.font.caption
                        elide: Text.ElideRight
                        width: parent.width
                      }

                      Text {
                        visible: !Boolean(root.status && root.status.isT2)
                        text: "Kernel: " + (root.status.kernel || "Linux")
                        color: root.dim
                        font.family: root.fontFamily
                        font.pixelSize: Style.font.caption
                        elide: Text.ElideRight
                        width: parent.width
                      }

                      Text {
                        visible: !Boolean(root.status && root.status.isT2)
                        text: (root.status && root.status.isApple) ? "Platform: Apple (Non-T2)" : ("Subsystem: " + (root.status.chip || (root.status.arch ? root.status.arch : "Standard PC")))
                        color: root.dim
                        font.family: root.fontFamily
                        font.pixelSize: Style.font.caption
                        elide: Text.ElideRight
                        width: parent.width
                      }
                    }
                  }
                }
              }

              // Vertical Separator
              Rectangle {
                width: 1
                height: parent.height
                color: root.hairline
              }

              // -------------------------------------------------------------
              // Right Content Area: Options for Active Tab
              // -------------------------------------------------------------
              Item {
                id: contentArea
                width: parent.width - verticalTabsCol.width - (bodyRow.spacing * 2) - 1
                height: parent.height
                clip: true

                Flickable {
                  id: flickable
                  anchors.fill: parent
                  contentWidth: width
                  contentHeight: optionsColumn.implicitHeight + Style.space(24)
                  boundsBehavior: Flickable.StopAtBounds
                  flickableDirection: Flickable.VerticalFlick
                  interactive: contentHeight > height
                  ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }

                  Connections {
                    target: root
                    function onActiveTabChanged() { flickable.contentY = 0 }
                    function onOpenedChanged() { if (root.opened) flickable.contentY = 0 }
                  }

                  Column {
                    id: optionsColumn
                    width: flickable.width - Style.space(14)
                    spacing: Style.space(14)

                    // The polkit rule is what lets a privileged apply run
                    // without an admin prompt, and nothing installs it for the
                    // user, so say so once at the top of every tab.
                    Text {
                      visible: Boolean(root.status) && root.status.helperInstalled === false
                      width: parent.width
                      wrapMode: Text.WordWrap
                      text: "󰀪 System helper not installed. Run  sudo " + root.pluginDir + "/setup-system  once and these changes apply without a password prompt."
                      color: root.warning
                      font.family: root.fontFamily
                      font.pixelSize: Style.font.caption
                      font.letterSpacing: 0.8
                    }

                    // Category Title Header
                    Item {
                      width: parent.width
                      height: Math.max(Style.space(38), tabRecBtn.implicitHeight)

                      Column {
                        anchors.left: parent.left
                        anchors.right: tabRecRow.left
                        anchors.rightMargin: Style.space(12)
                        anchors.verticalCenter: parent.verticalCenter
                        spacing: Style.space(2)

                        Text {
                          text: (root.tabs && root.tabs[root.activeTab]) ? root.tabs[root.activeTab].title.toUpperCase() : ""
                          color: root.accent
                          font.family: root.fontFamily
                          font.pixelSize: Style.font.subtitle
                          font.bold: true
                          font.letterSpacing: 1.0
                        }

                        Text {
                          text: root.currentTabId === "battery"
                            ? "Optimize power consumption, battery health, and background device drain."
                            : (root.currentTabId === "suspend"
                                ? "Fine-tune sleep modes, lid behavior, and wake triggers for your MacBook."
                                : (root.currentTabId === "keybindings"
                                    ? "Configure Apple keyboard shortcuts, function keys, and layout options."
                                    : (root.currentTabId === "trackpad"
                                        ? "Configure pointer speed, natural scrolling, Force Touch gestures, and palm rejection for the Apple internal trackpad."
                                        : (root.currentTabId === "sound"
                                            ? "Manage Apple audio outputs, power saving, and sound profiles."
                                            : "Discover, install, update, and remove Apple community plugins from plugins.omarchy.org."))))
                          color: root.dim
                          font.family: root.fontFamily
                          font.pixelSize: Style.font.caption
                          elide: Text.ElideRight
                          width: parent.width
                        }
                      }

                      Row {
                        id: tabRecRow
                        anchors.right: parent.right
                        anchors.verticalCenter: parent.verticalCenter
                        spacing: Style.space(10)

                        Text {
                          visible: root.lastNotice !== ""
                          text: root.lastNotice
                          color: Commons.Color.accent
                          font.family: root.fontFamily
                          font.pixelSize: Style.font.caption
                          anchors.verticalCenter: parent.verticalCenter
                        }

                        Button {
                          id: tabRecBtn
                          visible: root.currentTabId === "battery" || root.currentTabId === "suspend" || root.currentTabId === "keybindings" || root.currentTabId === "trackpad"
                          anchors.verticalCenter: parent.verticalCenter

                          readonly property bool allApplied: {
                            if (root.currentTabId === "battery") return Model.areAllBatteryRecommendedApplied(root.status)
                            if (root.currentTabId === "suspend") return Model.areAllSuspendRecommendedApplied(root.status)
                            if (root.currentTabId === "keybindings") return Model.areAllMacShortcutsApplied(root.status)
                            if (root.currentTabId === "trackpad") return Model.areAllTrackpadRecommendedApplied(root.status)
                            return false
                          }

                          iconText: allApplied ? "󰁌" : (root.currentTabId === "keybindings" ? "" : (root.currentTabId === "trackpad" ? "󱑣" : (root.currentTabId === "battery" ? "󰁹" : "󰤄")))
                          text: allApplied ? "Reset to Defaults" : "Apply Recommended Options"
                          tooltipText: allApplied
                            ? ("Reset " + (root.tabs && root.tabs[root.activeTab] ? root.tabs[root.activeTab].title.toLowerCase() : "tab") + " to system defaults")
                            : ("Set " + (root.tabs && root.tabs[root.activeTab] ? root.tabs[root.activeTab].title.toLowerCase() : "tab") + " to recommended options")
                          bordered: true
                          fontSize: Style.font.caption
                          iconSize: Style.font.bodySmall
                          height: Style.space(30)
                          accent: root.accent
                          enabled: !root.limineUpdating
                          onClicked: {
                            if (root.currentTabId === "battery") {
                              if (allApplied) root.resetBatteryToDefaults(); else root.applyRecommendedBattery();
                            } else if (root.currentTabId === "suspend") {
                              if (allApplied) root.resetSuspendToDefaults(); else root.applyRecommendedSuspend();
                            } else if (root.currentTabId === "keybindings") {
                              if (allApplied) root.resetKeybindingsToDefaults(); else root.applyRecommendedKeybindings();
                            } else if (root.currentTabId === "trackpad") {
                              if (allApplied) root.resetTrackpadToDefaults(); else root.applyRecommendedTrackpad();
                            }
                          }
                        }
                      }
                    }

                    PanelSeparator {
                      width: parent.width
                      foreground: root.foreground
                    }

                    // =========================================================
                    // TAB 0: BATTERY LIFE
                    // =========================================================
                    Column {
                      id: batteryTabContent
                      visible: root.currentTabId === "battery"
                      width: parent.width
                      spacing: Style.space(12)

                      // Battery Health & Power Card
                      BorderSurface {
                        width: parent.width
                        height: batRow.implicitHeight + Style.space(24)
                        color: Util.alpha(Commons.Color.accent, 0.08)
                        borderSpec: Border.flat(Util.alpha(Commons.Color.accent, 0.3), 1)
                        radius: Style.cornerRadius

                        Row {
                          id: batRow
                          anchors.left: parent.left
                          anchors.leftMargin: Style.space(16)
                          anchors.verticalCenter: parent.verticalCenter
                          spacing: Style.space(20)

                          Column {
                            width: Style.space(110)
                            spacing: Style.space(2)

                            Row {
                              spacing: Style.space(6)
                              Text {
                                text: "󰁹"
                                color: Commons.Color.accent
                                font.family: root.fontFamily
                                font.pixelSize: Style.font.title
                              }
                              Text {
                                text: Math.min(100, Math.max(0, root.status.battery.percent)) + "%"
                                color: root.foreground
                                font.family: root.fontFamily
                                font.pixelSize: Style.font.title
                                font.bold: true
                              }
                            }

                            Text {
                              text: root.status.battery.status
                              color: root.dim
                              font.family: root.fontFamily
                              font.pixelSize: Style.font.caption
                            }
                          }

                          Rectangle {
                            width: 1
                            height: Style.space(40)
                            color: root.hairline
                          }

                          Column {
                            width: Style.space(130)
                            spacing: Style.space(2)
                            Text {
                              text: (root.status.battery.watts > 0 ? root.status.battery.watts + " W" : "AC Connected")
                              color: root.foreground
                              font.family: root.fontFamily
                              font.pixelSize: Style.font.body
                              font.bold: true
                            }
                            Text {
                              text: "Discharge Rate"
                              color: root.dim
                              font.family: root.fontFamily
                              font.pixelSize: Style.font.caption
                            }
                          }

                          Rectangle {
                            width: 1
                            height: Style.space(40)
                            color: root.hairline
                          }

                          Column {
                            width: Style.space(120)
                            spacing: Style.space(2)
                            Text {
                              text: (root.status && root.status.battery && root.status.battery.health !== undefined)
                                ? Math.min(100, Math.max(0, Math.round(Number(root.status.battery.health) || 0))) + "%"
                                : "—"
                              color: root.foreground
                              font.family: root.fontFamily
                              font.pixelSize: Style.font.body
                              font.bold: true
                            }
                            Text {
                              text: "Health (" + ((root.status && root.status.battery) ? root.status.battery.cycles : 0) + " cycles)"
                              color: root.dim
                              font.family: root.fontFamily
                              font.pixelSize: Style.font.caption
                            }
                          }
                        }
                      }

                      // 1. CPU Energy Performance Preference (EPP)
                      BorderSurface {
                        width: parent.width
                        height: eppCol.implicitHeight + Style.space(28)
                        color: Util.alpha(root.foreground, 0.03)
                        radius: Style.cornerRadius

                        Column {
                          id: eppCol
                          anchors.left: parent.left
                          anchors.right: parent.right
                          anchors.top: parent.top
                          anchors.margins: Style.space(14)
                          spacing: Style.space(10)

                          Row {
                            width: parent.width
                            Item {
                              width: parent.width - eppStatusText.implicitWidth
                              height: eppTitle.implicitHeight + eppDesc.implicitHeight
                              Column {
                                anchors.fill: parent
                                spacing: 2
                                Text {
                                  id: eppTitle
                                  text: "Energy Performance Preference (EPP)"
                                  color: root.foreground
                                  font.family: root.fontFamily
                                  font.pixelSize: Style.font.body
                                  font.bold: true
                                }
                                Text {
                                  id: eppDesc
                                  text: "Tuning Intel CPU energy bias to balance clock speed and battery consumption."
                                  color: root.dim
                                  font.family: root.fontFamily
                                  font.pixelSize: Style.font.caption
                                }
                              }
                            }

                            Text {
                              id: eppStatusText
                              text: Model.formatEpp(root.status.epp)
                              color: root.accent
                              font.family: root.fontFamily
                              font.pixelSize: Style.font.caption
                              font.bold: true
                            }
                          }

                          Row {
                            width: parent.width
                            spacing: Style.space(8)
                            readonly property real btnWidth: (width - spacing * 2) / 3

                            Repeater {
                              model: (root.opened && root.currentTabId === "battery") ? [
                                { val: "power", label: "Powersave" },
                                { val: "balanced", label: "Balanced" },
                                { val: "performance", label: "Performance" }
                              ]
                              : []

                              delegate: Button {
                                width: parent.btnWidth
                                text: modelData.label
                                bordered: true
                                selected: modelData.val === "balanced"
                                  ? (root.status.epp === "balanced" || root.status.epp === "balance_power" || root.status.epp === "balance_performance")
                                  : (root.status.epp === modelData.val)
                                onClicked: root.setOption("epp", modelData.val)
                              }
                            }
                          }
                        }
                      }

                      // 2. Wi-Fi Power Save Toggle
                      BorderSurface {
                        width: parent.width
                        height: Style.space(62)
                        color: Util.alpha(root.foreground, 0.03)
                        radius: Style.cornerRadius

                        Row {
                          anchors.fill: parent
                          anchors.leftMargin: Style.space(14)
                          anchors.rightMargin: Style.space(14)
                          anchors.verticalCenter: parent.verticalCenter

                          Column {
                            width: parent.width - wifiSwitch.width - Style.space(14)
                            anchors.verticalCenter: parent.verticalCenter
                            spacing: 2

                            Text {
                              text: "Wi-Fi Power Management"
                              color: root.foreground
                              font.family: root.fontFamily
                              font.pixelSize: Style.font.body
                              font.bold: true
                            }
                            Text {
                              text: "Enables IEEE 802.11 power saving on the Broadcom wireless chip during idle."
                              color: root.dim
                              font.family: root.fontFamily
                              font.pixelSize: Style.font.caption
                            }
                          }

                          KbdSwitch {
                            id: wifiSwitch
                            Accessible.name: "Wi-Fi Power Management"
                            anchors.verticalCenter: parent.verticalCenter
                            checked: Boolean(root.status && root.status.wifiPowerSave)
                            accent: root.accent
                            foreground: checked ? root.accent : root.foreground
                            onActivated: root.setOption("wifi_powersave", !(root.status && root.status.wifiPowerSave) ? "on" : "off")
                          }
                        }
                      }

                      // Inactive Ethernet Management (e.g. enp2s0f1u1 Apple T2 iBridge CDC-NCM or other inactive adapters)
                      BorderSurface {
                        visible: Boolean(root.status && root.status.inactiveEthernet && root.status.inactiveEthernet.length > 0)
                        width: parent.width
                        height: ethCardCol.implicitHeight + Style.space(28)
                        color: Util.alpha(root.foreground, 0.03)
                        radius: Style.cornerRadius

                        Column {
                          id: ethCardCol
                          anchors.left: parent.left
                          anchors.right: parent.right
                          anchors.top: parent.top
                          anchors.margins: Style.space(14)
                          spacing: Style.space(10)

                          // Header
                          Column {
                            width: parent.width
                            spacing: 2

                            Text {
                              text: "Ethernet Management"
                              color: root.foreground
                              font.family: root.fontFamily
                              font.pixelSize: Style.font.body
                              font.bold: true
                            }

                            Text {
                              text: "Prevent NetworkManager from attempting DHCP transactions on inactive network interfaces after resume."
                              color: root.dim
                              font.family: root.fontFamily
                              font.pixelSize: Style.font.caption
                              wrapMode: Text.WordWrap
                              width: parent.width
                            }
                          }

                          // List of Inactive Interfaces
                          Column {
                            width: parent.width
                            spacing: Style.space(6)

                            Repeater {
                              model: (root.opened && root.currentTabId === "battery") ? (root.status && root.status.inactiveEthernet) ? root.status.inactiveEthernet : []
                              : []

                              delegate: BorderSurface {
                                width: parent.width
                                height: Style.space(38)
                                color: Util.alpha(root.foreground, 0.03)
                                radius: Style.cornerRadius

                                Row {
                                  anchors.fill: parent
                                  anchors.leftMargin: Style.space(12)
                                  anchors.rightMargin: Style.space(12)
                                  anchors.verticalCenter: parent.verticalCenter

                                  Row {
                                    width: parent.width - ethDevSwitch.width
                                    anchors.verticalCenter: parent.verticalCenter
                                    spacing: Style.space(8)

                                    Text {
                                      text: "󰌘  " + modelData.device
                                      color: root.foreground
                                      font.family: root.fontFamily
                                      font.pixelSize: Style.font.body
                                      font.bold: true
                                      anchors.verticalCenter: parent.verticalCenter
                                    }

                                    Text {
                                      text: modelData.managed ? "Managed" : "Unmanaged"
                                      color: modelData.managed ? root.accent : root.dim
                                      font.family: root.fontFamily
                                      font.pixelSize: Style.font.caption
                                      anchors.verticalCenter: parent.verticalCenter
                                    }
                                  }

                                  KbdSwitch {
                                    id: ethDevSwitch
                                    Accessible.name: modelData && modelData.device ? "Manage " + modelData.device : "Manage adapter"
                                    anchors.verticalCenter: parent.verticalCenter
                                    checked: Boolean(modelData && modelData.managed)
                                    accent: root.accent
                                    foreground: checked ? root.accent : root.foreground
                                    onActivated: root.setOption("ethernet_managed", modelData.device + ":" + (!modelData.managed ? "yes" : "no"))
                                  }
                                }
                              }
                            }
                          }
                        }
                      }

                      // PCIe Ports Compatibility (pcie_ports=compat in /etc/limine-entry-tool.d/t2-mac.conf)
                      BorderSurface {
                        visible: Boolean(root.status && root.status.isT2)
                        width: parent.width
                        height: Math.max(Style.space(62), pcieCol.implicitHeight + Style.space(20))
                        color: Util.alpha(root.foreground, 0.03)
                        radius: Style.cornerRadius

                        Row {
                          anchors.fill: parent
                          anchors.leftMargin: Style.space(14)
                          anchors.rightMargin: Style.space(14)
                          anchors.verticalCenter: parent.verticalCenter

                          Column {
                            id: pcieCol
                            width: parent.width - pcieSwitch.width - Style.space(14)
                            anchors.verticalCenter: parent.verticalCenter
                            spacing: 2

                            Text {
                              text: "PCIe Ports Compatibility"
                              color: root.foreground
                              font.family: root.fontFamily
                              font.pixelSize: Style.font.body
                              font.bold: true
                            }

                            Text {
                              text: "Enables low-power states on internal PCIe buses to reduce battery drain and prevent power glitches on T2 MacBooks. Automatically updates the bootloader."
                              color: root.dim
                              font.family: root.fontFamily
                              font.pixelSize: Style.font.caption
                              wrapMode: Text.WordWrap
                              width: parent.width
                            }
                          }

                          KbdSwitch {
                            id: pcieSwitch
                            Accessible.name: "PCIe Ports Compatibility"
                            anchors.verticalCenter: parent.verticalCenter
                            checked: Boolean(root.status && root.status.pciePortsCompat)
                            accent: root.accent
                            foreground: checked ? root.accent : root.foreground
                            enabled: !root.limineUpdating
                            onActivated: root.togglePciePortsCompat(!(root.status && root.status.pciePortsCompat))
                          }
                        }
                      }

                      // 3. Audio Controller Power Save
                      BorderSurface {
                        width: parent.width
                        height: Style.space(62)
                        color: Util.alpha(root.foreground, 0.03)
                        radius: Style.cornerRadius

                        Row {
                          anchors.fill: parent
                          anchors.leftMargin: Style.space(14)
                          anchors.rightMargin: Style.space(14)
                          anchors.verticalCenter: parent.verticalCenter

                          Column {
                            width: parent.width - audioSwitch.width - Style.space(14)
                            anchors.verticalCenter: parent.verticalCenter
                            spacing: 2

                            Text {
                              text: "Audio Controller Power Save"
                              color: root.foreground
                              font.family: root.fontFamily
                              font.pixelSize: Style.font.body
                              font.bold: true
                            }
                            Text {
                              text: "Powers down the Apple Audio controller when no media is playing."
                              color: root.dim
                              font.family: root.fontFamily
                              font.pixelSize: Style.font.caption
                            }
                          }

                          KbdSwitch {
                            id: audioSwitch
                            Accessible.name: "Audio Controller Power Save"
                            anchors.verticalCenter: parent.verticalCenter
                            checked: Boolean(root.status && root.status.audioPowerSave)
                            accent: root.accent
                            foreground: checked ? root.accent : root.foreground
                            onActivated: root.setOption("audio_powersave", !(root.status && root.status.audioPowerSave) ? "true" : "false")
                          }
                        }
                      }

                      // 5. USB Autosuspend Toggle
                      BorderSurface {
                        width: parent.width
                        height: Style.space(62)
                        color: Util.alpha(root.foreground, 0.03)
                        radius: Style.cornerRadius

                        Row {
                          anchors.fill: parent
                          anchors.leftMargin: Style.space(14)
                          anchors.rightMargin: Style.space(14)
                          anchors.verticalCenter: parent.verticalCenter

                          Column {
                            width: parent.width - usbSwitch.width - Style.space(14)
                            anchors.verticalCenter: parent.verticalCenter
                            spacing: 2

                            Text {
                              text: "USB Device Autosuspend"
                              color: root.foreground
                              font.family: root.fontFamily
                              font.pixelSize: Style.font.body
                              font.bold: true
                            }
                            Text {
                              text: "Allows idle USB devices and internal bridges to enter low-power sleep."
                              color: root.dim
                              font.family: root.fontFamily
                              font.pixelSize: Style.font.caption
                            }
                          }

                          KbdSwitch {
                            id: usbSwitch
                            Accessible.name: "USB Device Autosuspend"
                            anchors.verticalCenter: parent.verticalCenter
                            checked: Boolean(root.status && root.status.usbAutosuspend)
                            accent: root.accent
                            foreground: checked ? root.accent : root.foreground
                            onActivated: root.setOption("usb_autosuspend", !(root.status && root.status.usbAutosuspend) ? "true" : "false")
                          }
                        }
                      }

                      // 6. Keyboard Backlight Timeout
                      BorderSurface {
                        width: parent.width
                        height: kbdCol.implicitHeight + Style.space(28)
                        color: Util.alpha(root.foreground, 0.03)
                        radius: Style.cornerRadius

                        Column {
                          id: kbdCol
                          anchors.left: parent.left
                          anchors.right: parent.right
                          anchors.top: parent.top
                          anchors.margins: Style.space(14)
                          spacing: Style.space(10)

                          Row {
                            width: parent.width
                            Item {
                              width: parent.width - kbdStatusText.implicitWidth
                              height: kbdTitle.implicitHeight + kbdDesc.implicitHeight
                              Column {
                                anchors.fill: parent
                                spacing: 2
                                Text {
                                  id: kbdTitle
                                  text: "Keyboard Backlight Idle Auto-Dim"
                                  color: root.foreground
                                  font.family: root.fontFamily
                                  font.pixelSize: Style.font.body
                                  font.bold: true
                                }
                                Text {
                                  id: kbdDesc
                                  text: "Turn off keyboard illumination when inactive to preserve battery."
                                  color: root.dim
                                  font.family: root.fontFamily
                                  font.pixelSize: Style.font.caption
                                }
                              }
                            }

                            Text {
                              id: kbdStatusText
                              text: root.status.kbdTimeout
                              color: root.accent
                              font.family: root.fontFamily
                              font.pixelSize: Style.font.caption
                              font.bold: true
                            }
                          }

                          Row {
                            width: parent.width
                            spacing: Style.space(8)
                            readonly property real btnWidth: (width - spacing * 4) / 5

                            Repeater {
                              model: (root.opened && root.currentTabId === "battery") ? [
                                { val: "30s", label: "30 sec" },
                                { val: "1m", label: "1 min" },
                                { val: "2m", label: "2 min" },
                                { val: "5m", label: "5 min" },
                                { val: "off", label: "Never" }
                              ]
                              : []

                              delegate: Button {
                                width: parent.btnWidth
                                text: modelData.label
                                bordered: true
                                selected: root.status.kbdTimeout === modelData.val
                                onClicked: root.setOption("kbd_timeout", modelData.val)
                              }
                            }
                          }
                        }
                      }
                    }

                    // =========================================================
                    // TAB 1: SUSPEND BEHAVIOUR
                    // =========================================================
                    Column {
                      id: suspendTabContent
                      visible: root.currentTabId === "suspend"
                      width: parent.width
                      spacing: Style.space(12)

                      // 1. System Sleep Mode (mem_sleep)
                      BorderSurface {
                        visible: root.status && root.status.memSleepModes && root.status.memSleepModes.length > 1
                        width: parent.width
                        height: memSleepCol.implicitHeight + Style.space(28)
                        color: Util.alpha(root.foreground, 0.03)
                        radius: Style.cornerRadius

                        Column {
                          id: memSleepCol
                          anchors.left: parent.left
                          anchors.right: parent.right
                          anchors.top: parent.top
                          anchors.margins: Style.space(14)
                          spacing: Style.space(10)

                          Row {
                            width: parent.width
                            Item {
                              width: parent.width - memSleepStatusText.implicitWidth
                              height: memSleepTitle.implicitHeight + memSleepDesc.implicitHeight
                              Column {
                                anchors.fill: parent
                                spacing: 2
                                Text {
                                  id: memSleepTitle
                                  text: "Sleep Mode"
                                  color: root.foreground
                                  font.family: root.fontFamily
                                  font.pixelSize: Style.font.body
                                  font.bold: true
                                }
                                Text {
                                  id: memSleepDesc
                                  text: "Choose how deeply your computer sleeps when suspended. Deep Sleep powers down internal components to save the most battery, while Modern Standby wakes up faster but consumes more battery during sleep."
                                  color: root.dim
                                  font.family: root.fontFamily
                                  font.pixelSize: Style.font.caption
                                  wrapMode: Text.WordWrap
                                  width: parent.width
                                }
                              }
                            }

                            Text {
                              id: memSleepStatusText
                              text: Model.formatMemSleep(root.status.memSleep)
                              color: root.accent
                              font.family: root.fontFamily
                              font.pixelSize: Style.font.caption
                              font.bold: true
                            }
                          }

                          Row {
                            width: parent.width
                            spacing: Style.space(8)
                            readonly property var modes: (root.status && root.status.memSleepModes) ? root.status.memSleepModes : []
                            readonly property real btnWidth: modes.length > 0 ? (width - spacing * (modes.length - 1)) / modes.length : width

                            Repeater {
                              model: (root.opened && root.currentTabId === "suspend") ? parent.modes
                              : []

                              delegate: Button {
                                width: parent.btnWidth
                                text: Model.formatMemSleep(modelData)
                                bordered: true
                                enabled: !root.limineUpdating
                                selected: root.status.memSleep === modelData
                                onClicked: root.setMemSleep(modelData)
                              }
                            }
                          }
                        }
                      }

                      // 2. Lid Close Action on Battery
                      BorderSurface {
                        width: parent.width
                        height: lidCol.implicitHeight + Style.space(28)
                        color: Util.alpha(root.foreground, 0.03)
                        radius: Style.cornerRadius

                        Column {
                          id: lidCol
                          anchors.left: parent.left
                          anchors.right: parent.right
                          anchors.top: parent.top
                          anchors.margins: Style.space(14)
                          spacing: Style.space(10)

                          Row {
                            width: parent.width
                            Item {
                              width: parent.width - lidStatusText.implicitWidth
                              height: lidTitle.implicitHeight + lidDesc.implicitHeight
                              Column {
                                anchors.fill: parent
                                spacing: 2
                                Text {
                                  id: lidTitle
                                  text: "Lid Close Action (On Battery)"
                                  color: root.foreground
                                  font.family: root.fontFamily
                                  font.pixelSize: Style.font.body
                                  font.bold: true
                                }
                                Text {
                                  id: lidDesc
                                  text: "Action taken when closing the MacBook display while on battery."
                                  color: root.dim
                                  font.family: root.fontFamily
                                  font.pixelSize: Style.font.caption
                                }
                              }
                            }

                            Text {
                              id: lidStatusText
                              text: Model.formatLidAction(root.status.lidAction)
                              color: root.accent
                              font.family: root.fontFamily
                              font.pixelSize: Style.font.caption
                              font.bold: true
                            }
                          }

                          Row {
                            width: parent.width
                            spacing: Style.space(8)
                            readonly property real btnWidth: (width - spacing * 3) / 4

                            Repeater {
                              model: (root.opened && root.currentTabId === "suspend") ? [
                                { val: "suspend", label: "Suspend" },
                                { val: "ignore", label: "Do Nothing" },
                                { val: "lock", label: "Lock" },
                                { val: "hibernate", label: "Hibernate" }
                              ]
                              : []

                              delegate: Button {
                                width: parent.btnWidth
                                text: modelData.label
                                bordered: true
                                selected: root.status.lidAction === modelData.val || (modelData.val === "suspend" && root.status.lidAction === "suspend-then-hibernate")
                                onClicked: root.setOption("lid_action", modelData.val)
                              }
                            }
                          }
                        }
                      }

                      // 3. Clamshell Mode on External Power
                      BorderSurface {
                        width: parent.width
                        height: clamshellCol.implicitHeight + Style.space(28)
                        color: Util.alpha(root.foreground, 0.03)
                        radius: Style.cornerRadius

                        Column {
                          id: clamshellCol
                          anchors.left: parent.left
                          anchors.right: parent.right
                          anchors.top: parent.top
                          anchors.margins: Style.space(14)
                          spacing: Style.space(10)

                          Row {
                            width: parent.width
                            Item {
                              width: parent.width - clamshellStatusText.implicitWidth
                              height: clamshellTitle.implicitHeight + clamshellDesc.implicitHeight
                              Column {
                                anchors.fill: parent
                                spacing: 2
                                Text {
                                  id: clamshellTitle
                                  text: "Clamshell Mode (External Power / Display)"
                                  color: root.foreground
                                  font.family: root.fontFamily
                                  font.pixelSize: Style.font.body
                                  font.bold: true
                                }
                                Text {
                                  id: clamshellDesc
                                  text: "Keep MacBook running with external monitor when lid is closed on charger."
                                  color: root.dim
                                  font.family: root.fontFamily
                                  font.pixelSize: Style.font.caption
                                }
                              }
                            }

                            Text {
                              id: clamshellStatusText
                              text: root.status.clamshellMode ? "Clamshell (Stay Awake)" : "Always Suspend"
                              color: root.accent
                              font.family: root.fontFamily
                              font.pixelSize: Style.font.caption
                              font.bold: true
                            }
                          }

                          Row {
                            width: parent.width
                            spacing: Style.space(10)
                            readonly property real btnWidth: (width - spacing) / 2

                            Repeater {
                              model: (root.opened && root.currentTabId === "suspend") ? [
                                { val: "true", label: "Stay Awake (Clamshell)" },
                                { val: "false", label: "Always Suspend" }
                              ]
                              : []

                              delegate: Button {
                                width: parent.btnWidth
                                text: modelData.label
                                bordered: true
                                selected: String(root.status.clamshellMode) === modelData.val
                                onClicked: root.setOption("clamshell", modelData.val)
                              }
                            }
                          }
                        }
                      }

                      // 4. Wake on Lid Open Toggle
                      BorderSurface {
                        width: parent.width
                        height: Style.space(62)
                        color: Util.alpha(root.foreground, 0.03)
                        radius: Style.cornerRadius

                        Row {
                          anchors.fill: parent
                          anchors.leftMargin: Style.space(14)
                          anchors.rightMargin: Style.space(14)
                          anchors.verticalCenter: parent.verticalCenter

                          Column {
                            width: parent.width - wakeLidSwitch.width - Style.space(14)
                            anchors.verticalCenter: parent.verticalCenter
                            spacing: 2

                            Text {
                              text: "Wake on Lid Open (LID0)"
                              color: root.foreground
                              font.family: root.fontFamily
                              font.pixelSize: Style.font.body
                              font.bold: true
                            }
                            Text {
                              text: "Automatically wake the system from sleep as soon as the display lid opens."
                              color: root.dim
                              font.family: root.fontFamily
                              font.pixelSize: Style.font.caption
                            }
                          }

                          KbdSwitch {
                            id: wakeLidSwitch
                            Accessible.name: "Wake on Lid Open (LID0)"
                            anchors.verticalCenter: parent.verticalCenter
                            checked: Boolean(root.status && root.status.wakeOnLid)
                            accent: root.accent
                            foreground: checked ? root.accent : root.foreground
                            onActivated: root.setOption("wake_lid", !(root.status && root.status.wakeOnLid) ? "on" : "off")
                          }
                        }
                      }

                      // 5. Wake on AC Charger Connect Toggle
                      BorderSurface {
                        width: parent.width
                        height: Style.space(62)
                        color: Util.alpha(root.foreground, 0.03)
                        radius: Style.cornerRadius

                        Row {
                          anchors.fill: parent
                          anchors.leftMargin: Style.space(14)
                          anchors.rightMargin: Style.space(14)
                          anchors.verticalCenter: parent.verticalCenter

                          Column {
                            width: parent.width - wakeAcSwitch.width - Style.space(14)
                            anchors.verticalCenter: parent.verticalCenter
                            spacing: 2

                            Text {
                              text: "Wake on AC Charger Connect (ADP1)"
                              color: root.foreground
                              font.family: root.fontFamily
                              font.pixelSize: Style.font.body
                              font.bold: true
                            }
                            Text {
                              text: "Wake the MacBook from sleep when USB-C or MagSafe charger is attached."
                              color: root.dim
                              font.family: root.fontFamily
                              font.pixelSize: Style.font.caption
                            }
                          }

                          KbdSwitch {
                            id: wakeAcSwitch
                            Accessible.name: "Wake on AC Charger Connect (ADP1)"
                            anchors.verticalCenter: parent.verticalCenter
                            checked: Boolean(root.status && root.status.wakeOnAc)
                            accent: root.accent
                            foreground: checked ? root.accent : root.foreground
                            onActivated: root.setOption("wake_ac", !(root.status && root.status.wakeOnAc) ? "on" : "off")
                          }
                        }
                      }

                      // 6. Hibernate After Prolonged Sleep Delay
                      BorderSurface {
                        width: parent.width
                        height: hibCol.implicitHeight + Style.space(28)
                        color: Util.alpha(root.foreground, 0.03)
                        radius: Style.cornerRadius

                        Column {
                          id: hibCol
                          anchors.left: parent.left
                          anchors.right: parent.right
                          anchors.top: parent.top
                          anchors.margins: Style.space(14)
                          spacing: Style.space(10)

                          Row {
                            width: parent.width
                            Item {
                              width: parent.width - hibStatusText.implicitWidth
                              height: hibTitle.implicitHeight + hibDesc.implicitHeight
                              Column {
                                anchors.fill: parent
                                spacing: 2
                                Text {
                                  id: hibTitle
                                  text: "Hibernate Delay (Suspend-Then-Hibernate)"
                                  color: root.foreground
                                  font.family: root.fontFamily
                                  font.pixelSize: Style.font.body
                                  font.bold: true
                                }
                                Text {
                                  id: hibDesc
                                  text: "Transition from sleep to hibernation after delay to avoid dead battery in bag."
                                  color: root.dim
                                  font.family: root.fontFamily
                                  font.pixelSize: Style.font.caption
                                }
                              }
                            }

                            Text {
                              id: hibStatusText
                              text: Model.formatHibernateDelay(root.status.hibernateDelay)
                              color: root.accent
                              font.family: root.fontFamily
                              font.pixelSize: Style.font.caption
                              font.bold: true
                            }
                          }

                          Row {
                            width: parent.width
                            spacing: Style.space(8)
                            readonly property real btnWidth: (width - spacing * 3) / 4

                            Repeater {
                              model: (root.opened && root.currentTabId === "suspend") ? [
                                { val: "off", label: "Never" },
                                { val: "30min", label: "30 min" },
                                { val: "1hour", label: "1 hour" },
                                { val: "2hours", label: "2 hours" }
                              ]
                              : []

                              delegate: Button {
                                width: parent.btnWidth
                                text: modelData.label
                                bordered: true
                                selected: root.status.hibernateDelay === modelData.val
                                onClicked: root.setOption("hibernate_delay", modelData.val)
                              }
                            }
                          }
                        }
                      }

                      // 7. Touch Bar Blanking on Sleep
                      BorderSurface {
                        visible: Boolean(root.status && root.status.hasTouchBar)
                        width: parent.width
                        height: Style.space(62)
                        color: Util.alpha(root.foreground, 0.03)
                        radius: Style.cornerRadius

                        Row {
                          anchors.fill: parent
                          anchors.leftMargin: Style.space(14)
                          anchors.rightMargin: Style.space(14)
                          anchors.verticalCenter: parent.verticalCenter

                          Column {
                            width: parent.width - tbSwitch.width - Style.space(14)
                            anchors.verticalCenter: parent.verticalCenter
                            spacing: 2

                            Text {
                              text: "Touch Bar Blanking on Sleep"
                              color: root.foreground
                              font.family: root.fontFamily
                              font.pixelSize: Style.font.body
                              font.bold: true
                            }
                            Text {
                              text: "Ensures the OLED Touch Bar is powered off cleanly immediately upon suspend."
                              color: root.dim
                              font.family: root.fontFamily
                              font.pixelSize: Style.font.caption
                            }
                          }

                          KbdSwitch {
                            id: tbSwitch
                            Accessible.name: "Touch Bar Blanking on Sleep"
                            anchors.verticalCenter: parent.verticalCenter
                            checked: Boolean(root.status && root.status.touchbarBlank)
                            accent: root.accent
                            foreground: checked ? root.accent : root.foreground
                            onActivated: root.setOption("touchbar_blank", !(root.status && root.status.touchbarBlank) ? "true" : "false")
                          }
                        }
                      }
                    }

                    // =========================================================
                    // TAB 2: KEYBINDINGS
                    // =========================================================
                    Column {
                      id: keybindingsTabContent
                      visible: root.currentTabId === "keybindings"
                      width: parent.width
                      spacing: Style.space(12)

                      // The conflict list is built from the shortcut records
                      // Omarchy writes. Without them the tab would look clean
                      // while showing nothing real.
                      Text {
                        visible: Boolean(root.status) && root.status.systemKeybindingsAvailable === false
                        width: parent.width
                        wrapMode: Text.WordWrap
                        text: "󰀪 Omarchy has not written its shortcut list yet, so system shortcuts and conflicts cannot be checked."
                        color: root.warning
                        font.family: root.fontFamily
                        font.pixelSize: Style.font.caption
                        font.letterSpacing: 0.8
                      }

                      // Tasks Keybindings Card (Compact Unified Card)
                      BorderSurface {
                        width: parent.width
                        height: kbTasksCol.implicitHeight + Style.space(28)
                        color: Util.alpha(root.foreground, 0.03)
                        radius: Style.cornerRadius

                        Column {
                          id: kbTasksCol
                          anchors.left: parent.left
                          anchors.right: parent.right
                          anchors.top: parent.top
                          anchors.margins: Style.space(14)
                          spacing: Style.space(14)


                          Text {
                            text: "CUSTOMIZABLE SHORTCUTS"
                            color: root.accent
                            font.family: root.fontFamily
                            font.pixelSize: Style.font.caption
                            font.bold: true
                            font.letterSpacing: 0.8
                          }

                          // 1. Task: Select All
                          Column {
                            width: parent.width
                            spacing: Style.space(8)

                            Row {
                              width: parent.width
                              spacing: Style.space(8)

                              Text {
                                id: t1Icon
                                text: "󰒅"
                                color: root.accent
                                font.family: root.fontFamily
                                font.pixelSize: Style.font.bodySmall
                                anchors.verticalCenter: parent.verticalCenter
                              }

                              Text {
                                id: t1Title
                                text: "Select All"
                                color: root.foreground
                                font.family: root.fontFamily
                                font.pixelSize: Style.font.bodySmall
                                font.bold: true
                                anchors.verticalCenter: parent.verticalCenter
                              }

                              Text {
                                text: "Selects all content in the active window"
                                color: root.dim
                                font.family: root.fontFamily
                                font.pixelSize: Style.font.caption
                                anchors.verticalCenter: parent.verticalCenter
                                elide: Text.ElideRight
                                width: Math.max(0, parent.width - t1Icon.implicitWidth - t1Title.implicitWidth - Style.space(16))
                              }
                            }

                            Row {
                              id: t1Btns
                              width: parent.width
                              spacing: Style.space(6)
                              readonly property real btnWidth: (width - spacing * 2) / 3

                              readonly property string cur: root.status && root.status.keybindingSelectAll ? root.status.keybindingSelectAll : "CTRL + A"
                              readonly property bool isMac: Model.normalizeChord(cur) === Model.normalizeChord("SUPER + A")
                              readonly property bool isLinux: Model.normalizeChord(cur) === Model.normalizeChord("CTRL + A")
                              readonly property bool isCustom: !isMac && !isLinux

                              Button {
                                width: parent.btnWidth
                                iconText: ""
                                text: "CMD + A"
                                tooltipText: "Mac preset (Command + A)"
                                bordered: true
                                fontSize: Style.font.caption
                                iconSize: Style.font.bodySmall
                                height: Style.space(30)
                                selected: parent.isMac
                                accent: root.accent
                                onClicked: root.checkAndApplyKeybinding("keybinding_select_all", "SUPER + A")
                              }

                              Button {
                                width: parent.btnWidth
                                iconText: ""
                                text: "CTRL + A"
                                tooltipText: "Standard Linux preset"
                                bordered: true
                                fontSize: Style.font.caption
                                iconSize: Style.font.bodySmall
                                height: Style.space(30)
                                selected: parent.isLinux
                                accent: root.accent
                                onClicked: root.checkAndApplyKeybinding("keybinding_select_all", "CTRL + A")
                              }

                              Button {
                                width: parent.btnWidth
                                iconText: "󰌌"
                                text: parent.isCustom ? Model.formatChordForDisplay(parent.cur) : "Custom…"
                                tooltipText: root.keybindingTooltip(parent)
                                bordered: true
                                fontSize: Style.font.caption
                                iconSize: Style.font.bodySmall
                                height: Style.space(30)
                                selected: parent.isCustom
                                accent: root.accent
                                onClicked: root.openKeyRecorder("keybinding_select_all", "Select All")
                              }
                            }
                          }

                          PanelSeparator {
                            width: parent.width
                            foreground: root.foreground
                          }

                          // 2. Task: Forward Delete
                          Column {
                            width: parent.width
                            spacing: Style.space(8)

                            Row {
                              width: parent.width
                              spacing: Style.space(8)

                              Text {
                                id: t2Icon
                                text: "󰧧"
                                color: root.accent
                                font.family: root.fontFamily
                                font.pixelSize: Style.font.bodySmall
                                anchors.verticalCenter: parent.verticalCenter
                              }

                              Text {
                                id: t2Title
                                text: "Forward Delete"
                                color: root.foreground
                                font.family: root.fontFamily
                                font.pixelSize: Style.font.bodySmall
                                font.bold: true
                                anchors.verticalCenter: parent.verticalCenter
                              }

                              Text {
                                text: "Mac keyboards lack dedicated Delete key"
                                color: root.dim
                                font.family: root.fontFamily
                                font.pixelSize: Style.font.caption
                                anchors.verticalCenter: parent.verticalCenter
                                elide: Text.ElideRight
                                width: Math.max(0, parent.width - t2Icon.implicitWidth - t2Title.implicitWidth - Style.space(16))
                              }
                            }

                            Row {
                              id: t2Btns
                              width: parent.width
                              spacing: Style.space(6)
                              readonly property real btnWidth: (width - spacing * 2) / 3

                              readonly property string cur: root.status && root.status.keybindingDelete ? root.status.keybindingDelete : "DELETE"
                              readonly property bool isMac: Model.normalizeChord(cur) === Model.normalizeChord("SUPER + BACKSPACE")
                              readonly property bool isLinux: Model.normalizeChord(cur) === Model.normalizeChord("DELETE")
                              readonly property bool isCustom: !isMac && !isLinux

                              Button {
                                width: parent.btnWidth
                                iconText: ""
                                text: "CMD + BACKSPACE"
                                tooltipText: "Mac preset (Command + Backspace)"
                                bordered: true
                                fontSize: Style.font.caption
                                iconSize: Style.font.bodySmall
                                height: Style.space(30)
                                selected: parent.isMac
                                accent: root.accent
                                onClicked: root.checkAndApplyKeybinding("keybinding_delete", "SUPER + BACKSPACE")
                              }

                              Button {
                                width: parent.btnWidth
                                iconText: ""
                                text: "DELETE"
                                tooltipText: "Standard Delete key"
                                bordered: true
                                fontSize: Style.font.caption
                                iconSize: Style.font.bodySmall
                                height: Style.space(30)
                                selected: parent.isLinux
                                accent: root.accent
                                onClicked: root.checkAndApplyKeybinding("keybinding_delete", "DELETE")
                              }

                              Button {
                                width: parent.btnWidth
                                iconText: "󰌌"
                                text: parent.isCustom ? Model.formatChordForDisplay(parent.cur) : "Custom…"
                                tooltipText: root.keybindingTooltip(parent)
                                bordered: true
                                fontSize: Style.font.caption
                                iconSize: Style.font.bodySmall
                                height: Style.space(30)
                                selected: parent.isCustom
                                accent: root.accent
                                onClicked: root.openKeyRecorder("keybinding_delete", "Forward Delete")
                              }
                            }
                          }

                          PanelSeparator {
                            width: parent.width
                            foreground: root.foreground
                          }

                          // 3. Task: Find
                          Column {
                            width: parent.width
                            spacing: Style.space(8)

                            Row {
                              width: parent.width
                              spacing: Style.space(8)

                              Text {
                                id: t3Icon
                                text: "󰍉"
                                color: root.accent
                                font.family: root.fontFamily
                                font.pixelSize: Style.font.bodySmall
                                anchors.verticalCenter: parent.verticalCenter
                              }

                              Text {
                                id: t3Title
                                text: "Find in Document"
                                color: root.foreground
                                font.family: root.fontFamily
                                font.pixelSize: Style.font.bodySmall
                                font.bold: true
                                anchors.verticalCenter: parent.verticalCenter
                              }

                              Text {
                                text: "Search text in pages, browsers, and editors"
                                color: root.dim
                                font.family: root.fontFamily
                                font.pixelSize: Style.font.caption
                                anchors.verticalCenter: parent.verticalCenter
                                elide: Text.ElideRight
                                width: Math.max(0, parent.width - t3Icon.implicitWidth - t3Title.implicitWidth - Style.space(16))
                              }
                            }

                            Row {
                              id: t3Btns
                              width: parent.width
                              spacing: Style.space(6)
                              readonly property real btnWidth: (width - spacing * 2) / 3

                              readonly property string cur: root.status && root.status.keybindingFind ? root.status.keybindingFind : "CTRL + F"
                              readonly property bool isMac: Model.normalizeChord(cur) === Model.normalizeChord("SUPER + F")
                              readonly property bool isLinux: Model.normalizeChord(cur) === Model.normalizeChord("CTRL + F")
                              readonly property bool isCustom: !isMac && !isLinux

                              Button {
                                width: parent.btnWidth
                                iconText: ""
                                text: "CMD + F"
                                tooltipText: "Mac preset (Command + F)"
                                bordered: true
                                fontSize: Style.font.caption
                                iconSize: Style.font.bodySmall
                                height: Style.space(30)
                                selected: parent.isMac
                                accent: root.accent
                                onClicked: root.checkAndApplyKeybinding("keybinding_find", "SUPER + F")
                              }

                              Button {
                                width: parent.btnWidth
                                iconText: ""
                                text: "CTRL + F"
                                tooltipText: "Standard Linux preset (Control + F)"
                                bordered: true
                                fontSize: Style.font.caption
                                iconSize: Style.font.bodySmall
                                height: Style.space(30)
                                selected: parent.isLinux
                                accent: root.accent
                                onClicked: root.checkAndApplyKeybinding("keybinding_find", "CTRL + F")
                              }

                              Button {
                                width: parent.btnWidth
                                iconText: "󰌌"
                                text: parent.isCustom ? Model.formatChordForDisplay(parent.cur) : "Custom…"
                                tooltipText: root.keybindingTooltip(parent)
                                bordered: true
                                fontSize: Style.font.caption
                                iconSize: Style.font.bodySmall
                                height: Style.space(30)
                                selected: parent.isCustom
                                accent: root.accent
                                onClicked: root.openKeyRecorder("keybinding_find", "Find")
                              }
                            }
                          }

                          PanelSeparator {
                            width: parent.width
                            foreground: root.foreground
                          }

                          // 4. Task: Undo
                          Column {
                            width: parent.width
                            spacing: Style.space(8)

                            Row {
                              width: parent.width
                              spacing: Style.space(8)

                              Text {
                                id: t4Icon
                                text: "󰕌"
                                color: root.accent
                                font.family: root.fontFamily
                                font.pixelSize: Style.font.bodySmall
                                anchors.verticalCenter: parent.verticalCenter
                              }

                              Text {
                                id: t4Title
                                text: "Undo"
                                color: root.foreground
                                font.family: root.fontFamily
                                font.pixelSize: Style.font.bodySmall
                                font.bold: true
                                anchors.verticalCenter: parent.verticalCenter
                              }

                              Text {
                                text: "Undo last action in applications"
                                color: root.dim
                                font.family: root.fontFamily
                                font.pixelSize: Style.font.caption
                                anchors.verticalCenter: parent.verticalCenter
                                elide: Text.ElideRight
                                width: Math.max(0, parent.width - t4Icon.implicitWidth - t4Title.implicitWidth - Style.space(16))
                              }
                            }

                            Row {
                              id: t4Btns
                              width: parent.width
                              spacing: Style.space(6)
                              readonly property real btnWidth: (width - spacing * 2) / 3

                              readonly property string cur: root.status && root.status.keybindingUndo ? root.status.keybindingUndo : "CTRL + Z"
                              readonly property bool isMac: Model.normalizeChord(cur) === Model.normalizeChord("SUPER + Z")
                              readonly property bool isLinux: Model.normalizeChord(cur) === Model.normalizeChord("CTRL + Z")
                              readonly property bool isCustom: !isMac && !isLinux

                              Button {
                                width: parent.btnWidth
                                iconText: ""
                                text: "CMD + Z"
                                tooltipText: "Mac preset (Command + Z)"
                                bordered: true
                                fontSize: Style.font.caption
                                iconSize: Style.font.bodySmall
                                height: Style.space(30)
                                selected: parent.isMac
                                accent: root.accent
                                onClicked: root.checkAndApplyKeybinding("keybinding_undo", "SUPER + Z")
                              }

                              Button {
                                width: parent.btnWidth
                                iconText: ""
                                text: "CTRL + Z"
                                tooltipText: "Standard Linux preset (Control + Z)"
                                bordered: true
                                fontSize: Style.font.caption
                                iconSize: Style.font.bodySmall
                                height: Style.space(30)
                                selected: parent.isLinux
                                accent: root.accent
                                onClicked: root.checkAndApplyKeybinding("keybinding_undo", "CTRL + Z")
                              }

                              Button {
                                width: parent.btnWidth
                                iconText: "󰌌"
                                text: parent.isCustom ? Model.formatChordForDisplay(parent.cur) : "Custom…"
                                tooltipText: root.keybindingTooltip(parent)
                                bordered: true
                                fontSize: Style.font.caption
                                iconSize: Style.font.bodySmall
                                height: Style.space(30)
                                selected: parent.isCustom
                                accent: root.accent
                                onClicked: root.openKeyRecorder("keybinding_undo", "Undo")
                              }
                            }
                          }

                          PanelSeparator {
                            width: parent.width
                            foreground: root.foreground
                          }

                          // 5. Task: Redo
                          Column {
                            width: parent.width
                            spacing: Style.space(8)

                            Row {
                              width: parent.width
                              spacing: Style.space(8)

                              Text {
                                id: t5Icon
                                text: "󰑎"
                                color: root.accent
                                font.family: root.fontFamily
                                font.pixelSize: Style.font.bodySmall
                                anchors.verticalCenter: parent.verticalCenter
                              }

                              Text {
                                id: t5Title
                                text: "Redo"
                                color: root.foreground
                                font.family: root.fontFamily
                                font.pixelSize: Style.font.bodySmall
                                font.bold: true
                                anchors.verticalCenter: parent.verticalCenter
                              }

                              Text {
                                text: "Redo last undone action in applications"
                                color: root.dim
                                font.family: root.fontFamily
                                font.pixelSize: Style.font.caption
                                anchors.verticalCenter: parent.verticalCenter
                                elide: Text.ElideRight
                                width: Math.max(0, parent.width - t5Icon.implicitWidth - t5Title.implicitWidth - Style.space(16))
                              }
                            }

                            Row {
                              id: t5Btns
                              width: parent.width
                              spacing: Style.space(6)
                              readonly property real btnWidth: (width - spacing * 2) / 3

                              readonly property string cur: root.status && root.status.keybindingRedo ? root.status.keybindingRedo : "CTRL + SHIFT + Z"
                              readonly property bool isMac: Model.normalizeChord(cur) === Model.normalizeChord("SUPER + SHIFT + Z")
                              readonly property bool isLinux: Model.normalizeChord(cur) === Model.normalizeChord("CTRL + SHIFT + Z")
                              readonly property bool isCustom: !isMac && !isLinux

                              Button {
                                width: parent.btnWidth
                                iconText: ""
                                text: "CMD + SHIFT + Z"
                                tooltipText: "Mac preset (Command + Shift + Z)"
                                bordered: true
                                fontSize: Style.font.caption
                                iconSize: Style.font.bodySmall
                                height: Style.space(30)
                                selected: parent.isMac
                                accent: root.accent
                                onClicked: root.checkAndApplyKeybinding("keybinding_redo", "SUPER + SHIFT + Z")
                              }

                              Button {
                                width: parent.btnWidth
                                iconText: ""
                                text: "CTRL + SHIFT + Z"
                                tooltipText: "Standard Linux preset (Control + Shift + Z)"
                                bordered: true
                                fontSize: Style.font.caption
                                iconSize: Style.font.bodySmall
                                height: Style.space(30)
                                selected: parent.isLinux
                                accent: root.accent
                                onClicked: root.checkAndApplyKeybinding("keybinding_redo", "CTRL + SHIFT + Z")
                              }

                              Button {
                                width: parent.btnWidth
                                iconText: "󰌌"
                                text: parent.isCustom ? Model.formatChordForDisplay(parent.cur) : "Custom…"
                                tooltipText: root.keybindingTooltip(parent)
                                bordered: true
                                fontSize: Style.font.caption
                                iconSize: Style.font.bodySmall
                                height: Style.space(30)
                                selected: parent.isCustom
                                accent: root.accent
                                onClicked: root.openKeyRecorder("keybinding_redo", "Redo")
                              }
                            }
                          }

                          PanelSeparator {
                            width: parent.width
                            foreground: root.foreground
                          }

                          // 6. Task: Save
                          Column {
                            width: parent.width
                            spacing: Style.space(8)

                            Row {
                              width: parent.width
                              spacing: Style.space(8)

                              Text {
                                id: t6Icon
                                text: "󰆓"
                                color: root.accent
                                font.family: root.fontFamily
                                font.pixelSize: Style.font.bodySmall
                                anchors.verticalCenter: parent.verticalCenter
                              }

                              Text {
                                id: t6Title
                                text: "Save"
                                color: root.foreground
                                font.family: root.fontFamily
                                font.pixelSize: Style.font.bodySmall
                                font.bold: true
                                anchors.verticalCenter: parent.verticalCenter
                              }

                              Text {
                                text: "Save current document or file"
                                color: root.dim
                                font.family: root.fontFamily
                                font.pixelSize: Style.font.caption
                                anchors.verticalCenter: parent.verticalCenter
                                elide: Text.ElideRight
                                width: Math.max(0, parent.width - t6Icon.implicitWidth - t6Title.implicitWidth - Style.space(16))
                              }
                            }

                            Row {
                              id: t6Btns
                              width: parent.width
                              spacing: Style.space(6)
                              readonly property real btnWidth: (width - spacing * 2) / 3

                              readonly property string cur: root.status && root.status.keybindingSave ? root.status.keybindingSave : "CTRL + S"
                              readonly property bool isMac: Model.normalizeChord(cur) === Model.normalizeChord("SUPER + S")
                              readonly property bool isLinux: Model.normalizeChord(cur) === Model.normalizeChord("CTRL + S")
                              readonly property bool isCustom: !isMac && !isLinux

                              Button {
                                width: parent.btnWidth
                                iconText: ""
                                text: "CMD + S"
                                tooltipText: "Mac preset (Command + S)"
                                bordered: true
                                fontSize: Style.font.caption
                                iconSize: Style.font.bodySmall
                                height: Style.space(30)
                                selected: parent.isMac
                                accent: root.accent
                                onClicked: root.checkAndApplyKeybinding("keybinding_save", "SUPER + S")
                              }

                              Button {
                                width: parent.btnWidth
                                iconText: ""
                                text: "CTRL + S"
                                tooltipText: "Standard Linux preset (Control + S)"
                                bordered: true
                                fontSize: Style.font.caption
                                iconSize: Style.font.bodySmall
                                height: Style.space(30)
                                selected: parent.isLinux
                                accent: root.accent
                                onClicked: root.checkAndApplyKeybinding("keybinding_save", "CTRL + S")
                              }

                              Button {
                                width: parent.btnWidth
                                iconText: "󰌌"
                                text: parent.isCustom ? Model.formatChordForDisplay(parent.cur) : "Custom…"
                                tooltipText: root.keybindingTooltip(parent)
                                bordered: true
                                fontSize: Style.font.caption
                                iconSize: Style.font.bodySmall
                                height: Style.space(30)
                                selected: parent.isCustom
                                accent: root.accent
                                onClicked: root.openKeyRecorder("keybinding_save", "Save")
                              }
                            }
                          }

                          PanelSeparator {
                            width: parent.width
                            foreground: root.foreground
                          }

                          // 7. Task: Cut
                          Column {
                            width: parent.width
                            spacing: Style.space(8)

                            Row {
                              width: parent.width
                              spacing: Style.space(8)

                              Text {
                                id: t7Icon
                                text: "󰆐"
                                color: root.accent
                                font.family: root.fontFamily
                                font.pixelSize: Style.font.bodySmall
                                anchors.verticalCenter: parent.verticalCenter
                              }

                              Text {
                                id: t7Title
                                text: "Cut"
                                color: root.foreground
                                font.family: root.fontFamily
                                font.pixelSize: Style.font.bodySmall
                                font.bold: true
                                anchors.verticalCenter: parent.verticalCenter
                              }

                              Text {
                                text: "Cut selected text or item to clipboard"
                                color: root.dim
                                font.family: root.fontFamily
                                font.pixelSize: Style.font.caption
                                anchors.verticalCenter: parent.verticalCenter
                                elide: Text.ElideRight
                                width: Math.max(0, parent.width - t7Icon.implicitWidth - t7Title.implicitWidth - Style.space(16))
                              }
                            }

                            Row {
                              id: t7Btns
                              width: parent.width
                              spacing: Style.space(6)
                              readonly property real btnWidth: (width - spacing * 2) / 3

                              readonly property string cur: root.status && root.status.keybindingCut ? root.status.keybindingCut : "CTRL + X"
                              readonly property bool isMac: Model.normalizeChord(cur) === Model.normalizeChord("SUPER + X")
                              readonly property bool isLinux: Model.normalizeChord(cur) === Model.normalizeChord("CTRL + X")
                              readonly property bool isCustom: !isMac && !isLinux

                              Button {
                                width: parent.btnWidth
                                iconText: ""
                                text: "CMD + X"
                                tooltipText: "Mac preset (Command + X)"
                                bordered: true
                                fontSize: Style.font.caption
                                iconSize: Style.font.bodySmall
                                height: Style.space(30)
                                selected: parent.isMac
                                accent: root.accent
                                onClicked: root.checkAndApplyKeybinding("keybinding_cut", "SUPER + X")
                              }

                              Button {
                                width: parent.btnWidth
                                iconText: ""
                                text: "CTRL + X"
                                tooltipText: "Standard Linux preset (Control + X)"
                                bordered: true
                                fontSize: Style.font.caption
                                iconSize: Style.font.bodySmall
                                height: Style.space(30)
                                selected: parent.isLinux
                                accent: root.accent
                                onClicked: root.checkAndApplyKeybinding("keybinding_cut", "CTRL + X")
                              }

                              Button {
                                width: parent.btnWidth
                                iconText: "󰌌"
                                text: parent.isCustom ? Model.formatChordForDisplay(parent.cur) : "Custom…"
                                tooltipText: root.keybindingTooltip(parent)
                                bordered: true
                                fontSize: Style.font.caption
                                iconSize: Style.font.bodySmall
                                height: Style.space(30)
                                selected: parent.isCustom
                                accent: root.accent
                                onClicked: root.openKeyRecorder("keybinding_cut", "Cut")
                              }
                            }
                          }

                          PanelSeparator {
                            width: parent.width
                            foreground: root.foreground
                          }

                          // 8. Task: Reload
                          Column {
                            width: parent.width
                            spacing: Style.space(8)

                            Row {
                              width: parent.width
                              spacing: Style.space(8)

                              Text {
                                id: t8Icon
                                text: "󰑐"
                                color: root.accent
                                font.family: root.fontFamily
                                font.pixelSize: Style.font.bodySmall
                                anchors.verticalCenter: parent.verticalCenter
                              }

                              Text {
                                id: t8Title
                                text: "Reload"
                                color: root.foreground
                                font.family: root.fontFamily
                                font.pixelSize: Style.font.bodySmall
                                font.bold: true
                                anchors.verticalCenter: parent.verticalCenter
                              }

                              Text {
                                text: "Reload active page or document"
                                color: root.dim
                                font.family: root.fontFamily
                                font.pixelSize: Style.font.caption
                                anchors.verticalCenter: parent.verticalCenter
                                elide: Text.ElideRight
                                width: Math.max(0, parent.width - t8Icon.implicitWidth - t8Title.implicitWidth - Style.space(16))
                              }
                            }

                            Row {
                              id: t8Btns
                              width: parent.width
                              spacing: Style.space(6)
                              readonly property real btnWidth: (width - spacing * 2) / 3

                              readonly property string cur: root.status && root.status.keybindingReload ? root.status.keybindingReload : "CTRL + R"
                              readonly property bool isMac: Model.normalizeChord(cur) === Model.normalizeChord("SUPER + R")
                              readonly property bool isLinux: Model.normalizeChord(cur) === Model.normalizeChord("CTRL + R")
                              readonly property bool isCustom: !isMac && !isLinux

                              Button {
                                width: parent.btnWidth
                                iconText: ""
                                text: "CMD + R"
                                tooltipText: "Mac preset (Command + R)"
                                bordered: true
                                fontSize: Style.font.caption
                                iconSize: Style.font.bodySmall
                                height: Style.space(30)
                                selected: parent.isMac
                                accent: root.accent
                                onClicked: root.checkAndApplyKeybinding("keybinding_reload", "SUPER + R")
                              }

                              Button {
                                width: parent.btnWidth
                                iconText: ""
                                text: "CTRL + R"
                                tooltipText: "Standard Linux preset (Control + R)"
                                bordered: true
                                fontSize: Style.font.caption
                                iconSize: Style.font.bodySmall
                                height: Style.space(30)
                                selected: parent.isLinux
                                accent: root.accent
                                onClicked: root.checkAndApplyKeybinding("keybinding_reload", "CTRL + R")
                              }

                              Button {
                                width: parent.btnWidth
                                iconText: "󰌌"
                                text: parent.isCustom ? Model.formatChordForDisplay(parent.cur) : "Custom…"
                                tooltipText: root.keybindingTooltip(parent)
                                bordered: true
                                fontSize: Style.font.caption
                                iconSize: Style.font.bodySmall
                                height: Style.space(30)
                                selected: parent.isCustom
                                accent: root.accent
                                onClicked: root.openKeyRecorder("keybinding_reload", "Reload")
                              }
                            }
                          }

                          PanelSeparator {
                            width: parent.width
                            foreground: root.foreground
                          }

                          // 9. Task: Select Address
                          Column {
                            width: parent.width
                            spacing: Style.space(8)

                            Row {
                              width: parent.width
                              spacing: Style.space(8)

                              Text {
                                id: t9Icon
                                text: "󰌷"
                                color: root.accent
                                font.family: root.fontFamily
                                font.pixelSize: Style.font.bodySmall
                                anchors.verticalCenter: parent.verticalCenter
                              }

                              Text {
                                id: t9Title
                                text: "Select Address"
                                color: root.foreground
                                font.family: root.fontFamily
                                font.pixelSize: Style.font.bodySmall
                                font.bold: true
                                anchors.verticalCenter: parent.verticalCenter
                              }

                              Text {
                                text: "Focus and select address or URL bar in browsers"
                                color: root.dim
                                font.family: root.fontFamily
                                font.pixelSize: Style.font.caption
                                anchors.verticalCenter: parent.verticalCenter
                                elide: Text.ElideRight
                                width: Math.max(0, parent.width - t9Icon.implicitWidth - t9Title.implicitWidth - Style.space(16))
                              }
                            }

                            Row {
                              id: t9Btns
                              width: parent.width
                              spacing: Style.space(6)
                              readonly property real btnWidth: (width - spacing * 2) / 3

                              readonly property string cur: root.status && root.status.keybindingSelectAddress ? root.status.keybindingSelectAddress : "CTRL + L"
                              readonly property bool isMac: Model.normalizeChord(cur) === Model.normalizeChord("SUPER + L")
                              readonly property bool isLinux: Model.normalizeChord(cur) === Model.normalizeChord("CTRL + L")
                              readonly property bool isCustom: !isMac && !isLinux

                              Button {
                                width: parent.btnWidth
                                iconText: ""
                                text: "CMD + L"
                                tooltipText: "Mac preset (Command + L)"
                                bordered: true
                                fontSize: Style.font.caption
                                iconSize: Style.font.bodySmall
                                height: Style.space(30)
                                selected: parent.isMac
                                accent: root.accent
                                onClicked: root.checkAndApplyKeybinding("keybinding_select_address", "SUPER + L")
                              }

                              Button {
                                width: parent.btnWidth
                                iconText: ""
                                text: "CTRL + L"
                                tooltipText: "Standard Linux preset (Control + L)"
                                bordered: true
                                fontSize: Style.font.caption
                                iconSize: Style.font.bodySmall
                                height: Style.space(30)
                                selected: parent.isLinux
                                accent: root.accent
                                onClicked: root.checkAndApplyKeybinding("keybinding_select_address", "CTRL + L")
                              }

                              Button {
                                width: parent.btnWidth
                                iconText: "󰌌"
                                text: parent.isCustom ? Model.formatChordForDisplay(parent.cur) : "Custom…"
                                tooltipText: root.keybindingTooltip(parent)
                                bordered: true
                                fontSize: Style.font.caption
                                iconSize: Style.font.bodySmall
                                height: Style.space(30)
                                selected: parent.isCustom
                                accent: root.accent
                                onClicked: root.openKeyRecorder("keybinding_select_address", "Select Address")
                              }
                            }
                          }
                        }
                      }

                      // Changed System Shortcuts Section (Dynamic - only visible when overrides exist)
                      BorderSurface {
                        visible: root.systemOverridesList.length > 0
                        width: parent.width
                        height: changedSysCol.implicitHeight + Style.space(28)
                        color: Util.alpha(root.foreground, 0.03)
                        radius: Style.cornerRadius

                        Column {
                          id: changedSysCol
                          anchors.left: parent.left
                          anchors.right: parent.right
                          anchors.top: parent.top
                          anchors.margins: Style.space(14)
                          spacing: Style.space(14)

                          Text {
                            text: "CHANGED SYSTEM SHORTCUTS"
                            color: root.accent
                            font.family: root.fontFamily
                            font.pixelSize: Style.font.caption
                            font.bold: true
                            font.letterSpacing: 0.8
                          }

                          Repeater {
                            model: (root.opened && root.currentTabId === "keybindings") ? root.systemOverridesList
                            : []

                            delegate: Column {
                              width: parent.width
                              spacing: Style.space(12)

                              Column {
                                width: parent.width
                                spacing: Style.space(8)

                                // Top row: Icon, Title, Description right from title
                                Row {
                                  width: parent.width
                                  spacing: Style.space(8)

                                  Text {
                                    id: sIcon
                                    text: "󰌌"
                                    color: root.accent
                                    font.family: root.fontFamily
                                    font.pixelSize: Style.font.bodySmall
                                    anchors.verticalCenter: parent.verticalCenter
                                  }

                                  Text {
                                    id: sTitle
                                    text: modelData.action
                                    color: root.foreground
                                    font.family: root.fontFamily
                                    font.pixelSize: Style.font.bodySmall
                                    font.bold: true
                                    anchors.verticalCenter: parent.verticalCenter
                                  }

                                  Text {
                                    text: "Original: " + Model.formatChordForDisplay(modelData.defaultChord)
                                    color: root.dim
                                    font.family: root.fontFamily
                                    font.pixelSize: Style.font.caption
                                    anchors.verticalCenter: parent.verticalCenter
                                    elide: Text.ElideRight
                                    width: Math.max(0, parent.width - sIcon.implicitWidth - sTitle.implicitWidth - Style.space(16))
                                  }
                                }

                                // Bottom row: 3 Buttons sharing equal width
                                Row {
                                  id: sBtns
                                  width: parent.width
                                  spacing: Style.space(6)
                                  readonly property real btnWidth: (width - spacing * 2) / 3

                                  readonly property string cur: modelData.currentChord || ""
                                  readonly property string defChord: modelData.defaultChord || ""
                                  readonly property string recChord: (modelData.recommendedChord && modelData.recommendedChord.trim()) ? modelData.recommendedChord : Model.getRecommendedSystemChord(defChord || cur)
                                  readonly property bool isDefault: Model.normalizeChord(cur) === Model.normalizeChord(defChord)
                                  readonly property bool isRec: Model.normalizeChord(cur) === Model.normalizeChord(recChord) && !isDefault
                                  readonly property bool isCustom: !isDefault && !isRec

                                  Button {
                                    width: parent.btnWidth
                                    iconText: "󰁌"
                                    text: Model.formatChordForDisplay(parent.defChord)
                                    tooltipText: "System default: " + Model.formatChordForDisplay(parent.defChord) + "\nClick to restore default"
                                    bordered: true
                                    fontSize: Style.font.caption
                                    iconSize: Style.font.bodySmall
                                    height: Style.space(30)
                                    selected: parent.isDefault
                                    accent: root.accent
                                    onClicked: root.resetSystemKeybinding(modelData.action)
                                  }

                                  Button {
                                    width: parent.btnWidth
                                    iconText: ""
                                    text: Model.formatChordForDisplay(parent.recChord)
                                    tooltipText: "Recommended alternative: " + Model.formatChordForDisplay(parent.recChord)
                                    bordered: true
                                    fontSize: Style.font.caption
                                    iconSize: Style.font.bodySmall
                                    height: Style.space(30)
                                    selected: parent.isRec
                                    accent: root.accent
                                    onClicked: root.setSystemKeybinding(modelData.action, parent.recChord, parent.defChord, modelData.dispatcher, modelData.arg, parent.recChord)
                                  }

                                  Button {
                                    width: parent.btnWidth
                                    iconText: "󰌌"
                                    text: parent.isCustom ? Model.formatChordForDisplay(parent.cur) : "Custom…"
                                    tooltipText: root.keybindingTooltip(parent)
                                    bordered: true
                                    fontSize: Style.font.caption
                                    iconSize: Style.font.bodySmall
                                    height: Style.space(30)
                                    selected: parent.isCustom
                                    accent: root.accent
                                    onClicked: root.openSystemKeyRecorder(modelData.action, modelData.defaultChord, modelData.dispatcher, modelData.arg)
                                  }
                                }
                              }

                              PanelSeparator {
                                visible: index < root.systemOverridesList.length - 1
                                width: parent.width
                                foreground: root.foreground
                              }
                            }
                          }
                        }
                      }

                      // Conflicting Shortcuts Section (Dynamic - only visible when conflicts exist)
                      BorderSurface {
                        visible: root.activeConflicts.length > 0
                        width: parent.width
                        height: conflictingCol.implicitHeight + Style.space(28)
                        color: Util.alpha(root.warning, 0.05)
                        borderSpec: Border.flat(Util.alpha(root.warning, 0.4), 1)
                        radius: Style.cornerRadius

                        Column {
                          id: conflictingCol
                          anchors.left: parent.left
                          anchors.right: parent.right
                          anchors.top: parent.top
                          anchors.margins: Style.space(14)
                          spacing: Style.space(14)

                          Row {
                            spacing: Style.space(8)
                            anchors.verticalCenter: undefined
                            Text {
                              text: "󰀪"
                              color: root.warning
                              font.family: root.fontFamily
                              font.pixelSize: Style.font.caption
                              font.bold: true
                            }
                            Text {
                              text: "CONFLICTING SHORTCUTS"
                              color: root.warning
                              font.family: root.fontFamily
                              font.pixelSize: Style.font.caption
                              font.bold: true
                              font.letterSpacing: 0.8
                            }
                          }

                          Repeater {
                            model: (root.opened && root.currentTabId === "keybindings") ? root.activeConflicts
                            : []

                            delegate: Column {
                              width: parent.width
                              spacing: Style.space(12)

                              Column {
                                width: parent.width
                                spacing: Style.space(8)

                                // Top row: Icon, Title, Description right from title
                                Row {
                                  width: parent.width
                                  spacing: Style.space(8)

                                  Text {
                                    id: cfIcon
                                    text: "󰀪"
                                    color: root.warning
                                    font.family: root.fontFamily
                                    font.pixelSize: Style.font.bodySmall
                                    anchors.verticalCenter: parent.verticalCenter
                                  }

                                  Text {
                                    id: cfTitle
                                    text: Model.formatChordForDisplay(modelData.chord)
                                    color: root.foreground
                                    font.family: root.fontFamily
                                    font.pixelSize: Style.font.bodySmall
                                    font.bold: true
                                    anchors.verticalCenter: parent.verticalCenter
                                  }

                                  Text {
                                    text: modelData.action1 + " conflicts with " + modelData.action2
                                    color: root.warning
                                    font.family: root.fontFamily
                                    font.pixelSize: Style.font.caption
                                    anchors.verticalCenter: parent.verticalCenter
                                    elide: Text.ElideRight
                                    width: Math.max(0, parent.width - cfIcon.implicitWidth - cfTitle.implicitWidth - Style.space(16))
                                  }
                                }

                                // Bottom row: 3 Buttons sharing equal width
                                Row {
                                  id: cfBtns
                                  width: parent.width
                                  spacing: Style.space(6)
                                  readonly property real btnWidth: (width - spacing * 2) / 3

                                  Button {
                                    width: parent.btnWidth
                                    iconText: "󰀪"
                                    text: "Resolve…"
                                    tooltipText: "Open dialog to resolve conflict between " + modelData.action1 + " and " + modelData.action2
                                    bordered: true
                                    fontSize: Style.font.caption
                                    iconSize: Style.font.bodySmall
                                    height: Style.space(30)
                                    accent: root.warning
                                    onClicked: root.triggerConflictResolution(modelData)
                                  }

                                  Button {
                                    width: parent.btnWidth
                                    iconText: ""
                                    text: Model.formatChordForDisplay(modelData.recommendedChord)
                                    tooltipText: "Move " + modelData.action2 + " to " + Model.formatChordForDisplay(modelData.recommendedChord)
                                    bordered: true
                                    fontSize: Style.font.caption
                                    iconSize: Style.font.bodySmall
                                    height: Style.space(30)
                                    accent: root.accent
                                    onClicked: {
                                      if (modelData.source === "system") {
                                        root.setSystemKeybinding(modelData.action2, modelData.recommendedChord, modelData.defaultChord, modelData.dispatcher, modelData.arg, modelData.recommendedChord)
                                      } else {
                                        root.checkAndApplyKeybinding(modelData.taskKey2, modelData.recommendedChord)
                                      }
                                    }
                                  }

                                  Button {
                                    width: parent.btnWidth
                                    iconText: "󰌌"
                                    text: "Custom…"
                                    tooltipText: "Choose a custom shortcut for " + modelData.action2
                                    bordered: true
                                    fontSize: Style.font.caption
                                    iconSize: Style.font.bodySmall
                                    height: Style.space(30)
                                    accent: root.accent
                                    onClicked: {
                                      if (modelData.source === "system") {
                                        root.openSystemKeyRecorder(modelData.action2, modelData.defaultChord, modelData.dispatcher, modelData.arg)
                                      } else {
                                        root.openKeyRecorder(modelData.taskKey2, modelData.action2)
                                      }
                                    }
                                  }
                                }
                              }

                              PanelSeparator {
                                visible: index < root.activeConflicts.length - 1
                                width: parent.width
                                foreground: root.foreground
                              }
                            }
                          }
                        }
                      }

                      // Keybindings Quick Reference & Info Card
                      BorderSurface {
                        width: parent.width
                        height: kbInfoCol.implicitHeight + Style.space(28)
                        color: Util.alpha(root.foreground, 0.03)
                        radius: Style.cornerRadius

                        Column {
                          id: kbInfoCol
                          anchors.left: parent.left
                          anchors.right: parent.right
                          anchors.top: parent.top
                          anchors.margins: Style.space(14)
                          spacing: Style.space(10)

                          Text {
                            text: "KEYBOARD SHORTCUTS REFERENCE"
                            color: root.accent
                            font.family: root.fontFamily
                            font.pixelSize: Style.font.caption
                            font.bold: true
                            font.letterSpacing: 0.8
                          }

                          Text {
                            width: parent.width
                            text: "On Linux with Apple devices, the Command (⌘) key acts as Super / Win, and Option (⌥) maps to Alt. Function keys can be toggled between standard F1–F12 and multimedia actions."
                            color: root.foreground
                            font.family: root.fontFamily
                            font.pixelSize: Style.font.bodySmall
                            wrapMode: Text.WordWrap
                          }
                        }
                      }
                    }

                    // =========================================================
                    // TAB: TRACKPAD
                    // =========================================================
                    Column {
                      id: trackpadTabContent
                      visible: root.currentTabId === "trackpad"
                      width: parent.width
                      spacing: Style.space(12)

                      // 1. Pointer Motion & Scrolling Card
                      BorderSurface {
                        width: parent.width
                        height: tpMotionCol.implicitHeight + Style.space(28)
                        color: Util.alpha(root.foreground, 0.03)
                        radius: Style.cornerRadius

                        Column {
                          id: tpMotionCol
                          anchors.left: parent.left
                          anchors.right: parent.right
                          anchors.top: parent.top
                          anchors.margins: Style.space(14)
                          spacing: Style.space(14)

                          Text {
                            text: "POINTER & SCROLLING"
                            color: root.accent
                            font.family: root.fontFamily
                            font.pixelSize: Style.font.caption
                            font.bold: true
                            font.letterSpacing: 0.8
                          }

                          // Option: Pointer Speed
                          Column {
                            width: parent.width
                            spacing: Style.space(6)

                            Row {
                              width: parent.width

                              Column {
                                width: parent.width - speedValText.implicitWidth
                                spacing: 2

                                Text {
                                  text: "Pointer Tracking Speed"
                                  color: root.foreground
                                  font.family: root.fontFamily
                                  font.pixelSize: Style.font.body
                                  font.bold: true
                                }

                                Text {
                                  text: "Overall cursor sensitivity and movement speed across the trackpad surface."
                                  color: root.dim
                                  font.family: root.fontFamily
                                  font.pixelSize: Style.font.caption
                                }
                              }

                              Text {
                                id: speedValText
                                text: {
                                  var sens = (root.status && root.status.trackpad) ? root.status.trackpad.sensitivity : 0.0
                                  var pct = Model.speedPercentFromSensitivity(sens)
                                  return pct + "%" + (pct === 50 ? " (Default)" : "")
                                }
                                color: root.accent
                                font.family: root.fontFamily
                                font.pixelSize: Style.font.caption
                                font.bold: true
                                anchors.verticalCenter: parent.verticalCenter
                              }
                            }

                            OmappleSlider {
                              width: parent.width
                              height: Style.space(24)
                              bar: root.bar
                              Accessible.name: "Pointer Tracking Speed"
                              inputBlocked: root.limineUpdating || limineProc.running
                              minimum: 0
                              maximum: 100
                              step: 5
                              integer: true
                              value: Model.speedPercentFromSensitivity(root.status && root.status.trackpad ? root.status.trackpad.sensitivity : 0.0)
                              onReleased: function(v) {
                                // Keyboard on the slider bypasses the limine overlay; mirror it.
                                if (root.limineUpdating || limineProc.running) return
                                root.setOption("trackpad_sensitivity", Model.sensitivityFromSpeedPercent(v))
                              }
                            }
                          }

                          PanelSeparator {
                            width: parent.width
                            foreground: root.foreground
                          }

                          // Option: Acceleration Profile
                          Column {
                            width: parent.width
                            spacing: Style.space(8)

                            Column {
                              width: parent.width
                              spacing: 2

                              Text {
                                text: "Pointer Acceleration Profile"
                                color: root.foreground
                                font.family: root.fontFamily
                                font.pixelSize: Style.font.body
                                font.bold: true
                              }

                              Text {
                                text: "Adaptive dynamically increases cursor travel during rapid finger flicks (standard macOS behavior), while Flat maintains a strict linear 1:1 speed ratio."
                                color: root.dim
                                font.family: root.fontFamily
                                font.pixelSize: Style.font.caption
                                wrapMode: Text.WordWrap
                                width: parent.width
                              }
                            }

                            Row {
                              width: parent.width
                              spacing: Style.space(8)
                              readonly property real btnWidth: (width - spacing) / 2

                              Button {
                                width: parent.btnWidth
                                text: "Adaptive (macOS Default)"
                                iconText: ""
                                bordered: true
                                selected: !(root.status && root.status.trackpad && root.status.trackpad.accelProfile === "flat")
                                onClicked: root.setOption("trackpad_accel_profile", "adaptive")
                              }

                              Button {
                                width: parent.btnWidth
                                text: "Flat (Linear 1:1)"
                                iconText: "󰄶"
                                bordered: true
                                selected: Boolean(root.status && root.status.trackpad && root.status.trackpad.accelProfile === "flat")
                                onClicked: root.setOption("trackpad_accel_profile", "flat")
                              }
                            }
                          }

                          PanelSeparator {
                            width: parent.width
                            foreground: root.foreground
                          }

                          // Option: Scroll Speed
                          Column {
                            width: parent.width
                            spacing: Style.space(6)

                            Row {
                              width: parent.width

                              Column {
                                width: parent.width - scrollValText.implicitWidth
                                spacing: 2

                                Text {
                                  text: "Two-Finger Scroll Speed"
                                  color: root.foreground
                                  font.family: root.fontFamily
                                  font.pixelSize: Style.font.body
                                  font.bold: true
                                }

                                Text {
                                  text: "Speed multiplier for vertical and horizontal two-finger scrolling."
                                  color: root.dim
                                  font.family: root.fontFamily
                                  font.pixelSize: Style.font.caption
                                }
                              }

                              Text {
                                id: scrollValText
                                text: {
                                  var f = (root.status && root.status.trackpad && root.status.trackpad.scrollFactor !== undefined)
                                    ? root.status.trackpad.scrollFactor
                                    : 1.0
                                  return Number(f).toFixed(2) + "x"
                                }
                                color: root.accent
                                font.family: root.fontFamily
                                font.pixelSize: Style.font.caption
                                font.bold: true
                                anchors.verticalCenter: parent.verticalCenter
                              }
                            }

                            OmappleSlider {
                              width: parent.width
                              height: Style.space(24)
                              bar: root.bar
                              Accessible.name: "Scrolling Speed"
                              inputBlocked: root.limineUpdating || limineProc.running
                              minimum: 10
                              maximum: 200
                              step: 5
                              integer: true
                              value: Math.round(((root.status && root.status.trackpad ? root.status.trackpad.scrollFactor : 1.0)) * 100)
                              onReleased: function(v) {
                                // Keyboard on the slider bypasses the limine overlay; mirror it.
                                if (root.limineUpdating || limineProc.running) return
                                root.setOption("trackpad_scroll_factor", (v / 100.0).toFixed(2))
                              }
                            }
                          }

                          PanelSeparator {
                            width: parent.width
                            foreground: root.foreground
                          }

                          // Option: Natural Scrolling
                          Row {
                            width: parent.width

                            Column {
                              width: parent.width - natScrollSwitch.width - Style.space(14)
                              spacing: 2
                              anchors.verticalCenter: parent.verticalCenter

                              Text {
                                text: "Natural Scrolling"
                                color: root.foreground
                                font.family: root.fontFamily
                                font.pixelSize: Style.font.body
                                font.bold: true
                              }

                              Text {
                                text: "Invert scroll direction so page content moves smoothly in the direction of your fingers (standard macOS scrolling)."
                                color: root.dim
                                font.family: root.fontFamily
                                font.pixelSize: Style.font.caption
                                wrapMode: Text.WordWrap
                                width: parent.width
                              }
                            }

                            KbdSwitch {
                              id: natScrollSwitch
                              Accessible.name: "Natural Scrolling"
                              anchors.verticalCenter: parent.verticalCenter
                              checked: Boolean(root.status && root.status.trackpad && root.status.trackpad.naturalScroll)
                              accent: root.accent
                              foreground: checked ? root.accent : root.foreground
                              onActivated: root.setOption("trackpad_natural_scroll", !(root.status && root.status.trackpad && root.status.trackpad.naturalScroll) ? "true" : "false")
                            }
                          }
                        }
                      }

                      // 3. Clicking & Multi-Touch Gestures Card
                      BorderSurface {
                        width: parent.width
                        height: tpGesturesCol.implicitHeight + Style.space(28)
                        color: Util.alpha(root.foreground, 0.03)
                        radius: Style.cornerRadius

                        Column {
                          id: tpGesturesCol
                          anchors.left: parent.left
                          anchors.right: parent.right
                          anchors.top: parent.top
                          anchors.margins: Style.space(14)
                          spacing: Style.space(14)

                          Text {
                            text: "CLICKING & GESTURES"
                            color: root.accent
                            font.family: root.fontFamily
                            font.pixelSize: Style.font.caption
                            font.bold: true
                            font.letterSpacing: 0.8
                          }

                          // Tap to Click
                          Row {
                            width: parent.width

                            Column {
                              width: parent.width - tapClickSwitch.width - Style.space(14)
                              spacing: 2
                              anchors.verticalCenter: parent.verticalCenter

                              Text {
                                text: "Tap to Click"
                                color: root.foreground
                                font.family: root.fontFamily
                                font.pixelSize: Style.font.body
                                font.bold: true
                              }

                              Text {
                                text: "Tap the trackpad surface with 1 finger for left-click and 2 fingers for right-click without having to depress the physical click mechanism."
                                color: root.dim
                                font.family: root.fontFamily
                                font.pixelSize: Style.font.caption
                                wrapMode: Text.WordWrap
                                width: parent.width
                              }
                            }

                            KbdSwitch {
                              id: tapClickSwitch
                              Accessible.name: "Tap to Click"
                              anchors.verticalCenter: parent.verticalCenter
                              checked: Boolean(root.status && root.status.trackpad && root.status.trackpad.tapToClick)
                              accent: root.accent
                              foreground: checked ? root.accent : root.foreground
                              onActivated: root.setOption("trackpad_tap_to_click", !(root.status && root.status.trackpad && root.status.trackpad.tapToClick) ? "true" : "false")
                            }
                          }

                          PanelSeparator {
                            width: parent.width
                            foreground: root.foreground
                          }

                          // Two-Finger Secondary Click
                          Row {
                            width: parent.width

                            Column {
                              width: parent.width - clickfingerSwitch.width - Style.space(14)
                              spacing: 2
                              anchors.verticalCenter: parent.verticalCenter

                              Text {
                                text: "Two-Finger Secondary Click"
                                color: root.foreground
                                font.family: root.fontFamily
                                font.pixelSize: Style.font.body
                                font.bold: true
                              }

                              Text {
                                text: "Click anywhere on the trackpad with two fingers to trigger right-click (Mac style) instead of pressing the bottom-right corner."
                                color: root.dim
                                font.family: root.fontFamily
                                font.pixelSize: Style.font.caption
                                wrapMode: Text.WordWrap
                                width: parent.width
                              }
                            }

                            KbdSwitch {
                              id: clickfingerSwitch
                              Accessible.name: "Two-Finger Secondary Click"
                              anchors.verticalCenter: parent.verticalCenter
                              checked: Boolean(root.status && root.status.trackpad && root.status.trackpad.clickfingerBehavior)
                              accent: root.accent
                              foreground: checked ? root.accent : root.foreground
                              onActivated: root.setOption("trackpad_clickfinger_behavior", !(root.status && root.status.trackpad && root.status.trackpad.clickfingerBehavior) ? "true" : "false")
                            }
                          }

                          PanelSeparator {
                            width: parent.width
                            foreground: root.foreground
                          }

                          // Three-Finger Drag
                          Row {
                            width: parent.width

                            Column {
                              width: parent.width - drag3fgSwitch.width - Style.space(14)
                              spacing: 2
                              anchors.verticalCenter: parent.verticalCenter

                              Text {
                                text: "Three-Finger Drag"
                                color: root.foreground
                                font.family: root.fontFamily
                                font.pixelSize: Style.font.body
                                font.bold: true
                              }

                              Text {
                                text: "Classic macOS gesture: place three fingers on the trackpad to drag windows, move items, or select text without clicking down. Disables 3-finger workspace swiping."
                                color: root.dim
                                font.family: root.fontFamily
                                font.pixelSize: Style.font.caption
                                wrapMode: Text.WordWrap
                                width: parent.width
                              }
                            }

                            KbdSwitch {
                              id: drag3fgSwitch
                              Accessible.name: "Three-Finger Drag"
                              anchors.verticalCenter: parent.verticalCenter
                              checked: Boolean(root.status && root.status.trackpad && root.status.trackpad.drag3fg > 0)
                              accent: root.accent
                              foreground: checked ? root.accent : root.foreground
                              onActivated: root.setOption("trackpad_drag_3fg", (root.status && root.status.trackpad && root.status.trackpad.drag3fg > 0) ? "0" : "1")
                            }
                          }

                          PanelSeparator {
                            width: parent.width
                            foreground: root.foreground
                          }

                          // Tap and Drag
                          Row {
                            width: parent.width

                            Column {
                              width: parent.width - tapDragSwitch.width - Style.space(14)
                              spacing: 2
                              anchors.verticalCenter: parent.verticalCenter

                              Text {
                                text: "Tap and Drag"
                                color: root.foreground
                                font.family: root.fontFamily
                                font.pixelSize: Style.font.body
                                font.bold: true
                              }

                              Text {
                                text: "Double-tap and slide without physical click to drag windows or highlight passages of text."
                                color: root.dim
                                font.family: root.fontFamily
                                font.pixelSize: Style.font.caption
                                wrapMode: Text.WordWrap
                                width: parent.width
                              }
                            }

                            KbdSwitch {
                              id: tapDragSwitch
                              Accessible.name: "Tap and Drag"
                              anchors.verticalCenter: parent.verticalCenter
                              checked: Boolean(root.status && root.status.trackpad && root.status.trackpad.tapAndDrag)
                              accent: root.accent
                              foreground: checked ? root.accent : root.foreground
                              onActivated: root.setOption("trackpad_tap_and_drag", !(root.status && root.status.trackpad && root.status.trackpad.tapAndDrag) ? "true" : "false")
                            }
                          }

                          PanelSeparator {
                            width: parent.width
                            foreground: root.foreground
                          }

                          // Drag Lock
                          Row {
                            width: parent.width

                            Column {
                              width: parent.width - dragLockSwitch.width - Style.space(14)
                              spacing: 2
                              anchors.verticalCenter: parent.verticalCenter

                              Text {
                                text: "Tap Drag Lock"
                                color: root.foreground
                                font.family: root.fontFamily
                                font.pixelSize: Style.font.body
                                font.bold: true
                              }

                              Text {
                                text: "Maintains drag selection when you briefly lift and reposition your finger across the trackpad, ending only after a single tap."
                                color: root.dim
                                font.family: root.fontFamily
                                font.pixelSize: Style.font.caption
                                wrapMode: Text.WordWrap
                                width: parent.width
                              }
                            }

                            KbdSwitch {
                              id: dragLockSwitch
                              Accessible.name: "Tap Drag Lock"
                              anchors.verticalCenter: parent.verticalCenter
                              checked: Boolean(root.status && root.status.trackpad && root.status.trackpad.dragLock)
                              accent: root.accent
                              foreground: checked ? root.accent : root.foreground
                              onActivated: root.setOption("trackpad_drag_lock", !(root.status && root.status.trackpad && root.status.trackpad.dragLock) ? "true" : "false")
                            }
                          }

                          PanelSeparator {
                            width: parent.width
                            foreground: root.foreground
                          }

                          // Middle Button Emulation
                          Row {
                            width: parent.width

                            Column {
                              width: parent.width - midEmulSwitch.width - Style.space(14)
                              spacing: 2
                              anchors.verticalCenter: parent.verticalCenter

                              Text {
                                text: "Middle Click Emulation"
                                color: root.foreground
                                font.family: root.fontFamily
                                font.pixelSize: Style.font.body
                                font.bold: true
                              }

                              Text {
                                text: "Simulate a middle mouse click by pressing left and right buttons simultaneously."
                                color: root.dim
                                font.family: root.fontFamily
                                font.pixelSize: Style.font.caption
                                wrapMode: Text.WordWrap
                                width: parent.width
                              }
                            }

                            KbdSwitch {
                              id: midEmulSwitch
                              Accessible.name: "Middle Click Emulation"
                              anchors.verticalCenter: parent.verticalCenter
                              checked: Boolean(root.status && root.status.trackpad && root.status.trackpad.middleButtonEmulation)
                              accent: root.accent
                              foreground: checked ? root.accent : root.foreground
                              onActivated: root.setOption("trackpad_middle_button_emulation", !(root.status && root.status.trackpad && root.status.trackpad.middleButtonEmulation) ? "true" : "false")
                            }
                          }

                          PanelSeparator {
                            width: parent.width
                            foreground: root.foreground
                          }

                          // 3-Finger Workspace Swiping
                          Row {
                            width: parent.width

                            Column {
                              width: parent.width - swipeWorkspacesSwitch.width - Style.space(14)
                              spacing: 2
                              anchors.verticalCenter: parent.verticalCenter

                              Text {
                                text: "3-Finger Workspace Swiping"
                                color: root.foreground
                                font.family: root.fontFamily
                                font.pixelSize: Style.font.body
                                font.bold: true
                              }

                              Text {
                                text: "Swipe horizontally across the trackpad with three fingers to switch between virtual workspaces. Disables 3-finger drag."
                                color: root.dim
                                font.family: root.fontFamily
                                font.pixelSize: Style.font.caption
                                wrapMode: Text.WordWrap
                                width: parent.width
                              }
                            }

                            KbdSwitch {
                              id: swipeWorkspacesSwitch
                              Accessible.name: "3-Finger Workspace Swiping"
                              anchors.verticalCenter: parent.verticalCenter
                              checked: Boolean(root.status && root.status.trackpad && root.status.trackpad.swipeWorkspaces)
                              accent: root.accent
                              foreground: checked ? root.accent : root.foreground
                              onActivated: root.setOption("trackpad_swipe_workspaces", !(root.status && root.status.trackpad && root.status.trackpad.swipeWorkspaces) ? "true" : "false")
                            }
                          }

                          PanelSeparator {
                            width: parent.width
                            foreground: root.foreground
                          }

                          // Tap Button Mapping
                          Column {
                            width: parent.width
                            spacing: Style.space(8)

                            Column {
                              width: parent.width
                              spacing: 2

                              Text {
                                text: "Multi-Finger Tap Button Order"
                                color: root.foreground
                                font.family: root.fontFamily
                                font.pixelSize: Style.font.body
                                font.bold: true
                              }

                              Text {
                                text: "Configure tap finger mapping: LRM maps 2 fingers to Right-Click and 3 fingers to Middle-Click (Mac style). LMR maps 2 fingers to Middle-Click and 3 fingers to Right-Click (X11 style)."
                                color: root.dim
                                font.family: root.fontFamily
                                font.pixelSize: Style.font.caption
                                wrapMode: Text.WordWrap
                                width: parent.width
                              }
                            }

                            Row {
                              width: parent.width
                              spacing: Style.space(8)
                              readonly property real btnWidth: (width - spacing) / 2

                              Button {
                                width: parent.btnWidth
                                text: "LRM: Left, Right, Middle (Mac)"
                                iconText: ""
                                bordered: true
                                selected: !(root.status && root.status.trackpad && root.status.trackpad.tapButtonMap === "lmr")
                                onClicked: root.setOption("trackpad_tap_button_map", "lrm")
                              }

                              Button {
                                width: parent.btnWidth
                                text: "LMR: Left, Middle, Right (X11)"
                                iconText: "󰄶"
                                bordered: true
                                selected: Boolean(root.status && root.status.trackpad && root.status.trackpad.tapButtonMap === "lmr")
                                onClicked: root.setOption("trackpad_tap_button_map", "lmr")
                              }
                            }
                          }
                        }
                      }

                      // 4. Palm Rejection & Axis Tuning Card
                      BorderSurface {
                        width: parent.width
                        height: tpPalmCol.implicitHeight + Style.space(28)
                        color: Util.alpha(root.foreground, 0.03)
                        radius: Style.cornerRadius

                        Column {
                          id: tpPalmCol
                          anchors.left: parent.left
                          anchors.right: parent.right
                          anchors.top: parent.top
                          anchors.margins: Style.space(14)
                          spacing: Style.space(14)

                          Text {
                            text: "PALM REJECTION & ADVANCED"
                            color: root.accent
                            font.family: root.fontFamily
                            font.pixelSize: Style.font.caption
                            font.bold: true
                            font.letterSpacing: 0.8
                          }

                          // Disable While Typing
                          Row {
                            width: parent.width

                            Column {
                              width: parent.width - dwtSwitch.width - Style.space(14)
                              spacing: 2
                              anchors.verticalCenter: parent.verticalCenter

                              Text {
                                text: "Disable While Typing (Palm Rejection)"
                                color: root.foreground
                                font.family: root.fontFamily
                                font.pixelSize: Style.font.body
                                font.bold: true
                              }

                              Text {
                                text: "Temporarily locks trackpad input while typing on the keyboard to prevent palms and thumbs from triggering accidental cursor movements."
                                color: root.dim
                                font.family: root.fontFamily
                                font.pixelSize: Style.font.caption
                                wrapMode: Text.WordWrap
                                width: parent.width
                              }
                            }

                            KbdSwitch {
                              id: dwtSwitch
                              Accessible.name: "Disable While Typing (Palm Rejection)"
                              anchors.verticalCenter: parent.verticalCenter
                              checked: Boolean(root.status && root.status.trackpad && root.status.trackpad.disableWhileTyping)
                              accent: root.accent
                              foreground: checked ? root.accent : root.foreground
                              onActivated: root.setOption("trackpad_disable_while_typing", !(root.status && root.status.trackpad && root.status.trackpad.disableWhileTyping) ? "true" : "false")
                            }
                          }

                          PanelSeparator {
                            width: parent.width
                            foreground: root.foreground
                          }

                          // Left-Handed Mode
                          Row {
                            width: parent.width

                            Column {
                              width: parent.width - leftHandSwitch.width - Style.space(14)
                              spacing: 2
                              anchors.verticalCenter: parent.verticalCenter

                              Text {
                                text: "Left-Handed Mode"
                                color: root.foreground
                                font.family: root.fontFamily
                                font.pixelSize: Style.font.body
                                font.bold: true
                              }

                              Text {
                                text: "Swaps physical primary (left) and secondary (right) button triggers for left-handed usage."
                                color: root.dim
                                font.family: root.fontFamily
                                font.pixelSize: Style.font.caption
                                wrapMode: Text.WordWrap
                                width: parent.width
                              }
                            }

                            KbdSwitch {
                              id: leftHandSwitch
                              Accessible.name: "Left-Handed Mode"
                              anchors.verticalCenter: parent.verticalCenter
                              checked: Boolean(root.status && root.status.trackpad && root.status.trackpad.leftHanded)
                              accent: root.accent
                              foreground: checked ? root.accent : root.foreground
                              onActivated: root.setOption("trackpad_left_handed", !(root.status && root.status.trackpad && root.status.trackpad.leftHanded) ? "true" : "false")
                            }
                          }

                          PanelSeparator {
                            width: parent.width
                            foreground: root.foreground
                          }

                          // Invert Horizontal Axis (Flip X)
                          Row {
                            width: parent.width

                            Column {
                              width: parent.width - flipXSwitch.width - Style.space(14)
                              spacing: 2
                              anchors.verticalCenter: parent.verticalCenter

                              Text {
                                text: "Invert Horizontal Axis (Flip X)"
                                color: root.foreground
                                font.family: root.fontFamily
                                font.pixelSize: Style.font.body
                                font.bold: true
                              }

                              Text {
                                text: "Invert horizontal left-to-right trackpad pointer motion."
                                color: root.dim
                                font.family: root.fontFamily
                                font.pixelSize: Style.font.caption
                                wrapMode: Text.WordWrap
                                width: parent.width
                              }
                            }

                            KbdSwitch {
                              id: flipXSwitch
                              Accessible.name: "Invert Horizontal Axis (Flip X)"
                              anchors.verticalCenter: parent.verticalCenter
                              checked: Boolean(root.status && root.status.trackpad && root.status.trackpad.flipX)
                              accent: root.accent
                              foreground: checked ? root.accent : root.foreground
                              onActivated: root.setOption("trackpad_flip_x", !(root.status && root.status.trackpad && root.status.trackpad.flipX) ? "true" : "false")
                            }
                          }

                          PanelSeparator {
                            width: parent.width
                            foreground: root.foreground
                          }

                          // Invert Vertical Axis (Flip Y)
                          Row {
                            width: parent.width

                            Column {
                              width: parent.width - flipYSwitch.width - Style.space(14)
                              spacing: 2
                              anchors.verticalCenter: parent.verticalCenter

                              Text {
                                text: "Invert Vertical Axis (Flip Y)"
                                color: root.foreground
                                font.family: root.fontFamily
                                font.pixelSize: Style.font.body
                                font.bold: true
                              }

                              Text {
                                text: "Invert vertical up-to-down trackpad pointer motion."
                                color: root.dim
                                font.family: root.fontFamily
                                font.pixelSize: Style.font.caption
                                wrapMode: Text.WordWrap
                                width: parent.width
                              }
                            }

                            KbdSwitch {
                              id: flipYSwitch
                              Accessible.name: "Invert Vertical Axis (Flip Y)"
                              anchors.verticalCenter: parent.verticalCenter
                              checked: Boolean(root.status && root.status.trackpad && root.status.trackpad.flipY)
                              accent: root.accent
                              foreground: checked ? root.accent : root.foreground
                              onActivated: root.setOption("trackpad_flip_y", !(root.status && root.status.trackpad && root.status.trackpad.flipY) ? "true" : "false")
                            }
                          }
                        }
                      }

                      // Restart Trackpad Driver Action Card
                      BorderSurface {
                        width: parent.width
                        height: Style.space(62)
                        color: Util.alpha(root.foreground, 0.03)
                        radius: Style.cornerRadius

                        Row {
                          anchors.fill: parent
                          anchors.leftMargin: Style.space(14)
                          anchors.rightMargin: Style.space(14)
                          anchors.verticalCenter: parent.verticalCenter

                          Column {
                            width: parent.width - restartTpBtn.width - Style.space(14)
                            anchors.verticalCenter: parent.verticalCenter
                            spacing: 2

                            Text {
                              text: "Restart Trackpad Driver"
                              color: root.foreground
                              font.family: root.fontFamily
                              font.pixelSize: Style.font.body
                              font.bold: true
                            }
                            Text {
                              text: "Reload the trackpad input driver if touch tracking or gestures become unresponsive."
                              color: root.dim
                              font.family: root.fontFamily
                              font.pixelSize: Style.font.caption
                            }
                          }

                          Button {
                            id: restartTpBtn
                            anchors.verticalCenter: parent.verticalCenter
                            text: root.applying ? "Restarting..." : "Restart Driver"
                            tooltipText: "Reload the trackpad input driver if touch tracking or gestures become unresponsive"
                            iconText: "󰑐"
                            iconSpinning: root.applying
                            bordered: true
                            height: Style.space(34)
                            fontSize: Style.font.caption
                            iconSize: Style.font.bodySmall
                            enabled: !root.applying
                            onClicked: root.restartTrackpad()
                          }
                        }
                      }
                    }

                    // =========================================================
                    // TAB 3: SOUND
                    // =========================================================
                    Column {
                      id: soundTabContent
                      visible: root.currentTabId === "sound"
                      width: parent.width
                      spacing: Style.space(12)

                      // 1. Speaker Calibration Plugin Section (above other options)
                      BorderSurface {
                        id: speakerCalSection
                        width: parent.width
                        visible: speakerCalSection.isInstalled || speakerCalSection.sourceAvailable
                        height: visible ? (scCol.implicitHeight + Style.space(32)) : 0
                        color: Util.alpha(root.foreground, 0.03)
                        borderSpec: Border.flat(Util.alpha(root.accent, 0.25), 1)
                        radius: Style.cornerRadius

                        readonly property var scInfo: (root.status && root.status.speakerCalibrator) ? root.status.speakerCalibrator : ({})
                        readonly property bool isInstalled: Boolean(scInfo && scInfo.installed)
                        readonly property bool catalogHasSource: {
                          if (!root.pluginList || root.pluginList.length === 0) return false
                          for (var i = 0; i < root.pluginList.length; i++) {
                            if (root.pluginList[i] && root.pluginList[i].id === "thefreshoffice.speaker-calibrator") {
                              return Boolean(root.pluginList[i].repo || root.pluginList[i].installCommand)
                            }
                          }
                          return false
                        }
                        readonly property bool sourceAvailable: Boolean(scInfo && scInfo.sourceAvailable) || catalogHasSource
                        readonly property bool isBusy: root.activePluginOpId === "thefreshoffice.speaker-calibrator"

                        Column {
                          id: scCol
                          anchors.left: parent.left
                          anchors.right: parent.right
                          anchors.top: parent.top
                          anchors.margins: Style.space(16)
                          spacing: Style.space(12)

                          // Section Header
                          Row {
                            width: parent.width
                            spacing: Style.space(10)

                            Text {
                              text: "󰓃"
                              color: root.accent
                              font.family: root.fontFamily
                              font.pixelSize: Style.font.title
                              anchors.verticalCenter: parent.verticalCenter
                            }

                            Column {
                              width: parent.width - Style.space(40)
                              anchors.verticalCenter: parent.verticalCenter
                              spacing: 2

                              Row {
                                spacing: Style.space(8)
                                anchors.verticalCenter: undefined

                                Text {
                                  text: "Speaker Calibration"
                                  color: root.foreground
                                  font.family: root.fontFamily
                                  font.pixelSize: Style.font.body
                                  font.bold: true
                                  anchors.verticalCenter: parent.verticalCenter
                                }

                                BorderSurface {
                                  visible: speakerCalSection.isInstalled
                                  anchors.verticalCenter: parent.verticalCenter
                                  height: Style.space(18)
                                  color: Util.alpha(root.accent, 0.15)
                                  radius: Style.space(2)
                                  leftPadding: Style.space(6)
                                  rightPadding: Style.space(6)

                                  Text {
                                    anchors.centerIn: parent
                                    text: "Installed" + (speakerCalSection.scInfo && speakerCalSection.scInfo.version ? (" v" + speakerCalSection.scInfo.version) : "")
                                    color: root.accent
                                    font.family: root.fontFamily
                                    font.pixelSize: Style.font.caption
                                    font.bold: true
                                  }
                                }
                              }

                              Text {
                                text: "Measure with internal microphones and generate adaptive, protected parametric speaker tuning tailored for Apple hardware."
                                color: root.dim
                                font.family: root.fontFamily
                                font.pixelSize: Style.font.caption
                                wrapMode: Text.WordWrap
                                width: parent.width
                              }
                            }
                          }

                          // Active profile notice if calibrated
                          BorderSurface {
                            visible: speakerCalSection.isInstalled && speakerCalSection.scInfo && Boolean(speakerCalSection.scInfo.activeProfile)
                            width: parent.width
                            height: Style.space(32)
                            color: Util.alpha(root.accent, 0.08)
                            radius: Style.space(2)

                            Row {
                              anchors.fill: parent
                              anchors.leftMargin: Style.space(10)
                              anchors.rightMargin: Style.space(10)
                              anchors.verticalCenter: parent.verticalCenter
                              spacing: Style.space(8)

                              Text {
                                text: "󰄲"
                                color: root.accent
                                font.family: root.fontFamily
                                font.pixelSize: Style.font.caption
                                anchors.verticalCenter: parent.verticalCenter
                              }

                              Text {
                                text: "Active profile: " + (speakerCalSection.scInfo ? speakerCalSection.scInfo.activeProfile : "")
                                color: root.foreground
                                font.family: root.fontFamily
                                font.pixelSize: Style.font.caption
                                elide: Text.ElideRight
                                width: parent.width - Style.space(32)
                                anchors.verticalCenter: parent.verticalCenter
                              }
                            }
                          }

                          // Creator appreciation & support note
                          BorderSurface {
                            width: parent.width
                            color: Util.alpha(root.accent, 0.05)
                            borderSpec: Border.flat(Util.alpha(root.accent, 0.2), 1)
                            radius: Style.space(2)
                            height: creatorAckRow.implicitHeight + Style.space(20)

                            Row {
                              id: creatorAckRow
                              anchors.left: parent.left
                              anchors.right: parent.right
                              anchors.top: parent.top
                              anchors.margins: Style.space(10)
                              spacing: Style.space(12)

                              Text {
                                id: heartAckIcon
                                text: "♥"
                                color: root.accent
                                font.family: root.fontFamily
                                font.pixelSize: Style.font.title
                                anchors.verticalCenter: parent.verticalCenter
                              }

                              Column {
                                width: parent.width - heartAckIcon.implicitWidth - Style.space(12)
                                anchors.verticalCenter: parent.verticalCenter
                                spacing: Style.space(2)

                                Text {
                                  text: "Thank you to @thefreshoffice for creating this plugin!"
                                  color: root.foreground
                                  font.family: root.fontFamily
                                  font.pixelSize: Style.font.caption
                                  font.bold: true
                                }

                                Text {
                                  text: "Enjoying the calibrated audio? Show some love and leave a heart (♥) for Speaker Calibrator on the Omarchy Plugins directory to support the creator!"
                                  color: root.dim
                                  font.family: root.fontFamily
                                  font.pixelSize: Style.font.caption
                                  wrapMode: Text.WordWrap
                                  width: parent.width
                                }
                              }
                            }
                          }

                          // Actions Row: Install / Open Calibration Panel / Uninstall / Web Link
                          Row {
                            width: parent.width
                            spacing: Style.space(10)

                            // One-click Install Button (if not installed)
                            Button {
                              visible: !speakerCalSection.isInstalled
                              text: speakerCalSection.isBusy ? "Installing Plugin..." : "Install Speaker Calibrator"
                              tooltipText: "One-click install from plugins.omarchy.org"
                              iconText: speakerCalSection.isBusy ? "󰑐" : "󰏔"
                              iconSpinning: speakerCalSection.isBusy
                              bordered: true
                              accent: root.accent
                              height: Style.space(34)
                              fontSize: Style.font.caption
                              iconSize: Style.font.bodySmall
                              enabled: !speakerCalSection.isBusy && root.activePluginOpId === ""
                              onClicked: root.installPlugin("https://github.com/thefreshoffice/omarchy-speaker-calibrator.git", "thefreshoffice.speaker-calibrator")
                            }

                            // Open Calibration Panel Button (if installed)
                            Button {
                              visible: speakerCalSection.isInstalled
                              text: "Open Calibration Panel"
                              tooltipText: "Open the Speaker Calibrator panel to start or tweak calibration"
                              iconText: "󰓃"
                              bordered: true
                              accent: root.accent
                              height: Style.space(34)
                              fontSize: Style.font.caption
                              iconSize: Style.font.bodySmall
                              enabled: !speakerCalSection.isBusy
                              onClicked: root.openSpeakerCalibrator()
                            }

                            // Uninstall Button (if installed)
                            Button {
                              visible: speakerCalSection.isInstalled
                              text: speakerCalSection.isBusy ? "Removing..." : "Uninstall"
                              tooltipText: "Uninstall and remove the Speaker Calibrator plugin"
                              iconText: speakerCalSection.isBusy ? "󰑐" : "󰆴"
                              iconSpinning: speakerCalSection.isBusy
                              bordered: true
                              height: Style.space(34)
                              fontSize: Style.font.caption
                              iconSize: Style.font.bodySmall
                              enabled: !speakerCalSection.isBusy && root.activePluginOpId === ""
                              onClicked: root.removePlugin("thefreshoffice.speaker-calibrator")
                            }

                            // Open plugin page on plugins.omarchy.org to leave a heart
                            Button {
                              text: "Leave a Heart ♥"
                              tooltipText: "Open Speaker Calibrator on plugins.omarchy.org to leave a heart ↗"
                              iconText: "󰖟"
                              bordered: true
                              height: Style.space(34)
                              fontSize: Style.font.caption
                              iconSize: Style.font.bodySmall
                              onClicked: root.openExternalUrl("https://plugins.omarchy.org/plugin.html?id=thefreshoffice.speaker-calibrator")
                            }

                            // GitHub repo button
                            Button {
                              tooltipText: "GitHub repository ↗"
                              iconText: "󰌹"
                              bordered: true
                              height: Style.space(34)
                              fontSize: Style.font.caption
                              iconSize: Style.font.bodySmall
                              onClicked: root.openExternalUrl("https://github.com/thefreshoffice/omarchy-speaker-calibrator")
                            }
                          }
                        }
                      }

                      // 2. Audio Subsystem Services card
                      BorderSurface {
                        width: parent.width
                        height: Style.space(62)
                        color: Util.alpha(root.foreground, 0.03)
                        radius: Style.cornerRadius

                        Row {
                          anchors.fill: parent
                          anchors.leftMargin: Style.space(14)
                          anchors.rightMargin: Style.space(14)
                          anchors.verticalCenter: parent.verticalCenter

                          Column {
                            width: parent.width - reloadAudioBtn.width - Style.space(14)
                            anchors.verticalCenter: parent.verticalCenter
                            spacing: 2

                            Text {
                              text: "Reload Audio Services"
                              color: root.foreground
                              font.family: root.fontFamily
                              font.pixelSize: Style.font.body
                              font.bold: true
                            }
                            Text {
                              text: "Restart PipeWire and WirePlumber to recover audio endpoints if the device becomes unresponsive."
                              color: root.dim
                              font.family: root.fontFamily
                              font.pixelSize: Style.font.caption
                            }
                          }

                          Button {
                            id: reloadAudioBtn
                            anchors.verticalCenter: parent.verticalCenter
                            text: root.applying ? "Reloading..." : "Reload"
                            tooltipText: "Restart PipeWire and WirePlumber user services"
                            iconText: "󰑐"
                            iconSpinning: root.applying
                            bordered: true
                            height: Style.space(34)
                            fontSize: Style.font.caption
                            iconSize: Style.font.bodySmall
                            enabled: !root.applying
                            onClicked: root.reloadAudioServices()
                          }
                        }
                      }
                    }

                    // =========================================================
                    // TAB 4: PLUGINS
                    // =========================================================
                    Column {
                      id: pluginsTabContent
                      visible: root.currentTabId === "plugins"
                      width: parent.width
                      spacing: Style.space(12)

                      // Toolbar: Search box, T2 filter, Installed filter, plugin count, and refresh
                      Item {
                        width: parent.width
                        height: Style.space(32)

                        Row {
                          anchors.left: parent.left
                          anchors.verticalCenter: parent.verticalCenter
                          spacing: Style.space(8)

                          Loader {
                            id: pluginSearchLoader
                            width: Style.space(220)
                            height: Style.space(32)
                            active: root.opened && root.currentTabId === "plugins"
                            sourceComponent: FocusScope {
                              id: pluginSearchScope
                              width: Style.space(220)
                              height: Style.space(32)

                              readonly property bool _focused: searchInput.activeFocus
                              readonly property bool _hot: searchMouseArea.containsMouse || _focused
                              readonly property var _borderSpec: Border.controlSpec(_focused ? "focus" : (_hot ? "hover-cursor" : "normal"), root.foreground, root.accent)

                              BorderSurface {
                                anchors.fill: parent
                                radius: Style.cornerRadius
                                color: Style.controlFill(pluginSearchScope._focused, pluginSearchScope._hot, root.foreground, root.accent)
                                borderSpec: pluginSearchScope._borderSpec
                              }

                              MouseArea {
                                id: searchMouseArea
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.IBeamCursor
                                onClicked: searchInput.forceActiveFocus()
                              }

                              Text {
                                anchors.left: parent.left
                                anchors.right: parent.right
                                anchors.leftMargin: Style.space(10)
                                anchors.rightMargin: Style.space(10)
                                anchors.verticalCenter: parent.verticalCenter
                                visible: searchInput.text.length === 0
                                text: "Search Apple plugins..."
                                font.pixelSize: Style.font.caption
                                font.family: root.fontFamily
                                color: Qt.darker(root.foreground, 1.6)
                                elide: Text.ElideRight
                              }

                              TextInput {
                                id: searchInput
                                anchors.left: parent.left
                                anchors.right: parent.right
                                anchors.leftMargin: Style.space(10)
                                anchors.rightMargin: Style.space(10)
                                anchors.verticalCenter: parent.verticalCenter
                                font.pixelSize: Style.font.caption
                                font.family: root.fontFamily
                                color: root.foreground
                                selectionColor: Style.selectionFillFor(root.foreground, root.accent)
                                selectedTextColor: root.foreground
                                selectByMouse: true
                                clip: true

                                // CRITICAL: readOnly must remain permanently true so Qt does not
                                // subscribe to QClipboard::dataChanged or read Wayland clipboard
                                // offers on the GUI thread to compute canPaste (QTBUG-149610).
                                readOnly: true

                                cursorVisible: activeFocus
                                cursorDelegate: Rectangle {
                                  width: 1
                                  color: root.foreground
                                  visible: searchInput.cursorVisible
                                  SequentialAnimation on opacity {
                                    running: searchInput.cursorVisible
                                    loops: Animation.Infinite
                                    PropertyAction { value: 1 }
                                    PauseAnimation { duration: 530 }
                                    PropertyAction { value: 0 }
                                    PauseAnimation { duration: 530 }
                                  }
                                }

                                text: root.pluginFilterQuery

                                Connections {
                                  target: root
                                  function onPluginFilterQueryChanged() {
                                    if (searchInput.text !== root.pluginFilterQuery) {
                                      searchInput.text = root.pluginFilterQuery
                                    }
                                  }
                                }

                                function syncQuery() {
                                  root.pluginFilterQuery = searchInput.text
                                }

                                Keys.onPressed: function(event) {
                                  if (event.key === Qt.Key_Escape) {
                                    searchInput.text = ""
                                    syncQuery()
                                    event.accepted = true
                                    return
                                  }

                                  var ctrl = Boolean(event.modifiers & Qt.ControlModifier)

                                  if (ctrl && event.key === Qt.Key_A) {
                                    searchInput.selectAll()
                                    event.accepted = true
                                    return
                                  }

                                  if (ctrl && (event.key === Qt.Key_C || event.key === Qt.Key_X)) {
                                    if (searchInput.selectionEnd > searchInput.selectionStart) {
                                      searchInput.copy()
                                      if (event.key === Qt.Key_X) {
                                        var s = searchInput.selectionStart
                                        searchInput.remove(s, searchInput.selectionEnd)
                                        searchInput.cursorPosition = s
                                        syncQuery()
                                      }
                                    }
                                    event.accepted = true
                                    return
                                  }

                                  if (event.key === Qt.Key_Backspace) {
                                    if (searchInput.selectionEnd > searchInput.selectionStart) {
                                      var s = searchInput.selectionStart
                                      searchInput.remove(s, searchInput.selectionEnd)
                                      searchInput.cursorPosition = s
                                      syncQuery()
                                    } else if (searchInput.cursorPosition > 0) {
                                      var pos = searchInput.cursorPosition
                                      var delCount = 1
                                      if (ctrl) {
                                        var t = searchInput.text
                                        var p = pos
                                        while (p > 0 && /\s/.test(t.charAt(p - 1))) p--
                                        while (p > 0 && !/\s/.test(t.charAt(p - 1))) p--
                                        delCount = pos - p
                                      }
                                      searchInput.remove(pos - delCount, pos)
                                      searchInput.cursorPosition = pos - delCount
                                      syncQuery()
                                    }
                                    event.accepted = true
                                    return
                                  }

                                  if (event.key === Qt.Key_Delete) {
                                    if (searchInput.selectionEnd > searchInput.selectionStart) {
                                      var s = searchInput.selectionStart
                                      searchInput.remove(s, searchInput.selectionEnd)
                                      searchInput.cursorPosition = s
                                      syncQuery()
                                    } else if (searchInput.cursorPosition < searchInput.text.length) {
                                      var pos = searchInput.cursorPosition
                                      var delCount = 1
                                      if (ctrl) {
                                        var t = searchInput.text
                                        var p = pos
                                        while (p < t.length && /\s/.test(t.charAt(p))) p++
                                        while (p < t.length && !/\s/.test(t.charAt(p))) p++
                                        delCount = p - pos
                                      }
                                      searchInput.remove(pos, pos + delCount)
                                      searchInput.cursorPosition = pos
                                      syncQuery()
                                    }
                                    event.accepted = true
                                    return
                                  }

                                  // Navigation keys are handled naturally by TextInput
                                  if (event.key === Qt.Key_Left || event.key === Qt.Key_Right ||
                                      event.key === Qt.Key_Home || event.key === Qt.Key_End ||
                                      event.key === Qt.Key_Tab || event.key === Qt.Key_Backtab) {
                                    return
                                  }

                                  // Ignore Ctrl+V to prevent any clipboard reading
                                  if (ctrl && event.key === Qt.Key_V) {
                                    event.accepted = true
                                    return
                                  }

                                  // Printable character input with bounded query length
                                  if (!ctrl && !(event.modifiers & Qt.AltModifier) && !(event.modifiers & Qt.MetaModifier) && event.text && event.text.length > 0) {
                                    var ch = event.text.charCodeAt(0)
                                    if (ch >= 32 && ch !== 127) {
                                      if (searchInput.selectionEnd > searchInput.selectionStart) {
                                        var s = searchInput.selectionStart
                                        searchInput.remove(s, searchInput.selectionEnd)
                                        searchInput.cursorPosition = s
                                      }
                                      if (searchInput.text.length < 128) {
                                        var pos = searchInput.cursorPosition
                                        searchInput.insert(pos, event.text)
                                        searchInput.cursorPosition = pos + event.text.length
                                        syncQuery()
                                      }
                                      event.accepted = true
                                      return
                                    }
                                  }
                                }
                              }
                            }
                          }

                          Button {
                            id: t2FilterBtn
                            visible: Boolean(root.status && root.status.isT2)
                            height: Style.space(32)
                            fontSize: Style.font.caption
                            iconSize: Style.font.bodySmall
                            iconText: ""
                            text: "T2 plugins only"
                            bordered: true
                            selected: root.filterT2Only
                            tooltipText: root.filterT2Only ? "Show all Apple plugins" : "Show only plugins tailored specifically for Apple T2 MacBooks"
                            onClicked: root.filterT2Only = !root.filterT2Only
                          }

                          Button {
                            id: installedFilterBtn
                            height: Style.space(32)
                            fontSize: Style.font.caption
                            iconSize: Style.font.bodySmall
                            iconText: "󰄲"
                            text: "Installed"
                            bordered: true
                            selected: root.pluginFilterMode === 1
                            tooltipText: root.pluginFilterMode === 1 ? "Show all plugins" : "Show only installed plugins"
                            onClicked: root.pluginFilterMode = (root.pluginFilterMode === 1 ? 0 : 1)
                          }
                        }

                        Row {
                          anchors.right: parent.right
                          anchors.verticalCenter: parent.verticalCenter
                          spacing: Style.space(10)

                          Text {
                            anchors.verticalCenter: parent.verticalCenter
                            text: root.filteredPlugins.length + " plugins"
                            color: root.dim
                            font.family: root.fontFamily
                            font.pixelSize: Style.font.caption
                          }

                          Button {
                            id: refreshPluginsBtn
                            height: Style.space(32)
                            iconText: "󰑐"
                            tooltipText: "Refresh plugins catalog"
                            bordered: true
                            iconSpinning: root.pluginsLoading
                            enabled: !root.pluginsLoading
                            onClicked: root.fetchPlugins(true)
                          }
                        }
                      }

                      // Operation in progress / feedback banner
                      BorderSurface {
                        visible: root.pluginActionStatus !== ""
                        width: parent.width
                        height: Style.space(40)
                        radius: Style.cornerRadius
                        color: Util.alpha(Commons.Color.accent, 0.12)
                        borderSpec: Border.flat(Commons.Color.accent, 1)

                        Row {
                          anchors.fill: parent
                          anchors.leftMargin: Style.space(12)
                          anchors.rightMargin: Style.space(12)
                          anchors.verticalCenter: parent.verticalCenter
                          spacing: Style.space(8)

                          Text {
                            text: root.activePluginOpId !== "" ? "󰑐" : "󰄲"
                            color: Commons.Color.accent
                            font.family: root.fontFamily
                            font.pixelSize: Style.font.body
                          }

                          Text {
                            width: parent.width - Style.space(60)
                            text: root.pluginActionStatus
                            color: root.foreground
                            font.family: root.fontFamily
                            font.pixelSize: Style.font.caption
                            font.bold: true
                            elide: Text.ElideRight
                          }

                          MouseArea {
                            width: Style.space(20)
                            height: Style.space(20)
                            anchors.verticalCenter: parent.verticalCenter
                            visible: root.activePluginOpId === ""
                            cursorShape: Qt.PointingHandCursor
                            onClicked: root.pluginActionStatus = ""

                            Text {
                              anchors.centerIn: parent
                              text: "󰅖"
                              color: root.dim
                              font.family: root.fontFamily
                              font.pixelSize: Style.font.caption
                            }
                          }
                        }
                      }

                      // Loading State
                      BorderSurface {
                        visible: root.pluginsLoading && root.pluginList.length === 0
                        width: parent.width
                        height: Style.space(100)
                        radius: Style.cornerRadius
                        color: Util.alpha(root.foreground, 0.03)

                        Column {
                          anchors.centerIn: parent
                          spacing: Style.space(8)

                          Text {
                            anchors.horizontalCenter: parent.horizontalCenter
                            text: "󰑐"
                            color: Commons.Color.accent
                            font.family: root.fontFamily
                            font.pixelSize: Style.font.title
                          }

                          Text {
                            anchors.horizontalCenter: parent.horizontalCenter
                            text: "Fetching plugin catalog from plugins.omarchy.org..."
                            color: root.dim
                            font.family: root.fontFamily
                            font.pixelSize: Style.font.caption
                          }
                        }
                      }

                      // Empty State
                      BorderSurface {
                        visible: !root.pluginsLoading && root.filteredPlugins.length === 0
                        width: parent.width
                        height: Style.space(100)
                        radius: Style.cornerRadius
                        color: Util.alpha(root.foreground, 0.03)

                        Column {
                          anchors.centerIn: parent
                          spacing: Style.space(8)

                          Text {
                            anchors.horizontalCenter: parent.horizontalCenter
                            text: "󰍉"
                            color: root.dim
                            font.family: root.fontFamily
                            font.pixelSize: Style.font.title
                          }

                          Text {
                            anchors.horizontalCenter: parent.horizontalCenter
                            text: "No plugins found matching your filter."
                            color: root.dim
                            font.family: root.fontFamily
                            font.pixelSize: Style.font.body
                          }
                        }
                      }

                      // Plugin Cards Repeater
                      Repeater {
                        model: (root.opened && root.currentTabId === "plugins") ? root.filteredPlugins
                        : []

                        delegate: BorderSurface {
                          id: pluginCard
                          width: parent.width
                          implicitHeight: pluginCardCol.implicitHeight + Style.space(28)
                          height: implicitHeight
                          color: Util.alpha(root.foreground, 0.03)
                          borderSpec: modelData.updateAvailable
                            ? Border.flat(Commons.Color.accent, 1)
                            : (modelData.installed ? Border.flat(Util.alpha(root.foreground, 0.16), 1) : Border.none())
                          radius: Style.cornerRadius

                          readonly property bool isBusy: root.activePluginOpId === modelData.id

                          Column {
                            id: pluginCardCol
                            anchors.left: parent.left
                            anchors.right: parent.right
                            anchors.top: parent.top
                            anchors.margins: Style.space(14)
                            spacing: Style.space(10)

                            // 1. Header Line: Icon, Title, Author, Version, Status Badges
                            Row {
                              width: parent.width
                              spacing: Style.space(10)

                              Rectangle {
                                width: Style.space(34)
                                height: Style.space(34)
                                radius: Style.cornerRadius
                                color: modelData.updateAvailable
                                  ? Util.alpha(Commons.Color.accent, 0.2)
                                  : (modelData.installed ? Util.alpha(root.foreground, 0.08) : Util.alpha(root.foreground, 0.04))
                                anchors.verticalCenter: parent.verticalCenter

                                Text {
                                  anchors.centerIn: parent
                                  text: modelData.name && modelData.name.length > 0 ? modelData.name.substring(0, 1).toUpperCase() : "󰏖"
                                  textFormat: Text.PlainText
                                  color: modelData.updateAvailable ? Commons.Color.accent : (modelData.installed ? root.foreground : root.dim)
                                  font.family: root.fontFamily
                                  font.pixelSize: Style.font.body
                                  font.bold: true
                                }
                              }

                              Column {
                                width: parent.width - Style.space(34) - Style.space(10) - badgesRow.width - Style.space(10)
                                anchors.verticalCenter: parent.verticalCenter
                                spacing: 2

                                Row {
                                  spacing: Style.space(6)

                                  Text {
                                    text: modelData.name
                                    textFormat: Text.PlainText
                                    color: root.foreground
                                    font.family: root.fontFamily
                                    font.pixelSize: Style.font.body
                                    font.bold: true
                                    elide: Text.ElideRight
                                  }

                                  Text {
                                    text: "v" + modelData.version
                                    textFormat: Text.PlainText
                                    color: Commons.Color.accent
                                    font.family: root.fontFamily
                                    font.pixelSize: Style.font.caption
                                    font.bold: true
                                  }

                                  Text {
                                    visible: Boolean(modelData.rankLabel)
                                    text: modelData.rankLabel
                                    textFormat: Text.PlainText
                                    color: Commons.Color.accent
                                    font.family: root.fontFamily
                                    font.pixelSize: Style.font.caption
                                    font.bold: true
                                  }

                                  Text {
                                    visible: Boolean(modelData.stars && modelData.stars > 0)
                                    text: "★ " + modelData.stars
                                    color: root.dim
                                    font.family: root.fontFamily
                                    font.pixelSize: Style.font.caption
                                  }

                                  Text {
                                    visible: Boolean(modelData.hearts && modelData.hearts > 0)
                                    text: "♥ " + modelData.hearts
                                    color: root.dim
                                    font.family: root.fontFamily
                                    font.pixelSize: Style.font.caption
                                  }
                                }

                                Text {
                                  text: "by " + modelData.author + " · " + modelData.id
                                  textFormat: Text.PlainText
                                  color: root.dim
                                  font.family: root.fontFamily
                                  font.pixelSize: Style.font.caption
                                  elide: Text.ElideRight
                                }
                              }

                              // Status Badges
                              Row {
                                id: badgesRow
                                anchors.verticalCenter: parent.verticalCenter
                                spacing: Style.space(6)

                                // T2 Specific Badge
                                Rectangle {
                                  visible: Boolean(modelData.isT2 || modelData.isExactT2)
                                  height: Style.space(22)
                                  width: t2BadgeRow.implicitWidth + Style.space(12)
                                  radius: Style.cornerRadius
                                  color: Util.alpha(Commons.Color.accent, 0.14)
                                  border.color: Util.alpha(Commons.Color.accent, 0.5)
                                  border.width: 1

                                  Row {
                                    id: t2BadgeRow
                                    anchors.centerIn: parent
                                    spacing: Style.space(4)
                                    Text {
                                      text: ""
                                      color: Commons.Color.accent
                                      font.family: root.fontFamily
                                      font.pixelSize: Style.font.caption
                                    }
                                    Text {
                                      text: "T2"
                                      color: Commons.Color.accent
                                      font.family: root.fontFamily
                                      font.pixelSize: Style.font.caption
                                      font.bold: true
                                    }
                                  }
                                }

                                // Update Available Badge
                                Rectangle {
                                  visible: modelData.updateAvailable
                                  height: Style.space(22)
                                  width: updateBadgeText.implicitWidth + Style.space(12)
                                  radius: Style.cornerRadius
                                  color: Util.alpha(Commons.Color.accent, 0.2)
                                  border.color: Commons.Color.accent
                                  border.width: 1

                                  Text {
                                    id: updateBadgeText
                                    anchors.centerIn: parent
                                    text: "󰚰 Update Available"
                                    color: Commons.Color.accent
                                    font.family: root.fontFamily
                                    font.pixelSize: Style.font.caption
                                    font.bold: true
                                  }
                                }


                                // Available (not installed) Badge
                                Rectangle {
                                  visible: !modelData.installed
                                  height: Style.space(22)
                                  width: availBadgeText.implicitWidth + Style.space(12)
                                  radius: Style.cornerRadius
                                  color: Util.alpha(root.foreground, 0.04)

                                  Text {
                                    id: availBadgeText
                                    anchors.centerIn: parent
                                    text: "Available"
                                    color: root.dim
                                    font.family: root.fontFamily
                                    font.pixelSize: Style.font.caption
                                  }
                                }

                                // Toggle Switch to enable/disable plugin (for installed plugins)
                                KbdSwitch {
                                  id: cardToggleSwitch
                                  Accessible.name: modelData && modelData.name ? "Toggle " + modelData.name : "Toggle plugin"
                                  visible: Boolean(modelData && modelData.installed)
                                  anchors.verticalCenter: parent.verticalCenter
                                  checked: Boolean(modelData && modelData.installed && modelData.enabled)
                                  accent: root.accent
                                  foreground: checked ? root.accent : root.foreground
                                  busy: pluginCard.isBusy
                                  enabled: !pluginCard.isBusy && root.activePluginOpId === ""
                                  onActivated: root.togglePlugin(modelData.id, !modelData.enabled)

                                  PanelToolTip {
                                    visible: cardToggleSwitch.containsMouse
                                    text: (modelData && modelData.enabled) ? "Enabled" : "Disabled"
                                  }
                                }
                              }
                            }

                            // 2. Description
                            Text {
                              width: parent.width
                              text: modelData.description
                              textFormat: Text.PlainText
                              color: root.foreground
                              font.family: root.fontFamily
                              font.pixelSize: Style.font.caption
                              wrapMode: Text.WordWrap
                              lineHeight: 1.25
                            }

                            // 3. Actions Row
                            Row {
                              width: parent.width
                              spacing: Style.space(8)

                              // Install button (if not installed)
                              Button {
                                visible: !modelData.installed
                                tooltipText: pluginCard.isBusy ? "Installing..." : "Install"
                                iconText: pluginCard.isBusy ? "󰑐" : "󰏔"
                                iconSpinning: pluginCard.isBusy
                                bordered: true
                                accent: root.accent
                                enabled: !pluginCard.isBusy && root.activePluginOpId === ""
                                onClicked: root.installPlugin(modelData.repo || modelData.installCommand, modelData.id)
                              }

                              // Update button (if update available)
                              Button {
                                visible: modelData.installed && modelData.updateAvailable
                                tooltipText: pluginCard.isBusy ? "Updating..." : ("Update to v" + modelData.version)
                                iconText: pluginCard.isBusy ? "󰑐" : "󰚰"
                                iconSpinning: pluginCard.isBusy
                                bordered: true
                                accent: root.accent
                                enabled: !pluginCard.isBusy && root.activePluginOpId === ""
                                onClicked: root.updatePlugin(modelData.id)
                              }

                              // Remove button (if installed)
                              Button {
                                visible: modelData.installed
                                tooltipText: pluginCard.isBusy ? "Removing..." : "Remove"
                                iconText: pluginCard.isBusy ? "󰑐" : "󰆴"
                                iconSpinning: pluginCard.isBusy
                                bordered: true
                                enabled: !pluginCard.isBusy && root.activePluginOpId === ""
                                onClicked: root.removePlugin(modelData.id)
                              }

                              Item {
                                width: 1
                                height: 1
                              }

                              // External link to Omarchy Plugins website page
                              Button {
                                tooltipText: "Plugins page ↗"
                                iconText: "󰖟"
                                bordered: true
                                onClicked: {
                                  var pageUrl = modelData.webUrl || ("https://plugins.omarchy.org/plugin.html?id=" + encodeURIComponent(modelData.id))
                                  root.openExternalUrl(pageUrl)
                                }
                              }

                              // External link to repository
                              Button {
                                visible: modelData.repo && modelData.repo.length > 0
                                tooltipText: "GitHub ↗"
                                iconText: "󰌹"
                                bordered: true
                                onClicked: root.openExternalUrl(modelData.repo)
                              }
                            }
                          }
                        }
                      }
                    }
                  }
                }
              }
            }
          }

          // Blocking overlay when limine-update is in progress
          Rectangle {
            id: limineBlockingOverlay
            // Limine updates run long enough to need a time anchor; elapsed
            // is shown after 5 s so a fast apply still reads as instant.
            property int elapsed: 0
            visible: root.limineUpdating || limineProc.running
            anchors.fill: parent
            radius: Style.cornerRadius
            color: Qt.rgba(0, 0, 0, 0.85)
            z: 9999
            Timer {
              running: limineBlockingOverlay.visible
              repeat: true
              interval: 1000
              onTriggered: limineBlockingOverlay.elapsed += 1
              onRunningChanged: if (!running) limineBlockingOverlay.elapsed = 0
            }

            // Block all mouse interaction with the panel
            MouseArea {
              anchors.fill: parent
              hoverEnabled: true
              preventStealing: true
              onClicked: {}
            }

            Column {
              anchors.centerIn: parent
              spacing: Style.space(16)
              width: Math.min(parent.width - Style.space(64), Style.space(520))

              Text {
                id: spinnerIcon
                anchors.horizontalCenter: parent.horizontalCenter
                text: "󰑮"
                font.family: root.fontFamily
                font.pixelSize: Style.font.title * 2.2
                color: root.accent

                RotationAnimation on rotation {
                  from: 0
                  to: 360
                  duration: 1200
                  loops: Animation.Infinite
                  running: root.limineUpdating || limineProc.running
                }
              }

              Text {
                anchors.horizontalCenter: parent.horizontalCenter
                text: limineBlockingOverlay.elapsed >= 5
                  ? "Applying System Changes  \u2014  " + limineBlockingOverlay.elapsed + "s"
                  : "Applying System Changes"
                font.family: root.fontFamily
                font.pixelSize: Style.font.title
                font.bold: true
                color: root.foreground
              }

              Text {
                anchors.horizontalCenter: parent.horizontalCenter
                text: "Updating system startup and power settings.\n\nThis process takes a moment to safely apply the changes. Please be patient while it finishes."
                font.family: root.fontFamily
                font.pixelSize: Style.font.body
                color: root.dim
                horizontalAlignment: Text.AlignHCenter
                wrapMode: Text.WordWrap
                width: parent.width
                lineHeight: 1.2
              }
            }
          }

          // T2 fixes confirmation dialog
          Rectangle {
            id: t2FixesDialogOverlay
            visible: root.t2FixesConfirmOpen && !root.limineUpdating && !limineProc.running
            anchors.fill: parent
            radius: Style.cornerRadius
            color: Qt.rgba(0, 0, 0, 0.75)
            z: 9997

            // Absorb background clicks
            MouseArea {
              anchors.fill: parent
              onClicked: {}
            }

            BorderSurface {
              anchors.centerIn: parent
              width: Math.min(parent.width - Style.space(32), Style.space(660))
              height: Math.min(parent.height - Style.space(32), Style.space(480))
              color: Commons.Color.popups.background
              borderSpec: Border.flat(Commons.Color.accent, Style.normalBorderWidth)
              radius: Style.cornerRadius

              Item {
                anchors.fill: parent

                // Header
                Row {
                  id: t2HeaderRow
                  anchors.top: parent.top
                  anchors.left: parent.left
                  anchors.right: parent.right
                  anchors.margins: Style.space(20)
                  spacing: Style.space(12)

                  Text {
                    text: ""
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.title * 1.5
                    color: root.accent
                    anchors.verticalCenter: parent.verticalCenter
                  }
                  Column {
                    spacing: 2
                    Text {
                      text: "Apply T2 fixes only"
                      font.family: root.fontFamily
                      font.pixelSize: Style.font.title
                      font.bold: true
                      color: root.foreground
                    }
                    Text {
                      text: "Hardware-specific stability and power optimizations for Apple T2 MacBooks"
                      font.family: root.fontFamily
                      font.pixelSize: Style.font.caption
                      color: root.dim
                    }
                  }
                }

                // Explanation Banner
                BorderSurface {
                  id: t2SummaryBox
                  anchors.top: t2HeaderRow.bottom
                  anchors.topMargin: Style.space(10)
                  anchors.left: parent.left
                  anchors.right: parent.right
                  anchors.leftMargin: Style.space(20)
                  anchors.rightMargin: Style.space(20)
                  implicitHeight: t2SummaryText.implicitHeight + Style.space(16)
                  height: implicitHeight
                  color: Util.alpha(root.accent, 0.08)
                  borderSpec: Border.flat(Util.alpha(root.accent, 0.28), 1)
                  radius: Style.cornerRadius

                  Text {
                    id: t2SummaryText
                    anchors.fill: parent
                    anchors.margins: Style.space(10)
                    text: "Without these fixes, Omarchy will not behave properly on Apple devices containing the T2 chip because of missing specific configurations needed for T2 hardware.\n\nApplying the T2 fixes sets inactive Ethernet interfaces to unmanaged to prevent post-suspend DHCP freezes, and enables PCIe ports compatibility (pcie_ports=compat) to allow deep bus power saving and prevent power glitches."
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.bodySmall
                    color: root.foreground
                    wrapMode: Text.WordWrap
                    lineHeight: 1.2
                  }
                }

                // Footer Buttons
                Row {
                  id: t2FooterRow
                  anchors.bottom: parent.bottom
                  anchors.right: parent.right
                  anchors.margins: Style.space(20)
                  spacing: Style.space(10)
                  z: 2

                  Button {
                    text: "Cancel"
                    bordered: true
                    onClicked: {
                      root.t2FixesConfirmOpen = false
                      root.dismissT2FixesPrompt()
                    }
                  }

                  Button {
                    text: "Apply T2 fixes only"
                    iconText: ""
                    bordered: true
                    accent: root.accent
                    selected: true
                    onClicked: {
                      root.applyT2Fixes()
                    }
                  }
                }

                // Scrollable list of options
                Flickable {
                  id: t2OptFlickable
                  anchors.top: t2SummaryBox.bottom
                  anchors.topMargin: Style.space(12)
                  anchors.bottom: t2FooterRow.top
                  anchors.bottomMargin: Style.space(12)
                  anchors.left: parent.left
                  anchors.right: parent.right
                  anchors.leftMargin: Style.space(20)
                  anchors.rightMargin: Style.space(20)
                  contentWidth: width
                  contentHeight: t2OptContentCol.implicitHeight
                  boundsBehavior: Flickable.StopAtBounds
                  flickableDirection: Flickable.VerticalFlick
                  interactive: contentHeight > height
                  ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }
                  clip: true

                  Column {
                    id: t2OptContentCol
                    width: parent.width
                    spacing: Style.space(14)

                    Column {
                      width: parent.width
                      spacing: Style.space(6)

                      Text {
                        text: "T2 HARDWARE FIXES"
                        font.family: root.fontFamily
                        font.pixelSize: Style.font.caption
                        font.bold: true
                        color: root.accent
                        font.letterSpacing: 0.8
                      }

                      Repeater {
                        model: (root.opened && root.t2FixesConfirmOpen) ? [
                          {
                            title: "Ethernet Management",
                            val: Model.areAllEthernetUnmanaged(root.status) ? "Unmanaged (Already applied)" : "Unmanaged (All devices)",
                            desc: "Sets all inactive T2 network interfaces (such as Apple iBridge CDC-NCM) to unmanaged to prevent NetworkManager DHCP query stalls after sleep/wake.",
                            applied: Model.areAllEthernetUnmanaged(root.status)
                          },
                          {
                            title: "PCIe ports compatibility",
                            val: Boolean(root.status && root.status.pciePortsCompat) ? "Enabled (Already applied)" : "Enabled",
                            desc: "Enables low-power states on internal PCIe buses (pcie_ports=compat in bootloader) to eliminate battery drain and prevent power glitches on T2 MacBooks.",
                            applied: Boolean(root.status && root.status.pciePortsCompat)
                          }
                        ]
                        : []

                        delegate: BorderSurface {
                          width: parent.width
                          implicitHeight: t2OptRow.implicitHeight + Style.space(12)
                          height: implicitHeight
                          color: Util.alpha(root.foreground, 0.03)
                          radius: Style.cornerRadius

                          Row {
                            id: t2OptRow
                            anchors.fill: parent
                            anchors.margins: Style.space(8)
                            spacing: Style.space(8)

                            Text {
                              text: modelData.applied ? "" : "•"
                              color: root.accent
                              font.bold: true
                              font.family: root.fontFamily
                            }
                            Column {
                              width: parent.width - Style.space(20)
                              spacing: 2
                              Row {
                                spacing: Style.space(8)
                                Text {
                                  text: modelData.title + ":"
                                  font.family: root.fontFamily
                                  font.pixelSize: Style.font.bodySmall
                                  font.bold: true
                                  color: root.foreground
                                }
                                Text {
                                  text: modelData.val
                                  font.family: root.fontFamily
                                  font.pixelSize: Style.font.bodySmall
                                  font.bold: true
                                  color: root.accent
                                }
                              }
                              Text {
                                text: modelData.desc
                                font.family: root.fontFamily
                                font.pixelSize: Style.font.caption
                                color: root.dim
                                wrapMode: Text.WordWrap
                                width: parent.width
                              }
                            }
                          }
                        }
                      }
                    }
                  }
                }
              }
            }
          }

          // Recommended options confirmation dialog
          Rectangle {
            id: recommendedDialogOverlay
            visible: root.recommendedConfirmOpen && !root.limineUpdating && !limineProc.running
            anchors.fill: parent
            radius: Style.cornerRadius
            color: Qt.rgba(0, 0, 0, 0.75)
            z: 9997

            // Absorb background clicks
            MouseArea {
              anchors.fill: parent
              onClicked: {}
            }

            BorderSurface {
              anchors.centerIn: parent
              width: Math.min(parent.width - Style.space(32), Style.space(660))
              height: Math.min(parent.height - Style.space(32), Style.space(620))
              color: Commons.Color.popups.background
              borderSpec: Border.flat(Commons.Color.accent, Style.normalBorderWidth)
              radius: Style.cornerRadius

              Item {
                anchors.fill: parent

                // Header
                Row {
                  id: recHeaderRow
                  anchors.top: parent.top
                  anchors.left: parent.left
                  anchors.right: parent.right
                  anchors.margins: Style.space(20)
                  spacing: Style.space(12)

                  Text {
                    text: "󰁨"
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.title * 1.5
                    color: root.accent
                    anchors.verticalCenter: parent.verticalCenter
                  }
                  Column {
                    spacing: 2
                    Text {
                      text: "Apply recommended options"
                      font.family: root.fontFamily
                      font.pixelSize: Style.font.title
                      font.bold: true
                      color: root.foreground
                    }
                    Text {
                      text: "Optimized suspend, battery life, trackpad, and Mac keybindings configuration"
                      font.family: root.fontFamily
                      font.pixelSize: Style.font.caption
                      color: root.dim
                    }
                  }
                }

                // Explanation Banner
                BorderSurface {
                  id: recSummaryBox
                  anchors.top: recHeaderRow.bottom
                  anchors.topMargin: Style.space(10)
                  anchors.left: parent.left
                  anchors.right: parent.right
                  anchors.leftMargin: Style.space(20)
                  anchors.rightMargin: Style.space(20)
                  implicitHeight: summaryText.implicitHeight + Style.space(16)
                  height: implicitHeight
                  color: Util.alpha(root.accent, 0.08)
                  borderSpec: Border.flat(Util.alpha(root.accent, 0.28), 1)
                  radius: Style.cornerRadius

                  Text {
                    id: summaryText
                    anchors.fill: parent
                    anchors.margins: Style.space(10)
                    text: "Applying the recommended options means that the MacBook will wake from suspend easier, enjoy up to 40% less battery drain depending on system load, optimize trackpad gestures (natural scrolling, 3-finger workspace swiping, adaptive acceleration, Mac tap mapping), and configure standard Mac keyboard shortcuts (Cmd+A, Cmd+Backspace, Cmd+F, Cmd+Ctrl+F, Cmd+Z, Cmd+Shift+Z, Cmd+S, Cmd+X) with automatic conflict resolution."
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.bodySmall
                    color: root.foreground
                    wrapMode: Text.WordWrap
                    lineHeight: 1.2
                  }
                }

                // Footer Buttons
                Row {
                  id: recFooterRow
                  anchors.bottom: parent.bottom
                  anchors.right: parent.right
                  anchors.margins: Style.space(20)
                  spacing: Style.space(10)
                  z: 2

                  Button {
                    text: "Cancel"
                    bordered: true
                    onClicked: {
                      root.recommendedConfirmOpen = false
                      root.dismissRecommendedPrompt()
                    }
                  }

                  Button {
                    text: "Apply recommended options"
                    iconText: "󰁨"
                    bordered: true
                    accent: root.accent
                    selected: true
                    onClicked: {
                      root.applyRecommendedOptions()
                    }
                  }
                }

                // Scrollable list of options
                Flickable {
                  id: optFlickable
                  anchors.top: recSummaryBox.bottom
                  anchors.topMargin: Style.space(12)
                  anchors.bottom: recFooterRow.top
                  anchors.bottomMargin: Style.space(12)
                  anchors.left: parent.left
                  anchors.right: parent.right
                  anchors.leftMargin: Style.space(20)
                  anchors.rightMargin: Style.space(20)
                  contentWidth: width
                  contentHeight: optContentCol.implicitHeight
                  boundsBehavior: Flickable.StopAtBounds
                  flickableDirection: Flickable.VerticalFlick
                  interactive: contentHeight > height
                  ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }
                  clip: true

                  Column {
                    id: optContentCol
                    width: parent.width
                    spacing: Style.space(14)

                    // Group 1: Suspend Behaviour
                    Column {
                      width: parent.width
                      spacing: Style.space(6)

                      Text {
                        text: "SUSPEND BEHAVIOUR"
                        font.family: root.fontFamily
                        font.pixelSize: Style.font.caption
                        font.bold: true
                        color: root.accent
                        font.letterSpacing: 0.8
                      }

                      Repeater {
                        model: {
                          if (!(root.opened && root.recommendedConfirmOpen)) return []
                          var items = [
                            {
                              title: "Sleep mode",
                              val: "Deep Sleep",
                              desc: "Enters traditional ACPI S3 deep sleep state to minimize battery drain when suspended.",
                              applied: Boolean(root.status && (root.status.memSleepModes ? (root.status.memSleepModes.indexOf("deep") === -1 || root.status.memSleep === "deep") : root.status.memSleep === "deep"))
                            },
                            {
                              title: "Lid Close Action",
                              val: "Suspend",
                              desc: "Suspends the MacBook to preserve power when closing the display lid on battery.",
                              applied: Boolean(root.status && (root.status.lidAction === "suspend" || root.status.lidAction === "suspend-then-hibernate"))
                            },
                            {
                              title: "Clam Shell Mode",
                              val: "Stay Awake",
                              desc: "Keeps the system awake when connected to an external monitor and charger with lid closed.",
                              applied: Boolean(root.status && root.status.clamshellMode === true)
                            },
                            {
                              title: "Wake On Lid Open",
                              val: "Enabled",
                              desc: "Automatically and instantly wakes the system when opening the laptop lid.",
                              applied: Boolean(root.status && root.status.wakeOnLid === true)
                            },
                            {
                              title: "Wake on AC Charger Connect",
                              val: "Disabled",
                              desc: "Prevents unwanted wakeups when plugging in the USB-C or MagSafe charger.",
                              applied: Boolean(root.status && root.status.wakeOnAc === false)
                            },
                            {
                              title: "Hibernate Delay",
                              val: "Never",
                              desc: "Prevents unexpected transitions to disk hibernation to maintain quick sleep responsiveness.",
                              applied: Boolean(root.status && (root.status.hibernateDelay === "off" || root.status.hibernateDelay === "0" || root.status.hibernateDelay === "never"))
                            }
                          ];
                          if (root.status && root.status.hasTouchBar) {
                            items.push({
                              title: "Touch Bar Blanking on Sleep",
                              val: "Enabled",
                              desc: "Ensures the OLED Touch Bar is powered off cleanly immediately upon suspend.",
                              applied: Boolean(root.status && root.status.touchbarBlank === true)
                            });
                          }
                          return items;
                        }

                        delegate: BorderSurface {
                          width: parent.width
                          implicitHeight: optRow1.implicitHeight + Style.space(12)
                          height: implicitHeight
                          color: Util.alpha(root.foreground, 0.03)
                          radius: Style.cornerRadius

                          Row {
                            id: optRow1
                            anchors.fill: parent
                            anchors.margins: Style.space(8)
                            spacing: Style.space(8)

                            Text {
                              text: modelData.applied ? "" : "•"
                              color: root.accent
                              font.bold: true
                              font.family: root.fontFamily
                            }
                            Column {
                              width: parent.width - Style.space(20)
                              spacing: 2
                              Row {
                                spacing: Style.space(8)
                                Text {
                                  text: modelData.title + ":"
                                  font.family: root.fontFamily
                                  font.pixelSize: Style.font.bodySmall
                                  font.bold: true
                                  color: root.foreground
                                }
                                Text {
                                  text: modelData.val + (modelData.applied ? " (Already applied)" : "")
                                  font.family: root.fontFamily
                                  font.pixelSize: Style.font.bodySmall
                                  font.bold: true
                                  color: root.accent
                                }
                              }
                              Text {
                                text: modelData.desc
                                font.family: root.fontFamily
                                font.pixelSize: Style.font.caption
                                color: root.dim
                                wrapMode: Text.WordWrap
                                width: parent.width
                              }
                            }
                          }
                        }
                      }
                    }

                    // Group 2: Battery Life
                    Column {
                      width: parent.width
                      spacing: Style.space(6)

                      Text {
                        text: "BATTERY LIFE"
                        font.family: root.fontFamily
                        font.pixelSize: Style.font.caption
                        font.bold: true
                        color: root.accent
                        font.letterSpacing: 0.8
                      }

                      Repeater {
                        model: {
                          if (!(root.opened && root.recommendedConfirmOpen)) return []
                          var items = [
                            {
                              title: "Wi-Fi Power Management",
                              val: "Disabled",
                              desc: "Prevents wireless sleep states that can cause Wi-Fi drops or stall system wakeups.",
                              applied: Boolean(root.status && root.status.wifiPowerSave === false)
                            },
                            {
                              title: "Ethernet Management",
                              val: "Unmanaged (All devices)",
                              desc: "Stops NetworkManager from querying inactive internal T2 network interfaces.",
                              applied: Model.areAllEthernetUnmanaged(root.status)
                            },
                            {
                              title: "Audio Controller Power Save",
                              val: "Enabled",
                              desc: "Powers down the internal audio hardware when inactive to reduce idle battery drain.",
                              applied: Boolean(root.status && root.status.audioPowerSave === true)
                            },
                            {
                              title: "USB Device Autosuspend",
                              val: "Enabled",
                              desc: "Puts unused internal USB controllers into low-power mode to preserve battery.",
                              applied: Boolean(root.status && root.status.usbAutosuspend === true)
                            },
                            {
                              title: "Keyboard Backlight Idle Auto-Dim",
                              val: "1 min",
                              desc: "Dims the keyboard illumination after 1 minute of inactivity to save energy.",
                              applied: Boolean(root.status && root.status.kbdTimeout === "1m")
                            }
                          ]
                          if (root.status && root.status.isT2) {
                            items.push({
                              title: "PCIe ports compatibility",
                              val: "Enabled",
                              desc: "Enables low-power PCIe bus states to eliminate battery drain (updates bootloader).",
                              applied: Boolean(root.status && root.status.pciePortsCompat === true)
                            })
                          }
                          return items
                        }

                        delegate: BorderSurface {
                          width: parent.width
                          implicitHeight: optRow2.implicitHeight + Style.space(12)
                          height: implicitHeight
                          color: Util.alpha(root.foreground, 0.03)
                          radius: Style.cornerRadius

                          Row {
                            id: optRow2
                            anchors.fill: parent
                            anchors.margins: Style.space(8)
                            spacing: Style.space(8)

                            Text {
                              text: modelData.applied ? "" : "•"
                              color: root.accent
                              font.bold: true
                              font.family: root.fontFamily
                            }
                            Column {
                              width: parent.width - Style.space(20)
                              spacing: 2
                              Row {
                                spacing: Style.space(8)
                                Text {
                                  text: modelData.title + ":"
                                  font.family: root.fontFamily
                                  font.pixelSize: Style.font.bodySmall
                                  font.bold: true
                                  color: root.foreground
                                }
                                Text {
                                  text: modelData.val + (modelData.applied ? " (Already applied)" : "")
                                  font.family: root.fontFamily
                                  font.pixelSize: Style.font.bodySmall
                                  font.bold: true
                                  color: root.accent
                                }
                              }
                              Text {
                                text: modelData.desc
                                font.family: root.fontFamily
                                font.pixelSize: Style.font.caption
                                color: root.dim
                                wrapMode: Text.WordWrap
                                width: parent.width
                              }
                            }
                          }
                        }
                      }
                    }

                    // Group 3: Mac Keybindings
                    Column {
                      width: parent.width
                      spacing: Style.space(6)

                      Text {
                        text: "KEYBINDINGS"
                        font.family: root.fontFamily
                        font.pixelSize: Style.font.caption
                        font.bold: true
                        color: root.accent
                        font.letterSpacing: 0.8
                      }

                      Repeater {
                        model: (root.opened && root.recommendedConfirmOpen) ? [
                          {
                            title: "Select All",
                            val: "CMD + A",
                            desc: "Selects all content or text using standard macOS Cmd + A chord.",
                            applied: Boolean(root.status && Model.normalizeChord(root.status.keybindingSelectAll) === Model.normalizeChord("SUPER + A"))
                          },
                          {
                            title: "Delete Forward",
                            val: "CMD + BACKSPACE",
                            desc: "Maps Command + Backspace to forward delete, relocating any conflicting system shortcut.",
                            applied: Boolean(root.status && Model.normalizeChord(root.status.keybindingDelete) === Model.normalizeChord("SUPER + BACKSPACE"))
                          },
                          {
                            title: "Find in Document",
                            val: "CMD + F",
                            desc: "Standard Mac shortcut for searching text in editors and browsers.",
                            applied: Boolean(root.status && Model.normalizeChord(root.status.keybindingFind) === Model.normalizeChord("SUPER + F"))
                          },
                          {
                            title: "Undo",
                            val: "CMD + Z",
                            desc: "Standard Mac shortcut for undoing actions in applications.",
                            applied: Boolean(root.status && Model.normalizeChord(root.status.keybindingUndo) === Model.normalizeChord("SUPER + Z"))
                          },
                          {
                            title: "Redo",
                            val: "CMD + SHIFT + Z",
                            desc: "Standard Mac shortcut for redoing actions in applications.",
                            applied: Boolean(root.status && Model.normalizeChord(root.status.keybindingRedo) === Model.normalizeChord("SUPER + SHIFT + Z"))
                          },
                          {
                            title: "Save",
                            val: "CMD + S",
                            desc: "Standard Mac shortcut for saving documents and files.",
                            applied: Boolean(root.status && Model.normalizeChord(root.status.keybindingSave) === Model.normalizeChord("SUPER + S"))
                          },
                          {
                            title: "Cut",
                            val: "CMD + X",
                            desc: "Standard Mac shortcut for cutting selected text or items to the clipboard.",
                            applied: Boolean(root.status && Model.normalizeChord(root.status.keybindingCut) === Model.normalizeChord("SUPER + X"))
                          },
                          {
                            title: "Reload",
                            val: "CMD + R",
                            desc: "Standard Mac shortcut for reloading the active page or document.",
                            applied: Boolean(root.status && Model.normalizeChord(root.status.keybindingReload) === Model.normalizeChord("SUPER + R"))
                          },
                          {
                            title: "Select Address",
                            val: "CMD + L",
                            desc: "Standard Mac shortcut for focusing and selecting the browser address bar.",
                            applied: Boolean(root.status && Model.normalizeChord(root.status.keybindingSelectAddress) === Model.normalizeChord("SUPER + L"))
                          },
                          {
                            title: "System Conflict Resolution",
                            val: "Auto-migrated",
                            desc: "Safely relocates any overlapping system shortcuts (such as Super + Backspace) to prevent conflicts.",
                            applied: Boolean(root.status && Model.areAllMacShortcutsApplied(root.status))
                          }
                        ]
                        : []

                        delegate: BorderSurface {
                          width: parent.width
                          implicitHeight: optRow3.implicitHeight + Style.space(12)
                          height: implicitHeight
                          color: Util.alpha(root.foreground, 0.03)
                          radius: Style.cornerRadius

                          Row {
                            id: optRow3
                            anchors.fill: parent
                            anchors.margins: Style.space(8)
                            spacing: Style.space(8)

                            Text {
                              text: modelData.applied ? "" : "•"
                              color: root.accent
                              font.bold: true
                              font.family: root.fontFamily
                            }
                            Column {
                              width: parent.width - Style.space(20)
                              spacing: 2
                              Row {
                                spacing: Style.space(8)
                                Text {
                                  text: modelData.title + ":"
                                  font.family: root.fontFamily
                                  font.pixelSize: Style.font.bodySmall
                                  font.bold: true
                                  color: root.foreground
                                }
                                Text {
                                  text: modelData.val + (modelData.applied ? " (Already applied)" : "")
                                  font.family: root.fontFamily
                                  font.pixelSize: Style.font.bodySmall
                                  font.bold: true
                                  color: root.accent
                                }
                              }
                              Text {
                                text: modelData.desc
                                font.family: root.fontFamily
                                font.pixelSize: Style.font.caption
                                color: root.dim
                                wrapMode: Text.WordWrap
                                width: parent.width
                              }
                            }
                          }
                        }
                      }
                    }

                    // Group 4: Trackpad
                    Column {
                      width: parent.width
                      spacing: Style.space(6)

                      Text {
                        text: "TRACKPAD"
                        font.family: root.fontFamily
                        font.pixelSize: Style.font.caption
                        font.bold: true
                        color: root.accent
                        font.letterSpacing: 0.8
                      }

                      Repeater {
                        model: (root.opened && root.recommendedConfirmOpen) ? [
                          {
                            title: "Natural Scrolling",
                            val: "Enabled",
                            desc: "Invert scroll direction so page content tracks finger movement, matching native macOS behavior.",
                            applied: Boolean(root.status && root.status.trackpad && root.status.trackpad.naturalScroll)
                          },
                          {
                            title: "3-Finger Workspace Swiping",
                            val: "Enabled",
                            desc: "Swipe horizontally across the trackpad with three fingers to switch workspaces seamlessly.",
                            applied: Boolean(root.status && root.status.trackpad && root.status.trackpad.swipeWorkspaces)
                          },
                          {
                            title: "Tap to Click",
                            val: "Enabled",
                            desc: "Tap surface with 1 finger for primary click and 2 fingers for secondary click without physical depression.",
                            applied: Boolean(root.status && root.status.trackpad && root.status.trackpad.tapToClick)
                          },
                          {
                            title: "Secondary Click (Clickfinger)",
                            val: "Two-Finger Click",
                            desc: "Clicking anywhere with two fingers emits a secondary (right) click.",
                            applied: Boolean(root.status && root.status.trackpad && root.status.trackpad.clickfingerBehavior)
                          },
                          {
                            title: "Two-Finger Scroll Speed",
                            val: "1.00x multiplier",
                            desc: "Smooth two-finger scrolling multiplier calibrated for Apple Force Touch trackpads.",
                            applied: Boolean(root.status && root.status.trackpad && Math.abs(Number(root.status.trackpad.scrollFactor) - 1.0) < 0.01)
                          },
                          {
                            title: "Acceleration Profile",
                            val: "Adaptive",
                            desc: "Dynamic macOS-style cursor acceleration curve based on finger velocity.",
                            applied: Boolean(root.status && root.status.trackpad && root.status.trackpad.accelProfile === "adaptive")
                          },
                          {
                            title: "Pointer Speed (Sensitivity)",
                            val: "Default (50%)",
                            desc: "Balanced cursor tracking speed calibrated for Retina displays.",
                            applied: Boolean(root.status && root.status.trackpad && Math.abs(Number(root.status.trackpad.sensitivity) - 0.0) < 0.01)
                          },
                          {
                            title: "Disable While Typing",
                            val: "Enabled",
                            desc: "Prevents accidental cursor drift or accidental clicks while typing on the keyboard.",
                            applied: Boolean(root.status && root.status.trackpad && root.status.trackpad.disableWhileTyping)
                          },
                          {
                            title: "Tap Button Order",
                            val: "LRM (Mac Default)",
                            desc: "Maps multi-finger tap clicks in Apple order (1-finger Left, 2-finger Right, 3-finger Middle).",
                            applied: Boolean(root.status && root.status.trackpad && root.status.trackpad.tapButtonMap === "lrm")
                          },
                          {
                            title: "Tap and Drag",
                            val: "Enabled",
                            desc: "Double-tap and slide with one finger to drag windows or select text.",
                            applied: Boolean(root.status && root.status.trackpad && root.status.trackpad.tapAndDrag)
                          },
                          {
                            title: "Three-Finger Drag",
                            val: "Disabled",
                            desc: "Disabled to allow native 3-finger horizontal workspace swiping without gesture collisions.",
                            applied: Boolean(root.status && root.status.trackpad && root.status.trackpad.drag3fg === 0)
                          }
                        ]
                        : []

                        delegate: BorderSurface {
                          width: parent.width
                          implicitHeight: optRow4.implicitHeight + Style.space(12)
                          height: implicitHeight
                          color: Util.alpha(root.foreground, 0.03)
                          radius: Style.cornerRadius

                          Row {
                            id: optRow4
                            anchors.fill: parent
                            anchors.margins: Style.space(8)
                            spacing: Style.space(8)

                            Text {
                              text: modelData.applied ? "" : "•"
                              color: root.accent
                              font.bold: true
                              font.family: root.fontFamily
                            }
                            Column {
                              width: parent.width - Style.space(20)
                              spacing: 2
                              Row {
                                spacing: Style.space(8)
                                Text {
                                  text: modelData.title + ":"
                                  font.family: root.fontFamily
                                  font.pixelSize: Style.font.bodySmall
                                  font.bold: true
                                  color: root.foreground
                                }
                                Text {
                                  text: modelData.val + (modelData.applied ? " (Already applied)" : "")
                                  font.family: root.fontFamily
                                  font.pixelSize: Style.font.bodySmall
                                  font.bold: true
                                  color: root.accent
                                }
                              }
                              Text {
                                text: modelData.desc
                                font.family: root.fontFamily
                                font.pixelSize: Style.font.caption
                                color: root.dim
                                wrapMode: Text.WordWrap
                                width: parent.width
                              }
                            }
                        }
                      }
                    }
                  }
                }
              }
            }
          }
        }

        // Reboot confirmation dialog after limine-update
        Rectangle {
            id: rebootDialogOverlay
            visible: root.rebootConfirmOpen && !root.limineUpdating && !limineProc.running
            anchors.fill: parent
            radius: Style.cornerRadius
            color: Qt.rgba(0, 0, 0, 0.75)
            z: 9998

            // Absorb background clicks
            MouseArea {
              anchors.fill: parent
              onClicked: {}
            }

            BorderSurface {
              anchors.centerIn: parent
              width: Math.min(parent.width - Style.space(48), Style.space(500))
              height: rebootCol.implicitHeight + Style.space(48)
              color: Commons.Color.popups.background
              borderSpec: Border.flat(Commons.Color.accent, Style.normalBorderWidth)
              radius: Style.cornerRadius

              Column {
                id: rebootCol
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.top: parent.top
                anchors.margins: Style.space(20)
                spacing: Style.space(16)

                Row {
                  spacing: Style.space(12)
                  Text {
                    text: "󰜉"
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.title * 1.5
                    color: root.accent
                    anchors.verticalCenter: parent.verticalCenter
                  }
                  Column {
                    spacing: 2
                    Text {
                      text: "Restart Required"
                      font.family: root.fontFamily
                      font.pixelSize: Style.font.title
                      font.bold: true
                      color: root.foreground
                    }
                    Text {
                      text: "System changes saved successfully"
                      font.family: root.fontFamily
                      font.pixelSize: Style.font.caption
                      color: root.dim
                    }
                  }
                }

                Text {
                  text: "Your hardware and power settings have been updated.\n\nTo apply these changes, your computer needs to be restarted. Would you like to restart now?"
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.body
                  color: root.foreground
                  wrapMode: Text.WordWrap
                  width: parent.width
                }

                Row {
                  anchors.right: parent.right
                  spacing: Style.space(10)

                  Button {
                    text: "Later"
                    bordered: true
                    onClicked: root.rebootConfirmOpen = false
                  }

                  Button {
                    text: "Restart Now"
                    iconText: "󰜉"
                    bordered: true
                    accent: root.accent
                    selected: true
                    enabled: !root.limineUpdating && !limineProc.running
                    onClicked: {
                      if (root.limineUpdating || limineProc.running) return
                      root.rebootConfirmOpen = false
                      rebootProc.running = true
                    }
                  }
                }
              }
            }
          }

          // Speaker calibration volume confirmation dialog
          Rectangle {
            id: speakerCalDialogOverlay
            visible: root.speakerCalConfirmOpen
            anchors.fill: parent
            radius: Style.cornerRadius
            color: Qt.rgba(0, 0, 0, 0.75)
            z: 9998

            // Absorb background clicks
            MouseArea {
              anchors.fill: parent
              onClicked: {}
            }

            BorderSurface {
              anchors.centerIn: parent
              width: Math.min(parent.width - Style.space(48), Style.space(520))
              height: speakerCalCol.implicitHeight + Style.space(48)
              color: Commons.Color.popups.background
              borderSpec: Border.flat(root.accent, Style.normalBorderWidth)
              radius: Style.cornerRadius

              Column {
                id: speakerCalCol
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.top: parent.top
                anchors.margins: Style.space(20)
                spacing: Style.space(16)

                Row {
                  spacing: Style.space(12)
                  Text {
                    text: "󰓃"
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.title * 1.5
                    color: root.accent
                    anchors.verticalCenter: parent.verticalCenter
                  }
                  Column {
                    spacing: 2
                    Text {
                      text: "Speaker Calibration"
                      font.family: root.fontFamily
                      font.pixelSize: Style.font.title
                      font.bold: true
                      color: root.foreground
                    }
                    Text {
                      text: "Volume setup for acoustic measurement"
                      font.family: root.fontFamily
                      font.pixelSize: Style.font.caption
                      color: root.dim
                    }
                  }
                }

                Text {
                  text: "To ensure an accurate and proper calibration, setting your speaker volume to 50% is recommended before starting measurement.\n\nWould you like to set the volume to 50% now?"
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.body
                  color: root.foreground
                  wrapMode: Text.WordWrap
                  width: parent.width
                }

                Row {
                  anchors.right: parent.right
                  spacing: Style.space(10)

                  Button {
                    text: "Cancel"
                    bordered: true
                    onClicked: root.speakerCalConfirmOpen = false
                  }

                  Button {
                    text: "No, Keep Current"
                    bordered: true
                    tooltipText: "Open calibration panel without changing current volume"
                    onClicked: root.launchSpeakerCalibrator(false)
                  }

                  Button {
                    text: "Yes, Set to 50%"
                    iconText: "󰕾"
                    bordered: true
                    accent: root.accent
                    selected: true
                    tooltipText: "Set speaker volume to 50% and open calibration panel"
                    onClicked: root.launchSpeakerCalibrator(true)
                  }
                }
              }
            }
          }

          // Intra-plugin keybinding conflict resolution dialog
          Rectangle {
            id: pluginConflictDialogOverlay
            visible: root.conflictDialogOpen && !root.keyRecorderOpen
            anchors.fill: parent
            radius: Style.cornerRadius
            color: Qt.rgba(0, 0, 0, 0.78)
            z: 9998

            // Absorb background clicks
            MouseArea {
              anchors.fill: parent
              onClicked: {}
            }

            Item {
              id: conflictDialogCatcher
              anchors.fill: parent
              focus: root.conflictDialogOpen && !root.keyRecorderOpen

              Keys.onPressed: function(event) {
                if (!root.conflictDialogOpen) return
                if (event.key === Qt.Key_Escape) {
                  root.cancelConflictDialog()
                  event.accepted = true
                  return
                }
                if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
                  root.resolveConflictWithRecommended()
                  event.accepted = true
                  return
                }
              }
            }

            BorderSurface {
              anchors.centerIn: parent
              width: Math.min(parent.width - Style.space(32), Style.space(540))
              height: conflictDialogCol.implicitHeight + Style.space(48)
              color: Commons.Color.popups.background
              borderSpec: Border.flat(root.accent, Style.normalBorderWidth)
              radius: Style.cornerRadius

              Column {
                id: conflictDialogCol
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.top: parent.top
                anchors.margins: Style.space(24)
                spacing: Style.space(16)

                // Dialog Header
                Row {
                  width: parent.width
                  spacing: Style.space(12)

                  Text {
                    text: "󰀪"
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.title * 1.5
                    color: root.accent
                    anchors.verticalCenter: parent.verticalCenter
                  }

                  Column {
                    spacing: 2
                    width: parent.width - Style.space(48)

                    Text {
                      text: "Shortcut Conflict Detected"
                      font.family: root.fontFamily
                      font.pixelSize: Style.font.title
                      font.bold: true
                      color: root.foreground
                    }

                    Text {
                      text: Model.formatChordForDisplay(root.conflictTargetChord) + " is already assigned to " + root.conflictDisplacedTaskName
                      font.family: root.fontFamily
                      font.pixelSize: Style.font.caption
                      color: root.dim
                    }
                  }
                }

                // Explanation / Information Box
                BorderSurface {
                  width: parent.width
                  height: conflictInfoCol.implicitHeight + Style.space(24)
                  color: Util.alpha(root.accent, 0.08)
                  borderSpec: Border.flat(Util.alpha(root.accent, 0.3), 1)
                  radius: Style.cornerRadius

                  Column {
                    id: conflictInfoCol
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.top: parent.top
                    anchors.margins: Style.space(14)
                    spacing: Style.space(8)

                    Text {
                      width: parent.width
                      wrapMode: Text.WordWrap
                      color: root.foreground
                      font.family: root.fontFamily
                      font.pixelSize: Style.font.bodySmall
                      text: "<b>" + root.conflictTargetTaskName + "</b> was set to <b>" + Model.formatChordForDisplay(root.conflictTargetChord) + "</b>.<br><br>" +
                            "This conflicts with " + (root.conflictIsSystem ? "the system shortcut <b>" : "<b>") + root.conflictDisplacedTaskName + "</b>, which is currently assigned to <b>" + Model.formatChordForDisplay(root.conflictDisplacedChord) + "</b>.<br><br>" +
                            "Assign <b>" + root.conflictDisplacedTaskName + "</b> to a different shortcut to resolve this conflict:"
                    }
                  }
                }

                // Action Buttons
                Row {
                  anchors.right: parent.right
                  spacing: Style.space(10)

                  Button {
                    text: "Cancel"
                    bordered: true
                    fontSize: Style.font.caption
                    iconSize: Style.font.bodySmall
                    height: Style.space(32)
                    onClicked: {
                      root.cancelConflictDialog()
                    }
                  }

                  Button {
                    iconText: "󰌌"
                    text: "Custom Shortcut…"
                    tooltipText: "Record a custom key combination for " + root.conflictDisplacedTaskName
                    bordered: true
                    fontSize: Style.font.caption
                    iconSize: Style.font.bodySmall
                    height: Style.space(32)
                    accent: root.accent
                    onClicked: {
                      root.resolveConflictWithCustom()
                    }
                  }

                  Button {
                    iconText: ""
                    text: "Set " + root.conflictDisplacedTaskName + " to " + Model.formatChordForDisplay(root.conflictRecommendedChord)
                    tooltipText: "Assign " + root.conflictDisplacedTaskName + " to " + Model.formatChordForDisplay(root.conflictRecommendedChord)
                    bordered: true
                    selected: true
                    fontSize: Style.font.caption
                    iconSize: Style.font.bodySmall
                    height: Style.space(32)
                    accent: root.accent
                    onClicked: {
                      root.resolveConflictWithRecommended()
                    }
                  }
                }
              }
            }
          }

          // Key combination recorder and conflict confirmation dialog
          Rectangle {
            id: keyRecorderDialogOverlay
            visible: root.keyRecorderOpen
            anchors.fill: parent
            radius: Style.cornerRadius
            color: Qt.rgba(0, 0, 0, 0.78)
            z: 9999

            // Absorb background clicks
            MouseArea {
              anchors.fill: parent
              onClicked: {}
            }

            // Keyboard event catcher for recording keys
            Item {
              id: keyRecorderCatcher
              anchors.fill: parent
              focus: root.keyRecorderOpen

              Keys.onPressed: function(event) {
                if (!root.keyRecorderOpen) return

                // If currently showing conflict dialog: Enter applies recommended, Escape resets back to recording
                if (root.keyRecorderConflict) {
                  if (event.key === Qt.Key_Escape) {
                    root.keyRecorderConflict = false
                    root.keyRecorderRecordedChord = ""
                    root.keyRecorderDisplayChord = ""
                    root.keyRecorderComplete = false
                    event.accepted = true
                    return
                  }
                  if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
                    root.applyKeyRecorderRecommended()
                    event.accepted = true
                    return
                  }
                  event.accepted = true
                  return
                }

                // Plain Escape cancels/closes the dialog
                if (event.key === Qt.Key_Escape && (!event.modifiers || event.modifiers === 0)) {
                  root.keyRecorderOpen = false
                  event.accepted = true
                  return
                }

                // Enter confirms if complete
                if ((event.key === Qt.Key_Return || event.key === Qt.Key_Enter) && (!event.modifiers || event.modifiers === 0)) {
                  if (root.keyRecorderComplete) {
                    root.confirmKeyRecording()
                    event.accepted = true
                    return
                  }
                }

                // Convert key event to chord
                var res = Model.keyEventToChord(event)
                if (res) {
                  root.keyRecorderDisplayChord = res.displayChord
                  if (res.complete) {
                    root.keyRecorderRecordedChord = res.chord
                    root.keyRecorderComplete = true
                  } else {
                    root.keyRecorderComplete = false
                  }
                }
                event.accepted = true
              }

              Keys.onReleased: function(event) {
                if (!root.keyRecorderOpen || root.keyRecorderConflict) return
                if (!root.keyRecorderComplete) {
                  if (!event.modifiers || event.modifiers === 0) {
                    root.keyRecorderDisplayChord = ""
                  }
                }
                event.accepted = true
              }
            }

            BorderSurface {
              anchors.centerIn: parent
              width: Math.min(parent.width - Style.space(32), Style.space(560))
              height: keyRecorderCol.implicitHeight + Style.space(48)
              color: Commons.Color.popups.background
              borderSpec: Border.flat(root.keyRecorderConflict ? (root.warning) : root.accent, Style.normalBorderWidth)
              radius: Style.cornerRadius

              Column {
                id: keyRecorderCol
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.top: parent.top
                anchors.margins: Style.space(24)
                spacing: Style.space(16)

                // Dialog Header
                Row {
                  width: parent.width
                  spacing: Style.space(12)

                  Text {
                    text: root.keyRecorderConflict ? "󰀪" : "󰌌"
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.title * 1.5
                    color: root.keyRecorderConflict ? (root.warning) : root.accent
                    anchors.verticalCenter: parent.verticalCenter
                  }

                  Column {
                    spacing: 2
                    width: parent.width - Style.space(48)

                    Text {
                      text: root.keyRecorderConflict ? "Shortcut Already in Use" : ("Record Shortcut: " + root.keyRecorderTaskName)
                      font.family: root.fontFamily
                      font.pixelSize: Style.font.title
                      font.bold: true
                      color: root.foreground
                    }

                    Text {
                      text: root.keyRecorderConflict ? "Conflict detected with an existing keybinding" : "Press the desired key combination on your keyboard"
                      font.family: root.fontFamily
                      font.pixelSize: Style.font.caption
                      color: root.dim
                    }
                  }
                }

                // If Conflict State:
                Column {
                  visible: root.keyRecorderConflict
                  width: parent.width
                  spacing: Style.space(14)

                  BorderSurface {
                    width: parent.width
                    height: conflictWarningCol.implicitHeight + Style.space(24)
                    color: Util.alpha(root.warning, 0.08)
                    borderSpec: Border.flat(Util.alpha(root.warning, 0.35), 1)
                    radius: Style.cornerRadius

                    Column {
                      id: conflictWarningCol
                      anchors.left: parent.left
                      anchors.right: parent.right
                      anchors.top: parent.top
                      anchors.margins: Style.space(14)
                      spacing: Style.space(8)

                      Row {
                        spacing: Style.space(8)
                        Text {
                          text: "Key Combination:"
                          color: root.dim
                          font.family: root.fontFamily
                          font.pixelSize: Style.font.caption
                        }
                        Text {
                          text: Model.formatChordForDisplay(root.keyRecorderRecordedChord)
                          color: root.accent
                          font.family: root.fontFamily
                          font.pixelSize: Style.font.bodySmall
                          font.bold: true
                        }
                      }

                      Row {
                        spacing: Style.space(8)
                        Text {
                          text: "Currently Assigned To:"
                          color: root.dim
                          font.family: root.fontFamily
                          font.pixelSize: Style.font.caption
                        }
                        Text {
                          text: Model.getTaskFriendlyName(root.keyRecorderConflictAction)
                          color: root.foreground
                          font.family: root.fontFamily
                          font.pixelSize: Style.font.bodySmall
                          font.bold: true
                        }
                      }

                      Text {
                        width: parent.width
                        text: "This key combination is already in use. You can choose a different shortcut, or apply the recommended alternative."
                        color: root.foreground
                        font.family: root.fontFamily
                        font.pixelSize: Style.font.bodySmall
                        wrapMode: Text.WordWrap
                      }
                    }
                  }

                  // Action Buttons for Conflict Resolution
                  Row {
                    anchors.right: parent.right
                    spacing: Style.space(10)

                    Button {
                      text: "Cancel"
                      bordered: true
                      fontSize: Style.font.caption
                      iconSize: Style.font.bodySmall
                      height: Style.space(32)
                      onClicked: {
                        root.keyRecorderConflict = false
                        root.keyRecorderOpen = false
                      }
                    }

                    Button {
                      iconText: "󰌌"
                      text: "Choose Different"
                      tooltipText: "Record a different key combination"
                      bordered: true
                      fontSize: Style.font.caption
                      iconSize: Style.font.bodySmall
                      height: Style.space(32)
                      onClicked: {
                        root.keyRecorderConflict = false
                        root.keyRecorderRecordedChord = ""
                        root.keyRecorderDisplayChord = ""
                        root.keyRecorderComplete = false
                        keyRecorderCatcher.forceActiveFocus()
                      }
                    }

                    Button {
                      iconText: ""
                      text: "Use Recommended: " + Model.formatChordForDisplay(root.keyRecorderRecommendedChord)
                      tooltipText: "Apply the recommended key combination " + Model.formatChordForDisplay(root.keyRecorderRecommendedChord)
                      bordered: true
                      selected: true
                      accent: root.accent
                      fontSize: Style.font.caption
                      iconSize: Style.font.bodySmall
                      height: Style.space(32)
                      onClicked: {
                        root.applyKeyRecorderRecommended()
                      }
                    }
                  }
                }

                // If Normal Recording State:
                Column {
                  visible: !root.keyRecorderConflict
                  width: parent.width
                  spacing: Style.space(16)

                  // Visual Chord Recording Box
                  BorderSurface {
                    width: parent.width
                    height: Style.space(90)
                    color: Util.alpha(root.foreground, 0.04)
                    borderSpec: Border.flat(root.keyRecorderComplete ? root.accent : Util.alpha(root.foreground, 0.15), root.keyRecorderComplete ? 2 : 1)
                    radius: Style.cornerRadius

                    Column {
                      anchors.centerIn: parent
                      spacing: Style.space(6)

                      Text {
                        anchors.horizontalCenter: parent.horizontalCenter
                        text: {
                          if (root.keyRecorderDisplayChord) return root.keyRecorderDisplayChord
                          return "Press key combination…"
                        }
                        color: root.keyRecorderComplete ? root.accent : (root.keyRecorderDisplayChord ? root.foreground : root.dim)
                        font.family: root.fontFamily
                        font.pixelSize: Style.font.title * 1.2
                        font.bold: true
                      }

                      Text {
                        anchors.horizontalCenter: parent.horizontalCenter
                        text: {
                          if (root.keyRecorderComplete) return "Ready! Click Confirm or press Enter"
                          if (root.keyRecorderDisplayChord) return "Release modifiers or press final key…"
                          return "e.g. hold Cmd / Ctrl / Alt and press a key"
                        }
                        color: root.dim
                        font.family: root.fontFamily
                        font.pixelSize: Style.font.caption
                      }
                    }
                  }

                  // Dialog Action Buttons
                  Row {
                    width: parent.width
                    spacing: Style.space(12)
                    readonly property real btnW: (width - spacing * 2) / 3

                    Button {
                      width: parent.btnW
                      text: "Cancel"
                      bordered: true
                      onClicked: {
                        root.keyRecorderOpen = false
                      }
                    }

                    Button {
                      width: parent.btnW
                      text: "Clear"
                      bordered: true
                      enabled: Boolean(root.keyRecorderDisplayChord || root.keyRecorderRecordedChord)
                      onClicked: {
                        root.keyRecorderRecordedChord = ""
                        root.keyRecorderDisplayChord = ""
                        root.keyRecorderComplete = false
                        keyRecorderCatcher.forceActiveFocus()
                      }
                    }

                    Button {
                      width: parent.btnW
                      text: "Confirm"
                      bordered: true
                      accent: root.accent
                      enabled: root.keyRecorderComplete
                      onClicked: {
                        root.confirmKeyRecording()
                      }
                    }
                  }
                }
              }
            }
          }
        }
      }
    }
  }
}
}
