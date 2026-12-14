pragma Singleton

import QtQuick
import Quickshell
import Quickshell.Io
import "../Helpers/BubbleLogic.js" as BubbleLogic
import "../Helpers/QtObj2JS.js" as QtObj2JS
import "../Helpers/SettingsObject.js" as SettingsObject
import "../Helpers/SettingsPaths.js" as SettingsPaths
import "../Helpers/UiStyleSettings.js" as UiStyleSettings
import qs.Commons
import qs.Commons.Migrations
import qs.Modules.OSD
import qs.Services.Frostalia
import qs.Services.UI

Singleton {
  id: root

  property bool isLoaded: false
  property bool directoriesCreated: false
  // True once the host name is known and the settings file is in place
  property bool settingsPathReady: false
  property bool shouldOpenSetupWizard: false
  property bool isFreshInstall: false

  /*
  Shell directories.
  - Default config directory: ~/.config/frostalia
  - Default cache directory: ~/.cache/frostalia
  - Settings: ~/.config/frostalia/settings/<hostname>.toml (FROSTALIA_SETTINGS_FILE overrides)
  - Appearance: ~/.config/frostalia/settings/UI/<style>.toml
  */
  readonly property alias data: adapter  // Used to access via Settings.data.xxx.yyy
  readonly property int settingsVersion: 77
  property bool isDebug: Quickshell.env("FROSTALIA_DEBUG") === "1"
  readonly property string shellName: "frostalia"
  readonly property string configDir: ensureTrailingSlash(Quickshell.env("FROSTALIA_CONFIG_DIR") || (Quickshell.env("XDG_CONFIG_HOME") || Quickshell.env("HOME") + "/.config") + "/" + shellName + "/")
  readonly property string cacheDir: ensureTrailingSlash(Quickshell.env("FROSTALIA_CACHE_DIR") || (Quickshell.env("XDG_CACHE_HOME") || Quickshell.env("HOME") + "/.cache") + "/" + shellName + "/")

  readonly property string settingsEnvOverride: Quickshell.env("FROSTALIA_SETTINGS_FILE") || ""
  readonly property string settingsDir: SettingsPaths.settingsDir(configDir)
  property string hostName: ""
  readonly property string settingsFile: SettingsPaths.resolveSettingsFile(settingsEnvOverride, configDir, hostName)
  readonly property string settingsError: settingsStore.error
  readonly property bool uiStyleSwitching: settingsStore.switchingStyle
  readonly property string defaultAvatar: Quickshell.env("HOME") + "/.face"
  readonly property string defaultVideosDirectory: Quickshell.env("HOME") + "/Videos"

  signal settingsLoaded
  signal settingsSaved
  signal settingsReloaded
  signal settingsExported(string path)
  signal settingsExportFailed(string message)

  readonly property bool exportingSettings: settingsExportProcess.running

  function exportSettings(path) {
    if (exportingSettings)
      return;
    if (!path) {
      settingsExportFailed(I18n.tr("panels.general.export-invalid-path"));
      return;
    }
    settingsExportProcess.destination = path;
    settingsExportProcess.snapshot = QtObj2JS.qtObjectToPlainObject(root.data);
    settingsExportProcess.command = [settingsStore.helper, "export", path];
    settingsExportProcess.running = true;
  }

  Process {
    id: settingsExportProcess
    property string destination: ""
    property var snapshot: null
    stdinEnabled: true
    onStarted: write(JSON.stringify({
                                      settings: snapshot
                                    }) + "\n")
    stdout: StdioCollector {}
    stderr: StdioCollector {
      id: settingsExportErrors
    }
    onExited: function (exitCode) {
      if (exitCode === 0)
        root.settingsExported(destination);
      else
        root.settingsExportFailed(settingsExportErrors.text.trim());
      snapshot = null;
    }
  }

  // -----------------------------------------------------
  // -----------------------------------------------------
  // Ensure directories exist before FileView tries to read files
  Component.onCompleted: {
    // ensure settings dir exists
    Quickshell.execDetached(["mkdir", "-p", configDir]);
    Quickshell.execDetached(["mkdir", "-p", cacheDir]);

    // Mark directories as created and trigger file loading
    directoriesCreated = true;

    // Resolve the host name, then prepare the per-host settings file (settingsPathReady)
    hostNameProcess.running = true;

    // This should only be activated once when the settings structure has changed
    // Then it should be commented out again, regular users don't need to generate
    // default settings on every start
    if (isDebug) {
      generateWidgetDefaultSettings();
    }

    // Patch-in the local default, resolved to user's home
    adapter.general.avatarImage = defaultAvatar;
  }

  // Don't write settings to disk immediately
  // This avoid excessive IO when a variable changes rapidly (ex: sliders)
  Timer {
    id: saveTimer
    running: false
    interval: 500
    onTriggered: {
      root.saveImmediate();
    }
  }

  // Settings are per host: read the kernel host name
  Process {
    id: hostNameProcess
    command: ["sh", "-c", "cat /proc/sys/kernel/hostname 2>/dev/null || uname -n"]
    stdout: StdioCollector {
      onStreamFinished: {
        root.hostName = SettingsPaths.sanitizeHostName(text);
        root.settingsPathReady = true;
        Logger.i("Settings", "Host:", root.hostName, "- using settings file:", root.settingsFile);
      }
    }
  }

  TomlSettingsStore {
    id: settingsStore
    adapter: root.data
    // Every style folder's defaults, once the registry has listed them
    uiProfiles: UiStyleRegistry.ready ? UiStyleSettings.configuration(root.settingsDir + "UI", UiStyleRegistry.definitions) : null
    configFile: root.settingsFile
    active: root.settingsPathReady && UiStyleRegistry.ready
    seedFiles: root.settingsEnvOverride ? [] : SettingsPaths.seedFiles(root.configDir)
    onChanged: saveTimer.start()
    onSaved: root.settingsSaved()
    onFailed: message => Logger.e("Settings", message)
    onLoaded: function (rawSettings, fresh) {
      if (!root.isLoaded) {
        root.isFreshInstall = fresh;
        root.shouldOpenSetupWizard = fresh;
        runVersionedMigrations(rawSettings);
        adapter.settingsVersion = settingsVersion;
        root.isLoaded = true;
        root.settingsLoaded();
        upgradeSettings();
        // Persist migrations and host-specific defaults after a successful load.
        saveTimer.start();
      } else {
        root.settingsReloaded();
      }
    }
  }

  JsonAdapter {
    id: adapter

    property int settingsVersion: 0

    // Independent overlays; configurations are saved per monitor.
    property JsonObject bubbles: JsonObject {
      property bool enabled: false
      property list<var> configurations: []
      property JsonObject defaults: JsonObject {
        property string position: "top"
        property string alignment: "end"
        property string style: "floating"
        property int margin: 8
        property int offset: 0
        property int height: 34
        property int padding: 4
        property int spacing: 8
        property int radius: 16
        property string backgroundColorKey: "none"
        property bool oledMode: false
        property real opacity: 0.93
        property bool autoCycle: true
        property int cycleInterval: 5
        property string transition: "up"
        property int transitionDuration: 220
        property bool hideOnFullscreen: true
        property bool reserveSpace: false
      }
    }

    // bar
    property JsonObject bar: JsonObject {
      property string barType: "simple" // "simple", "floating", "framed", "notch"
      property string position: "top" // "top", "bottom", "left", or "right"
      property list<string> monitors: [] // holds bar visibility per monitor
      property string density: "default" // "compact", "default", "comfortable"
      property bool showOutline: false
      property bool showCapsule: true
      property real capsuleOpacity: 1.0
      property string capsuleColorKey: "none"
      property int widgetSpacing: 6
      property int contentPadding: 2
      property real fontScale: 1.0
      property bool enableExclusionZoneInset: true

      // Bar background opacity settings
      property real backgroundOpacity: 0.93
      property bool useSeparateOpacity: false

      // Floating bar settings
      property int marginVertical: 4
      property int marginHorizontal: 4

      // Framed bar settings
      property int frameThickness: 8
      property int frameRadius: 12

      // Notch bar settings (empty gap left at each end of the bar, in px)
      property int notchGap: 180

      // Bar outer corners (inverted/concave corners at bar edges when not floating)
      property bool outerCorners: true

      // Hide bar/panels when compositor overview is active
      property bool hideOnOverview: false

      // Auto-hide settings
      property string displayMode: "always_visible"
      property int autoHideDelay: 500 // ms before hiding after mouse leaves
      property int autoShowDelay: 150 // ms before showing when mouse enters
      property bool showOnWorkspaceSwitch: true // show bar briefly on workspace switch

      // Widget configuration for modular bar system
      property JsonObject widgets
      widgets: JsonObject {
        property list<var> left: [
          {
            "id": "Launcher"
          },
          {
            "id": "Clock"
          },
          {
            "id": "SystemMonitor"
          },
          {
            "id": "ActiveWindow"
          },
          {
            "id": "MediaMini"
          }
        ]
        property list<var> center: [
          {
            "id": "Workspace"
          }
        ]
        property list<var> right: [
          {
            "id": "Tray"
          },
          {
            "id": "NotificationHistory"
          },
          {
            "id": "Battery"
          },
          {
            "id": "Volume"
          },
          {
            "id": "Brightness"
          },
          {
            "id": "ControlCenter"
          }
        ]
      }
      property string mouseWheelAction: "none"
      property bool reverseScroll: false
      property bool mouseWheelWrap: true
      property string middleClickAction: "none"
      property bool middleClickFollowMouse: false
      property string middleClickCommand: ""
      property string rightClickAction: "contextMenu"
      property bool rightClickFollowMouse: true
      property string rightClickCommand: ""
      // Per-screen overrides for position and widgets
      // Format: [{ "name": "HDMI-1", "position": "left" }, { "name": "DP-1", "position": "bottom", "widgets": {...} }]
      property list<var> screenOverrides: []
    }

    // general
    property JsonObject general: JsonObject {
      property string avatarImage: ""
      property real dimmerOpacity: 0.2
      property string lockCommand: "hyprlock"
      property bool showScreenCorners: false
      property bool forceBlackScreenCorners: true
      property real scaleRatio: 1.0
      property real radiusRatio: 1.0
      property real iRadiusRatio: 1.0
      property real boxRadiusRatio: 1.0
      property real screenRadiusRatio: 1.0
      property real animationSpeed: 1.0
      property bool animationDisabled: false
      property bool enableShadows: true
      property bool enableBlurBehind: true
      property string shadowDirection: "bottom_right"
      property int shadowOffsetX: 2
      property int shadowOffsetY: 3
      property string language: ""
      property bool allowPanelsOnScreenWithoutBar: true
      property JsonObject keybinds: JsonObject {
        property list<string> keyUp: ["Up"]
        property list<string> keyDown: ["Down"]
        property list<string> keyLeft: ["Left"]
        property list<string> keyRight: ["Right"]
        property list<string> keyEnter: ["Return", "Enter"]
        property list<string> keyEscape: ["Esc"]
        property list<string> keyRemove: ["Del"]
      }
      property bool reverseScroll: false
      property bool smoothScrollEnabled: true
    }

    // ui
    property JsonObject ui: JsonObject {
      property string style: "material"
      property string fontDefault: "Roboto"
      property string fontFixed: ""
      property real fontDefaultScale: 1.0
      property real fontFixedScale: 1.0
      property bool tooltipsEnabled: true
      property bool scrollbarAlwaysVisible: true
      property bool boxBorderEnabled: false
      property int boxBorderWidth: 1 // 1-6, scaled with the UI
      property string boxBorderColor: "outline" // "outline", "primary", "secondary", "tertiary", "error"
      property int boxBorderBrightness: 0 // -100 (black) to 100 (white)
      property int boxBorderOpacity: 100 // percent
      property real panelBackgroundOpacity: 1.0
      property bool translucentWidgets: false
      property bool frostedGlass: true
      property real glassPanelOpacity: 0.85
      property real glassSurfaceOpacity: 0.7
      property bool panelsAttachedToBar: true
      property bool settingsPanelSideBarCardStyle: false
    }

    // location
    property JsonObject location: JsonObject {
      property string name: ""
      property bool weatherEnabled: true
      property bool weatherShowEffects: true
      property bool weatherShowHourly: true
      property bool weatherShowDaily: true
      property bool weatherShowDetails: true
      property int weatherHourlyCount: 24
      property int weatherDailyCount: 7
      property list<var> weatherDetails: [] // [{ id, enabled }] in display order; empty = every detail
      property string windSpeedUnit: "kmh" // kmh, ms, mph, kn
      property bool useFahrenheit: false
      property bool use12hourFormat: false
      property bool showWeekNumberInCalendar: false
      property bool showCalendarEvents: true
      property bool showCalendarWeather: true
      property bool analogClockInCalendar: false
      property int firstDayOfWeek: -1 // -1 = auto (use locale), 0 = Sunday, 1 = Monday, 6 = Saturday
      property bool hideWeatherTimezone: false
      property bool hideWeatherCityName: false
      property bool autoLocate: false
    }

    // calendar
    property JsonObject calendar: JsonObject {
      property list<var> cards: [
        {
          "id": "calendar-header-card",
          "enabled": true
        },
        {
          "id": "calendar-month-card",
          "enabled": true
        },
        {
          "id": "weather-card",
          "enabled": true
        }
      ]
    }

    // applauncher
    property JsonObject appLauncher: JsonObject {
      property bool enableClipboardHistory: false
      property bool autoPasteClipboard: false
      property bool enableClipPreview: true
      property bool clipboardWrapText: true
      property bool enableClipboardSmartIcons: true
      property bool enableClipboardChips: true
      property string clipboardWatchTextCommand: "wl-paste --type text --watch cliphist store"
      property string clipboardWatchImageCommand: "wl-paste --type image --watch cliphist store"
      property string position: "center"  // Position: center, top_left, top_right, bottom_left, bottom_right, bottom_center, top_center
      property list<string> pinnedApps: []
      property bool sortByMostUsed: true
      property string terminalCommand: "alacritty -e"
      property bool customLaunchPrefixEnabled: false
      property string customLaunchPrefix: ""
      // View mode: "list" or "grid"
      property string viewMode: "list"
      property bool showCategories: true
      // Icon mode: "tabler" or "native"
      property string iconMode: "tabler"
      property bool showIconBackground: false
      property bool enableSettingsSearch: true
      property bool enableWindowsSearch: true
      property bool enableSessionSearch: true
      property bool ignoreMouseInput: false
      property string screenshotAnnotationTool: ""
      property bool overviewLayer: false
      property string density: "default" // "compact", "default", "comfortable"
    }

    // control center
    property JsonObject controlCenter: JsonObject {
      // Position: close_to_bar_button, center, top_left, top_right, bottom_left, bottom_right, bottom_center, top_center
      property string position: "close_to_bar_button"
      property string diskPath: "/"
      property JsonObject shortcuts
      shortcuts: JsonObject {
        property list<var> left: [
          {
            "id": "Network"
          },
          {
            "id": "Bluetooth"
          },
          {
            "id": "CustomButton",
            "icon": "wall",
            "generalTooltipText": "random wallpaper",
            "onClicked": "",
            "onRightClicked": "",
            "onMiddleClicked": "",
            "stateChecksJson": "[]",
            "enableOnStateLogic": false,
            "showExecTooltip": true
          }
        ]
        property list<var> right: [
          {
            "id": "Notifications"
          },
          {
            "id": "PowerProfile"
          },
          {
            "id": "EcoMode"
          },
          {
            "id": "KeepAwake"
          },
          {
            "id": "NightLight"
          }
        ]
      }
      property list<var> cards: [
        {
          "id": "profile-card",
          "enabled": true
        },
        {
          "id": "shortcuts-card",
          "enabled": true
        },
        {
          "id": "audio-card",
          "enabled": true
        },
        {
          "id": "brightness-card",
          "enabled": false
        },
        {
          "id": "kdeconnect-card",
          "enabled": false
        },
        {
          "id": "weather-card",
          "enabled": false
        },
        {
          "id": "media-sysmon-card",
          "enabled": true
        },
        {
          "id": "notification-card",
          "enabled": false
        },
        {
          "id": "calendar-month-card",
          "enabled": false
        }
      ]
    }

    // system monitor
    property JsonObject systemMonitor: JsonObject {
      property int cpuWarningThreshold: 80
      property int cpuCriticalThreshold: 90
      property int tempWarningThreshold: 80
      property int tempCriticalThreshold: 90
      property int gpuWarningThreshold: 80
      property int gpuCriticalThreshold: 90
      property int memWarningThreshold: 80
      property int memCriticalThreshold: 90
      property int swapWarningThreshold: 80
      property int swapCriticalThreshold: 90
      property int diskWarningThreshold: 80
      property int diskCriticalThreshold: 90
      property int diskAvailWarningThreshold: 20
      property int diskAvailCriticalThreshold: 10
      property int batteryWarningThreshold: 20
      property int batteryCriticalThreshold: 5
      property bool enableDgpuMonitoring: false // Opt-in: reading dGPU sysfs/nvidia-smi wakes it from D3cold, draining battery
      property bool useCustomColors: false
      property string warningColor: ""
      property string criticalColor: ""
      property string externalMonitor: "resources || missioncenter || jdsystemmonitor || corestats || system-monitoring-center || gnome-system-monitor || plasma-systemmonitor || mate-system-monitor || ukui-system-monitor || deepin-system-monitor || pantheon-system-monitor"
    }

    // AI model usage (bar widget and panel)
    property JsonObject modelUsage: JsonObject {
      property int refreshIntervalSec: 30
      property bool claudeEnabled: false
      property bool codexEnabled: false
      property bool copilotEnabled: false
      property bool antigravityEnabled: false
      property bool openrouterEnabled: false
      property bool zenEnabled: false
      property string openrouterApiKey: ""
      property string zenApiKey: ""
      property list<string> providerOrder: ["claude", "codex", "copilot", "antigravity", "openrouter", "zen"]
    }

    // eco (lite) mode: enabled is the user's own toggle, power saver forces the mode on
    property JsonObject ecoMode: JsonObject {
      property bool enabled: false
      property bool disableDesktopWidgets: true
    }

    // dock
    property JsonObject dock: JsonObject {
      property bool enabled: true
      property string position: "bottom" // "top", "bottom", "left", "right"
      property string displayMode: "auto_hide" // "always_visible", "auto_hide", "exclusive"
      property string dockType: "floating" // "floating", "attached"
      property real backgroundOpacity: 1.0
      property real floatingRatio: 1.0
      property real size: 1
      property bool onlySameOutput: true
      property list<string> monitors: [] // holds dock visibility per monitor
      property list<string> pinnedApps: [] // Desktop entry IDs pinned to the dock (e.g., "org.kde.konsole", "firefox.desktop")
      property bool colorizeIcons: false
      property bool showLauncherIcon: false
      property string launcherPosition: "end" // "start", "end"
      property bool launcherUseDistroLogo: false
      property string launcherIcon: ""
      property string launcherIconColor: "none"
      property bool pinnedStatic: false
      property bool inactiveIndicators: false
      property bool groupApps: false
      property string groupContextMenuMode: "extended" // "list", "extended"
      property string groupClickAction: "cycle" // "cycle", "list"
      property string groupIndicatorStyle: "dots" // "number", "dots"
      property double deadOpacity: 0.6
      property real animationSpeed: 1.0 // Speed multiplier for hide/show animations (0.1 = slowest, 2.0 = fastest)
      property bool sitOnFrame: false
      property bool showDockIndicator: false
      property int indicatorThickness: 3
      property string indicatorColor: "primary"
      property real indicatorOpacity: 0.6
    }

    // network
    property JsonObject network: JsonObject {
      property bool bluetoothRssiPollingEnabled: false  // Opt-in Bluetooth RSSI polling (uses bluetoothctl)
      property int bluetoothRssiPollIntervalMs: 60000 // Polling interval in milliseconds for RSSI queries
      property string networkPanelView: "wifi"
      property string wifiDetailsViewMode: "grid"   // "grid" or "list"
      property string bluetoothDetailsViewMode: "grid" // "grid" or "list"
      property bool bluetoothHideUnnamedDevices: false
      property bool disableDiscoverability: false
      property bool bluetoothAutoConnect: true
    }

    // kde connect
    property JsonObject kdeConnect: JsonObject {
      property bool enabled: false
      property string device: "" // id of the last phone picked in the panel
      property real touchpadSensitivity: 1.5
    }

    // session menu
    property JsonObject sessionMenu: JsonObject {
      property bool enableCountdown: true
      property int countdownDuration: 10000
      property string position: "center"
      property bool showHeader: true
      property bool showKeybinds: true
      property bool largeButtonsStyle: true
      property string largeButtonsLayout: "single-row"
      property list<var> powerOptions: [
        {
          "action": "lock",
          "enabled": true,
          "keybind": "1"
        },
        {
          "action": "shutdown",
          "enabled": true,
          "keybind": "2"
        },
        {
          "action": "reboot",
          "enabled": true,
          "keybind": "3"
        },
        {
          "action": "rebootToUefi",
          "enabled": true,
          "keybind": "4"
        },
        {
          "action": "suspend",
          "enabled": false,
          "keybind": ""
        },
        {
          "action": "hibernate",
          "enabled": false,
          "keybind": ""
        },
        {
          "action": "logout",
          "enabled": false,
          "keybind": ""
        },
        {
          "action": "userspaceReboot",
          "enabled": false,
          "keybind": ""
        }
      ]
    }

    // notifications
    property JsonObject notifications: JsonObject {
      property bool enabled: true
      property bool enableMarkdown: false
      property string density: "default" // "default", "compact"
      property list<string> monitors: [] // holds notifications visibility per monitor
      property string location: "top_right"
      property bool overlayLayer: true
      property real backgroundOpacity: 1.0
      property bool respectExpireTimeout: false
      property int lowUrgencyDuration: 3
      property int normalUrgencyDuration: 8
      property int criticalUrgencyDuration: 15
      property bool clearDismissed: true
      property JsonObject saveToHistory: JsonObject {
        property bool low: true
        property bool normal: true
        property bool critical: true
      }
      property JsonObject sounds: JsonObject {
        property bool enabled: false
        property real volume: 0.5
        property bool separateSounds: false
        property string criticalSoundFile: ""
        property string normalSoundFile: ""
        property string lowSoundFile: ""
        property string excludedApps: "discord,firefox,chrome,chromium,edge"
      }
      property bool enableMediaToast: false
      property bool enableKeyboardLayoutToast: true
      property bool enableBatteryToast: true
    }

    // on-screen display
    property JsonObject osd: JsonObject {
      property bool enabled: true
      property string location: "top_right"
      property int autoHideMs: 2000
      property bool overlayLayer: true
      property real backgroundOpacity: 1.0
      property list<var> enabledTypes: [OSD.Type.Volume, OSD.Type.InputVolume, OSD.Type.Brightness]
      property list<string> monitors: [] // holds osd visibility per monitor
    }

    // audio
    property JsonObject audio: JsonObject {
      property int volumeStep: 5
      property bool volumeOverdrive: false
      property string overdriveWidgetColor: ""
      property bool volumeOverdriveSelectedOnly: false
      property list<string> volumeOverdriveDevices: []
      property int spectrumFrameRate: 30
      property string visualizerType: "linear"
      property bool spectrumMirrored: true
      property list<string> mprisBlacklist: []
      property string preferredPlayer: ""
      property bool volumeFeedback: false
      property string volumeFeedbackSoundFile: ""
    }

    // wallpaper visualizer: audio waves along the screen edges, behind the wallpaper's subject
    property JsonObject wallpaperVisualizer: JsonObject {
      property bool enabled: true
      property string edges: "leftRight"
      property real height: 0.25
      property real opacity: 0.7
      property string color: "primary"
      property bool depth: true
      property real whiteness: 0.65
      property real rim: 0.85
      property real backWave: 0.35
      property real softness: 0.08
    }

    // wallpaper renderer: the shell draws the wallpaper itself instead of awww (Modules/Background/WallpaperLayer.qml)
    property JsonObject wallpaperRenderer: JsonObject {
      property bool enabled: false
      property string lightFolder: "~/Wall/Light"
      property string darkFolder: "~/Wall/Dark"
      // a style from Helpers/WallpaperRenderer.js, "random" or "none"
      property string transition: "random"
      property int duration: 1300
      property string ringVariant: "ring"
      // "theme" (color scheme) or "sekai" (SekaiPop's white, pink and cyan)
      property string colors: "theme"
      // change to a random wallpaper every randomMinutes minutes
      property bool randomEnabled: false
      property int randomMinutes: 30
      // pre-scale the whole folder to the screen size in the background
      property bool precache: true
      // slide the wallpaper as the workspace changes: zoomed in by parallaxAmount percent,
      // from the left edge on workspace 1 to the right edge on workspace parallaxWorkspaces
      property bool parallax: false
      property int parallaxAmount: 10
      property int parallaxWorkspaces: 10
      property int parallaxDuration: 450
      // run with sh -c after a new picture is shown, with $WALLPAPER (its path) and
      // $WALLPAPER_MODE ("light" or "dark"), e.g. to theme the terminal from it; empty for none
      property string changeCommand: "wallust run --palette \"$WALLPAPER_MODE\" \"$WALLPAPER\" && LUMEN_WALLPAPER=\"$WALLPAPER\" LUMEN_DARK_MODE=\"$WALLPAPER_MODE\" ~/.config/bin/wallust-refresh.sh"
      // web wallpapers (.url files in the folders): frames per second the page may animate
      // at; 0 for the monitor's refresh rate (Helpers/WebWallpaper.js)
      property int webFps: 15
    }

    // brightness
    property JsonObject brightness: JsonObject {
      property int brightnessStep: 5
      property bool enforceMinimum: true
      property bool enableDdcSupport: false
      property list<var> backlightDeviceMappings: []
      // Format: [{ "output": "eDP-1", "device": "/sys/class/backlight/intel_backlight" }]
    }

    property JsonObject colorSchemes: JsonObject {
      property bool useWallpaperColors: false
      property string predefinedScheme: "Eldritch"
      property bool darkMode: true
      property string schedulingMode: "off"
      property string manualSunrise: "06:30"
      property string manualSunset: "18:30"
      property string generationMethod: "tonal-spot"
      property string monitorForColors: ""
      property bool syncGsettings: true
    }

    // wallpaper picker (Modules/Panels/WallpaperPicker): browses wallpaperRenderer's light
    // and dark folders and shows the pick with the renderer, or runs applyCommand when it is off
    property JsonObject wallpaperPicker: JsonObject {
      // Run with sh -c; $WALLPAPER is the image path
      property string applyCommand: "awww img \"$WALLPAPER\" --transition-type grow --transition-fps 60 --transition-duration 0.7"
      property string sortBy: "name"
    }

    // templates toggles
    property JsonObject templates: JsonObject {
      property list<var> activeTemplates: []
      // Format: [{ "id": "gtk", "enabled": true }, { "id": "qt", "enabled": true }, ...]
      property bool enableUserTheming: false
    }

    // night light
    property JsonObject nightLight: JsonObject {
      property bool enabled: false
      property bool forced: false
      property bool autoSchedule: true
      property string nightTemp: "4000"
      property string dayTemp: "6500"
      property string manualSunrise: "06:30"
      property string manualSunset: "18:30"
    }

    // hooks
    property JsonObject hooks: JsonObject {
      property bool enabled: false
      property string darkModeChange: ""
      property string ecoModeEnabled: ""
      property string ecoModeDisabled: ""
      property string startup: ""
      property string session: ""
      property string colorGeneration: ""
    }

    // plugins
    property JsonObject plugins: JsonObject {
      property bool autoUpdate: false
      property bool notifyUpdates: true
    }

    // idle management
    property JsonObject idle: JsonObject {
      property bool enabled: false
      property int screenOffTimeout: 600    // seconds, 0 = disabled
      property int suspendTimeout: 1800     // seconds, 0 = disabled
      property int fadeDuration: 5       // seconds of fade-to-black before action fires
      property string screenOffCommand: ""
      property string suspendCommand: ""
      property string resumeScreenOffCommand: ""
      property string resumeSuspendCommand: ""
      property string customCommands: "[]" // JSON array of {timeout, command, resumeCommand}
    }

    // desktop widgets
    property JsonObject desktopWidgets: JsonObject {
      property bool enabled: false
      property bool overviewEnabled: true
      property bool gridSnap: false
      property bool gridSnapScale: false
      property list<var> monitorWidgets: []
      // Format: [{ "name": "DP-1", "widgets": [...] }, { "name": "HDMI-1", "widgets": [...] }]
    }

    // desktop radial menu (right click on the empty desktop), see Helpers/RadialMenu.js
    property JsonObject radialMenu: JsonObject {
      property bool enabled: true
      // Look on top of the UI style: "auto" keeps the style's shape, see RadialMenu.visual()
      property string shape: "auto" // "auto", "segment", "chunky"
      property real size: 1.0
      property real opacity: 1.0
      property bool animations: true
      // Item tree: [{ action, label, labelKey, icon, arg, children? }], first item points up
      property list<var> items: [
        {
          "action": "editDesktop",
          "label": "",
          "labelKey": "",
          "icon": "",
          "arg": ""
        },
        {
          "action": "folder",
          "label": "",
          "labelKey": "radial-menu.items.apps",
          "icon": "apps",
          "arg": "",
          "children": [
            {
              "action": "app",
              "label": "",
              "labelKey": "",
              "icon": "",
              "arg": "brave-browser"
            },
            {
              "action": "app",
              "label": "",
              "labelKey": "",
              "icon": "",
              "arg": "com.mitchellh.ghostty"
            },
            {
              "action": "app",
              "label": "",
              "labelKey": "",
              "icon": "",
              "arg": "org.kde.dolphin"
            },
            {
              "action": "app",
              "label": "",
              "labelKey": "",
              "icon": "",
              "arg": "obsidian"
            }
          ]
        },
        {
          "action": "folder",
          "label": "",
          "labelKey": "radial-menu.items.settings",
          "icon": "settings",
          "arg": "",
          "children": [
            {
              "action": "settings",
              "label": "",
              "labelKey": "radial-menu.items.open-settings",
              "icon": "",
              "arg": ""
            },
            {
              "action": "editRadialMenu",
              "label": "",
              "labelKey": "",
              "icon": "",
              "arg": ""
            },
            {
              "action": "uiStyles",
              "label": "",
              "labelKey": "",
              "icon": "",
              "arg": ""
            },
            {
              "action": "darkMode",
              "label": "",
              "labelKey": "",
              "icon": "",
              "arg": ""
            },
            {
              "action": "nightLight",
              "label": "",
              "labelKey": "",
              "icon": "",
              "arg": ""
            },
            {
              "action": "doNotDisturb",
              "label": "",
              "labelKey": "",
              "icon": "",
              "arg": ""
            }
          ]
        },
        {
          "action": "sessionMenu",
          "label": "",
          "labelKey": "",
          "icon": "",
          "arg": ""
        },
        {
          "action": "lock",
          "label": "",
          "labelKey": "",
          "icon": "",
          "arg": ""
        },
        {
          "action": "wallpaper",
          "label": "",
          "labelKey": "",
          "icon": "",
          "arg": ""
        }
      ]
    }
  }

  // -----------------------------------------------------
  // Preprocess paths by adding trailing "/"
  function ensureTrailingSlash(path) {
    return path.endsWith("/") ? path : path + "/";
  }

  // -----------------------------------------------------
  // Preprocess paths by expanding "~" to user's home directory
  function preprocessPath(path) {
    if (typeof path !== "string" || path === "") {
      return path;
    }

    // Expand "~" to user's home directory
    if (path.startsWith("~/")) {
      return Quickshell.env("HOME") + path.substring(1);
    } else if (path === "~") {
      return Quickshell.env("HOME");
    }

    return path;
  }

  // -----------------------------------------------------
  // Get default value for a setting path (e.g., "general.scaleRatio" or "bar.position")
  // Returns undefined if not found
  function getDefaultValue(path) {
    const styleDefault = UiStyleSettings.defaultValue(UiStyleRegistry.definitions, data.ui.style, path);
    if (styleDefault !== undefined)
      return styleDefault;
    // Built-in defaults: the store snapshots this file's values before loading the host's TOML
    return SettingsObject.valueAt(settingsStore.defaults, path);
  }

  // -----------------------------------------------------
  // Compare current value with default value
  // Returns true if values differ, false if they match or default is not found
  function isValueChanged(path, currentValue) {
    var defaultValue = getDefaultValue(path);
    if (defaultValue === undefined) {
      return false; // Can't compare if default not found
    }

    // Deep comparison for objects and arrays
    if (typeof currentValue === "object" && typeof defaultValue === "object") {
      return JSON.stringify(currentValue) !== JSON.stringify(defaultValue);
    }

    // Simple comparison for primitives
    return currentValue !== defaultValue;
  }

  // -----------------------------------------------------
  // Format default value for tooltip display
  // Returns a human-readable string representation of the default value
  function formatDefaultValueForTooltip(path) {
    var defaultValue = getDefaultValue(path);
    if (defaultValue === undefined) {
      return "";
    }

    // Format based on type
    if (typeof defaultValue === "boolean") {
      return defaultValue ? "true" : "false";
    } else if (typeof defaultValue === "number") {
      return defaultValue.toString();
    } else if (typeof defaultValue === "string") {
      return defaultValue === "" ? "(empty)" : defaultValue;
    } else if (Array.isArray(defaultValue)) {
      return defaultValue.length === 0 ? "(empty)" : "[" + defaultValue.length + " items]";
    } else if (typeof defaultValue === "object") {
      return "(object)";
    }

    return String(defaultValue);
  }

  // -----------------------------------------------------
  // Helper to find a screen override entry by name in the array
  // Format: [{ "name": "HDMI-A-1", "position": "left" }, ...]
  // Note: QML's list<var> is not a true JS array, so we check for .length instead of Array.isArray()
  function _findScreenOverride(screenName) {
    var overrides = data.bar.screenOverrides;
    if (!screenName || !overrides || overrides.length === undefined) {
      return null;
    }
    for (var i = 0; i < overrides.length; i++) {
      if (overrides[i] && overrides[i].name === screenName) {
        return overrides[i];
      }
    }
    return null;
  }

  // Helper to find index of a screen override entry
  function _findScreenOverrideIndex(screenName) {
    var overrides = data.bar.screenOverrides;
    if (!screenName || !overrides || overrides.length === undefined) {
      return -1;
    }
    for (var i = 0; i < overrides.length; i++) {
      if (overrides[i] && overrides[i].name === screenName) {
        return i;
      }
    }
    return -1;
  }

  // -----------------------------------------------------
  // Check if a screen's overrides are enabled
  // Returns true if enabled flag is true or undefined (backward compat)
  // Returns false only if enabled is explicitly false
  function isScreenOverrideEnabled(screenName) {
    var override = _findScreenOverride(screenName);
    if (!override) {
      return false;
    }
    return override.enabled !== false;
  }

  // -----------------------------------------------------
  // Get effective bar position for a screen (with inheritance)
  // If the screen has a position override and overrides are enabled, use it; otherwise use global default
  function getBubble(screenName, section) {
    if (!BubbleLogic.isBubbleSection(section))
      return null;
    var bubble = BubbleLogic.find(data.bubbles.configurations, screenName, section.slice(7));
    return bubble ? BubbleLogic.effective(bubble, QtObj2JS.qtObjectToPlainObject(data.bubbles.defaults)) : null;
  }

  function updateBubble(screenName, id, patch) {
    data.bubbles.configurations = BubbleLogic.update(data.bubbles.configurations, screenName, id, patch);
  }

  function updateBubbleWidget(screenName, section, index, settings) {
    data.bubbles.configurations = BubbleLogic.updateWidget(data.bubbles.configurations, screenName, section.slice(7), index, settings);
  }

  function getBarPositionForScreen(screenName, section) {
    var bubble = getBubble(screenName, section);
    if (bubble)
      return bubble.position;
    var override = _findScreenOverride(screenName);
    if (override && override.enabled !== false && override.position !== undefined) {
      return override.position;
    }
    return data.bar.position || "top";
  }

  // -----------------------------------------------------
  // Get effective bar widgets for a screen (with inheritance)
  // If the screen has widget overrides and overrides are enabled, use them; otherwise use global defaults
  function getBarWidgetsForScreen(screenName, section) {
    var bubble = getBubble(screenName, section);
    if (bubble) {
      var result = {};
      result[section] = bubble.widgets;
      return result;
    }
    var override = _findScreenOverride(screenName);
    if (override && override.enabled !== false && override.widgets !== undefined) {
      return override.widgets;
    }
    return data.bar.widgets;
  }

  // -----------------------------------------------------
  // Get effective bar density for a screen (with inheritance)
  // If the screen has a density override and overrides are enabled, use it; otherwise use global default
  function getBarDensityForScreen(screenName) {
    var override = _findScreenOverride(screenName);
    if (override && override.enabled !== false && override.density !== undefined) {
      return override.density;
    }
    return data.bar.density || "default";
  }

  // -----------------------------------------------------
  // Get effective bar display mode for a screen (with inheritance)
  // If the screen has a displayMode override and overrides are enabled, use it; otherwise use global default
  function getBarDisplayModeForScreen(screenName) {
    var override = _findScreenOverride(screenName);
    if (override && override.enabled !== false && override.displayMode !== undefined) {
      return override.displayMode;
    }
    return data.bar.displayMode || "always_visible";
  }

  // -----------------------------------------------------
  // Check if a screen has any overrides, optionally for a specific property
  function hasScreenOverride(screenName, property) {
    var override = _findScreenOverride(screenName);
    if (!override) {
      return false;
    }
    if (property) {
      return override[property] !== undefined;
    }
    // Check if screen has any override property (besides "name")
    var keys = Object.keys(override);
    return keys.length > 1 || (keys.length === 1 && keys[0] !== "name");
  }

  // -----------------------------------------------------
  // Get the screen override entry directly (for in-place modifications)
  // Returns the actual entry object from the array, not a copy
  function getScreenOverrideEntry(screenName) {
    return _findScreenOverride(screenName);
  }

  // -----------------------------------------------------
  // Set a per-screen override
  function setScreenOverride(screenName, property, value) {
    if (!screenName)
      return;

    var overrides = JSON.parse(JSON.stringify(data.bar.screenOverrides || []));
    if (overrides.length === undefined) {
      overrides = [];
    }

    var index = -1;
    for (var i = 0; i < overrides.length; i++) {
      if (overrides[i] && overrides[i].name === screenName) {
        index = i;
        break;
      }
    }

    if (index === -1) {
      // Create new entry
      var newEntry = {
        "name": screenName
      };
      newEntry[property] = value;
      overrides.push(newEntry);
    } else {
      // Update existing entry
      overrides[index][property] = value;
    }
    data.bar.screenOverrides = overrides;
  }

  // -----------------------------------------------------
  // Clear a per-screen override (revert to global default)
  // If property is null, clears all overrides for that screen
  function clearScreenOverride(screenName, property) {
    if (!screenName)
      return;

    var overrides = data.bar.screenOverrides;
    if (!overrides || overrides.length === undefined) {
      return;
    }

    overrides = JSON.parse(JSON.stringify(overrides));

    var index = -1;
    for (var i = 0; i < overrides.length; i++) {
      if (overrides[i] && overrides[i].name === screenName) {
        index = i;
        break;
      }
    }

    if (index === -1) {
      return;
    }

    if (property) {
      delete overrides[index][property];
      // Remove screen entry if only "name" remains
      var keys = Object.keys(overrides[index]);
      if (keys.length <= 1 && (keys.length === 0 || keys[0] === "name")) {
        overrides.splice(index, 1);
      }
    } else {
      overrides.splice(index, 1);
    }
    data.bar.screenOverrides = overrides;
  }

  // -----------------------------------------------------
  // Switch through the store so pending edits belong to the previous style.
  function setUiStyle(style) {
    return settingsStore.switchStyle(style);
  }

  // Public function to trigger immediate settings saving
  function saveImmediate() {
    settingsStore.save();
  }

  // -----------------------------------------------------
  // Generate default widget settings: for reference only, not used by the shell
  function generateWidgetDefaultSettings() {
    try {
      Logger.d("Settings", "Generating settings-widgets-default.json");

      var output = {
        "bar": QtObj2JS.qtObjectToPlainObject(BarWidgetRegistry.widgetMetadata),
        "controlCenter": QtObj2JS.qtObjectToPlainObject(ControlCenterWidgetRegistry.widgetMetadata),
        "desktop": QtObj2JS.qtObjectToPlainObject(DesktopWidgetRegistry.widgetMetadata)
      };
      var jsonData = JSON.stringify(output, null, 2);

      var defaultPath = Quickshell.shellDir + "/Assets/settings-widgets-default.json";

      Quickshell.execDetached(["sh", "-c", `cat > "${defaultPath}" << 'FROSTALIA_EOF'\n${jsonData}\nFROSTALIA_EOF`]);
    } catch (error) {
      Logger.e("Settings", "Failed to generate widget default settings file: " + error);
    }
  }

  // -----------------------------------------------------
  // Run versioned migrations using MigrationRegistry
  // rawJson is the parsed settings object (before adapter filtering)
  function runVersionedMigrations(rawJson) {
    // Skip migrations on fresh installs (no prior settings file)
    if (!rawJson || root.isFreshInstall) {
      Logger.i("Settings", "Fresh install detected, skipping migrations");
      return;
    }

    const currentVersion = adapter.settingsVersion;
    const migrations = MigrationRegistry.migrations;

    Logger.i("Settings", "adapter.settingsVersion:", adapter.settingsVersion);

    // Get all migration versions and sort them
    const versions = Object.keys(migrations).map(v => parseInt(v)).sort((a, b) => a - b);

    // Run migrations in order for versions newer than current
    for (var i = 0; i < versions.length; i++) {
      const version = versions[i];

      if (currentVersion < version) {
        // Create migration instance and run it
        const migrationComponent = migrations[version];
        const migration = migrationComponent.createObject(root);

        if (migration && typeof migration.migrate === "function") {
          const success = migration.migrate(adapter, Logger, rawJson);
          if (!success) {
            Logger.e("Settings", "Migration to v" + version + " failed");
          }
        } else {
          Logger.e("Settings", "Invalid migration for v" + version);
        }

        // Clean up migration instance
        if (migration) {
          migration.destroy();
        }
      }
    }
  }

  // -----------------------------------------------------
  // If the settings structure has changed, ensure
  // backward compatibility by upgrading the settings
  function upgradeSettings() {
    // Wait for PluginService to finish loading plugins first
    // This prevents deleting plugin widgets during reload before plugins are registered
    if (!PluginService.initialized || !PluginService.pluginsFullyLoaded) {
      Logger.d("Settings", "Plugins not fully loaded yet, deferring upgrade");
      Qt.callLater(upgradeSettings);
      return;
    }

    // Wait for BarWidgetRegistry to be ready
    if (!BarWidgetRegistry.widgets || Object.keys(BarWidgetRegistry.widgets).length === 0) {
      Logger.d("Settings", "BarWidgetRegistry not ready, deferring upgrade");
      Qt.callLater(upgradeSettings);
      return;
    }

    // -----------------
    const sections = ["left", "center", "right"];

    // 1. remove any non existing bar widget type
    var removedWidget = false;
    for (var s = 0; s < sections.length; s++) {
      const sectionName = sections[s];
      const widgets = adapter.bar.widgets[sectionName];
      // Iterate backward through the widgets array, so it does not break when removing a widget
      for (var i = widgets.length - 1; i >= 0; i--) {
        var widget = widgets[i];
        if (!BarWidgetRegistry.hasWidget(widget.id)) {
          Logger.w(`Settings`, `!!! Deleted invalid bar widget ${widget.id} !!!`);
          widgets.splice(i, 1);
          removedWidget = true;
        }
      }
    }

    // -----------------
    // 2. remove any non existing control center widget type
    const ccSections = ["left", "right"];
    for (var s = 0; s < ccSections.length; s++) {
      const sectionName = ccSections[s];
      const shortcuts = adapter.controlCenter.shortcuts[sectionName];
      for (var i = shortcuts.length - 1; i >= 0; i--) {
        var shortcut = shortcuts[i];
        if (!ControlCenterWidgetRegistry.hasWidget(shortcut.id)) {
          Logger.w(`Settings`, `!!! Deleted invalid control center widget ${shortcut.id} !!!`);
          shortcuts.splice(i, 1);
          removedWidget = true;
        }
      }
    }

    // -----------------
    // 3. remove any non existing desktop widget type
    const monitorWidgets = adapter.desktopWidgets.monitorWidgets;
    for (var m = 0; m < monitorWidgets.length; m++) {
      const monitor = monitorWidgets[m];
      if (!monitor.widgets)
        continue;
      for (var i = monitor.widgets.length - 1; i >= 0; i--) {
        var desktopWidget = monitor.widgets[i];
        if (!DesktopWidgetRegistry.hasWidget(desktopWidget.id)) {
          Logger.w(`Settings`, `!!! Deleted invalid desktop widget ${desktopWidget.id} !!!`);
          monitor.widgets.splice(i, 1);
          removedWidget = true;
        }
      }
    }

    // -----------------
    // 4. upgrade user widget settings
    for (var s = 0; s < sections.length; s++) {
      const sectionName = sections[s];
      for (var i = 0; i < adapter.bar.widgets[sectionName].length; i++) {
        var widget = adapter.bar.widgets[sectionName][i];

        // Check if widget registry supports user settings, if it does not, then there is nothing to do
        if (BarWidgetRegistry.widgetMetadata[widget.id] === undefined) {
          continue;
        }

        if (upgradeWidget(widget)) {
          Logger.d("Settings", `Upgraded ${widget.id} widget:`, JSON.stringify(widget));
        }
      }
    }
  }

  // -----------------------------------------------------
  // Function to clean up deprecated user/custom bar widgets settings
  function upgradeWidget(widget) {
    // Backup the widget definition before altering
    const widgetBefore = JSON.stringify(widget);

    // Get all existing custom settings keys
    const keys = Object.keys(BarWidgetRegistry.widgetMetadata[widget.id]);

    // Delete deprecated user settings from the wiget
    for (const k of Object.keys(widget)) {
      if (k === "id") {
        continue;
      }
      if (!keys.includes(k)) {
        delete widget[k];
      }
    }

    // Inject missing default setting (metaData) from BarWidgetRegistry
    for (var i = 0; i < keys.length; i++) {
      const k = keys[i];
      if (k === "id") {
        continue;
      }

      if (widget[k] === undefined) {
        widget[k] = BarWidgetRegistry.widgetMetadata[widget.id][k];
      }
    }

    // Compare settings, to detect if something has been upgraded
    const widgetAfter = JSON.stringify(widget);
    return (widgetAfter !== widgetBefore);
  }
}
