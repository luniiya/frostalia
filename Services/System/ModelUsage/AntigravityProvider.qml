import QtQuick
import Quickshell
import Quickshell.Io
import "../../../Helpers/ModelUsageLogic.js" as ModelUsageLogic
import qs.Commons

// Antigravity CLI (agy): the quota groups from `agy usage --json`, one panel column per
// group (Gemini models, Claude and GPT models), each with a weekly and a 5-hour limit.
// The bar shows the most used group. Today's prompts come from its history.jsonl.
ModelUsageProvider {
  id: root

  providerId: "antigravity"
  providerName: "Antigravity"
  helpText: I18n.tr("model-usage.help.antigravity")
  hasLocalStats: false
  primary: ModelUsageLogic.emptyLimit("weekly")
  secondary: ModelUsageLogic.emptyLimit("session")

  // `agy usage` starts the CLI backend and asks the server (about 10 s), so it runs at
  // most this often however often the service polls
  readonly property int minIntervalMs: 120 * 1000
  property real fetchedAtMs: 0
  property var usage: null

  columns: ModelUsageLogic.antigravityColumns(usage, fetchedAtMs)

  Process {
    id: helper
    command: ["agy", "usage", "--json"]
    stdout: StdioCollector {
      id: helperOut
    }
    stderr: StdioCollector {
      id: helperErr
    }
    onExited: (exitCode, exitStatus) => root.applyUsage(exitCode, helperOut.text, helperErr.text)
  }

  FileView {
    id: historyFile
    path: root.enabled ? root.resolvePath("~/.gemini/antigravity-cli/history.jsonl") : ""
    watchChanges: true
    printErrors: false
    onFileChanged: reload()
    onLoaded: {
      const h = ModelUsageLogic.countTodayHistory(text(), ModelUsageLogic.startOfDayMs(new Date()), "timestamp", 1, "conversationId");
      root.todayPrompts = h.prompts;
      root.todaySessions = h.sessions;
      // A new prompt uses quota: check again soon
      root.refresh();
    }
  }

  onEnabledChanged: refresh()
  Component.onCompleted: refresh()

  function applyUsage(exitCode, out, err) {
    const parsed = ModelUsageLogic.parseAntigravityUsage(out);
    if (exitCode !== 0 || !parsed) {
      if (err.trim() !== "")
        Logger.w("ModelUsage", "agy usage:", err.trim());
      if (!usage)
        statusText = I18n.tr("model-usage.antigravity-unavailable");
      ready = true;
      return;
    }
    usage = parsed;
    fetchedAtMs = Date.now();
    const limits = ModelUsageLogic.antigravityBarLimits(parsed);
    primary = limits.primary;
    secondary = limits.secondary;
    statusText = "";
    ready = true;
  }

  function refresh() {
    if (!enabled)
      return;
    historyFile.reload();
    if (!helper.running && Date.now() - fetchedAtMs >= minIntervalMs)
      helper.running = true;
  }
}
