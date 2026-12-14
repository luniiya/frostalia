import QtQuick
import Quickshell
import Quickshell.Io
import "../../../Helpers/ModelUsageLogic.js" as ModelUsageLogic
import qs.Commons

// Codex CLI: every account saved by account-codex, one panel column each. The data
// comes from Scripts/python/src/model-usage/codex-usage.py: rate limits from the
// ChatGPT usage endpoint (cached per account) and tokens/cost counted from the session
// files. The helper also records the daily spending in the usage history database.
ModelUsageProvider {
  id: root

  providerId: "codex"
  providerName: "Codex"
  helpText: I18n.tr("model-usage.help.codex")
  hasLocalStats: false
  primary: ModelUsageLogic.emptyLimit("weekly")
  secondary: ModelUsageLogic.emptyLimit("session")

  property var report: null

  columns: ModelUsageLogic.accountColumns(report)
  totals: ModelUsageLogic.accountTotals(report)
  spend: report ? {
                    "total": report.total,
                    "priced": report.priced
                  } : null

  Process {
    id: helper
    command: ["python3", Quickshell.shellDir + "/Scripts/python/src/model-usage/codex-usage.py", "--cache-dir", Settings.cacheDir + "codex-usage"]
    stdout: StdioCollector {
      onStreamFinished: root.applyReport(text)
    }
    stderr: StdioCollector {
      onStreamFinished: {
        if (text.trim() !== "")
          Logger.w("ModelUsage", "codex-usage.py:", text.trim());
      }
    }
  }

  // Today's prompts and sessions, for the bar's "prompts" metric
  FileView {
    id: historyFile
    path: root.enabled ? root.resolvePath("~/.codex/history.jsonl") : ""
    watchChanges: true
    printErrors: false
    onFileChanged: reload()
    onLoaded: {
      const h = ModelUsageLogic.countTodayHistory(text(), ModelUsageLogic.startOfDayMs(new Date()), "ts", 0.001, "session_id");
      root.todayPrompts = h.prompts;
      root.todaySessions = h.sessions;
    }
  }

  // An account switch (account-codex use) or a token refresh rewrites this file
  FileView {
    path: root.enabled ? root.resolvePath("~/.codex/auth.json") : ""
    watchChanges: true
    printErrors: false
    blockAllReads: true
    onFileChanged: root.refresh()
  }

  onEnabledChanged: refresh()
  Component.onCompleted: refresh()

  function applyReport(text) {
    let r = null;
    try {
      r = JSON.parse(text);
    } catch (e) {
      Logger.w("ModelUsage", "Failed to parse codex-usage.py output:", e);
      return;
    }
    if (!r || !r.accounts)
      return;
    report = r;
    const limits = ModelUsageLogic.activeAccountLimits(r);
    primary = limits.primary;
    secondary = limits.secondary;
    const active = r.accounts.find(a => a.active) || r.accounts[0];
    tierLabel = active ? ModelUsageLogic.planLabel(active.plan, active.tier) : "";
    statusText = (active && active.status && primary.percent < 0) ? I18n.tr("model-usage.account-status." + active.status) : "";
    todayTotalTokens = r.total ? r.total.today : 0;
    ready = true;
  }

  function refresh() {
    if (!enabled)
      return;
    historyFile.reload();
    if (!helper.running)
      helper.running = true;
  }
}
