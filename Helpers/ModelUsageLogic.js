.pragma library

// Pure logic for the AI model usage service, bar widget and panel. Kept free of
// QML/Quickshell dependencies so it can be unit tested (see Tests/tst_modelusage.qml).
//
// A rate limit is { percent, resetAt, kind, params }:
//   percent  used share in [0, 1], or -1 when unknown
//   resetAt  ISO timestamp, or ""
//   kind     label key under "model-usage.limits" (translated by the caller)
//   params   values for the translated label

var providerIds = ["claude", "codex", "copilot", "antigravity", "openrouter", "zen"];

function emptyLimit(kind) {
  return {
    "percent": -1,
    "resetAt": "",
    "kind": kind || "",
    "params": {}
  };
}

function formatTokenCount(n) {
  if (n === undefined || n === null || !isFinite(n))
    return "0";
  if (n >= 1e9)
    return (n / 1e9).toFixed(1) + "B";
  if (n >= 1e6)
    return (n / 1e6).toFixed(1) + "M";
  if (n >= 1e3)
    return (n / 1e3).toFixed(1) + "K";
  return String(n);
}

// "claude-opus-4-5-20251101" -> "Opus 4.5", "gpt-6.3-astra" -> "GPT-6.3 Astra"
function friendlyModelName(id) {
  if (!id)
    return "Unknown";
  var gpt = String(id).match(/^gpt-([^-]+)(?:-(.+))?$/);
  if (gpt)
    return "GPT-" + gpt[1] + (gpt[2] ? " " + gpt[2].split("-").map(capitalize).join(" ") : "");
  var name = String(id).replace(/^claude-/, "").replace(/-\d{8}$/, "");
  var parts = name.split("-");
  var family = parts[0].charAt(0).toUpperCase() + parts[0].slice(1);
  if (parts.length >= 3)
    return family + " " + parts[1] + "." + parts[2];
  if (parts.length === 2)
    return family + " " + parts[1];
  return family;
}

// Time until an ISO timestamp: "" (none), "now", "2d 3h", "3h 5m" or "5m"
function formatResetTime(isoTimestamp, nowMs) {
  if (!isoTimestamp)
    return "";
  var reset = new Date(isoTimestamp).getTime();
  if (isNaN(reset))
    return "";
  var diffMs = reset - nowMs;
  if (diffMs <= 0)
    return "now";
  var hours = Math.floor(diffMs / 3600000);
  var mins = Math.floor((diffMs % 3600000) / 60000);
  if (hours > 24)
    return Math.floor(hours / 24) + "d " + (hours % 24) + "h";
  if (hours > 0)
    return hours + "h " + mins + "m";
  return mins + "m";
}

// Accepts 0-1 fractions, 0-100 percentages and "42%" strings; -1 when unknown
function normalizeUtilization(value) {
  if (value === null || value === undefined)
    return -1;
  var n = parseFloat(String(value).trim().replace("%", ""));
  if (!(n >= 0))
    return -1;
  return Math.min(1, n > 1 ? n / 100 : n);
}

// Epoch seconds/milliseconds (number or digit string) or a date string -> ISO, "" when invalid
function normalizeResetAt(value) {
  if (value === null || value === undefined)
    return "";
  var raw = String(value).trim();
  if (raw === "")
    return "";
  var d;
  if (/^\d+(\.\d+)?$/.test(raw)) {
    var ts = parseFloat(raw);
    d = new Date(ts < 1e12 ? ts * 1000 : ts);
  } else {
    d = new Date(raw);
  }
  return isNaN(d.getTime()) ? "" : d.toISOString();
}

function localDateString(date) {
  return date.getFullYear() + "-" + String(date.getMonth() + 1).padStart(2, "0") + "-" + String(date.getDate()).padStart(2, "0");
}

function startOfDayMs(date) {
  return new Date(date.getFullYear(), date.getMonth(), date.getDate()).getTime();
}

// The last `count` local dates, oldest first, ending with `date`
function lastDates(date, count) {
  var days = [];
  for (var i = count - 1; i >= 0; i--) {
    var d = new Date(date.getFullYear(), date.getMonth(), date.getDate() - i);
    days.push(localDateString(d));
  }
  return days;
}

function usageLevel(percent) {
  if (percent >= 0.9)
    return "critical";
  if (percent >= 0.7)
    return "warning";
  return "normal";
}

function sumValues(obj) {
  var total = 0;
  for (var k in obj)
    total += Number(obj[k]) || 0;
  return total;
}

// Counts today's prompts and distinct sessions in a JSONL history, newest entries last.
// `timeField` holds epoch time in `timeScale` units per millisecond (1 for ms, 0.001 for seconds).
function countTodayHistory(content, dayStartMs, timeField, timeScale, sessionField) {
  var lines = String(content || "").split("\n");
  var prompts = 0;
  var sessions = {};
  var threshold = dayStartMs * timeScale;
  for (var i = lines.length - 1; i >= 0; i--) {
    var line = lines[i].trim();
    if (!line)
      continue;
    var entry;
    try {
      entry = JSON.parse(line);
    } catch (e) {
      continue;
    }
    if ((entry[timeField] || 0) < threshold)
      break;
    prompts++;
    if (entry[sessionField])
      sessions[entry[sessionField]] = true;
  }
  return {
    "prompts": prompts,
    "sessions": Object.keys(sessions).length
  };
}

// Claude's subscriptionType + rateLimitTier, or Codex's plan_type -> "Max 5x", "Pro", "Plus"
function planLabel(subscriptionType, rateLimitTier) {
  var match = String(rateLimitTier || "").match(/max_(\d+x)/i);
  if (match)
    return "Max " + match[1];
  if (subscriptionType)
    return subscriptionType.charAt(0).toUpperCase() + subscriptionType.slice(1);
  return "";
}

// `agy usage --json` -> { groups: [{ id, name, limits }] } with every bucket as a rate
// limit (weekly / session), or null when the output is not a usage report
function parseAntigravityUsage(text) {
  var data;
  try {
    data = typeof text === "string" ? JSON.parse(text) : text;
  } catch (e) {
    return null;
  }
  var groups = data && data.command && data.command.data && data.command.data.groups;
  if (!Array.isArray(groups))
    return null;
  return {
    "groups": groups.map(function (g, i) {
      var buckets = Array.isArray(g.buckets) ? g.buckets : [];
      var firstId = buckets.length > 0 && buckets[0].id ? String(buckets[0].id) : "";
      return {
        "id": firstId.indexOf("-") > 0 ? firstId.substring(0, firstId.indexOf("-")) : "group" + i,
        "name": String(g.name || "").replace(/\s+models$/i, ""),
        "limits": buckets.map(function (bucket) {
          var left = Number(bucket.remaining_fraction);
          var kind = bucket.window === "weekly" ? "weekly" : (bucket.window === "5h" ? "session" : "window");
          var hours = parseInt(bucket.window, 10);
          return {
            "percent": isFinite(left) ? Math.max(0, Math.min(1, 1 - left)) : -1,
            "resetAt": normalizeResetAt(bucket.reset_time),
            "kind": kind,
            "params": kind === "window" && hours > 0 ? {
                                                        "hours": hours
                                                      } : {}
          };
        })
      };
    })
  };
}

// One panel column per Antigravity quota group
function antigravityColumns(usage, fetchedAtMs) {
  return ((usage && usage.groups) || []).map(function (g) {
    return {
      "id": g.id,
      "title": g.name,
      "subtitle": "",
      "active": false,
      "status": "",
      "fetchedAtMs": fetchedAtMs || 0,
      "limits": g.limits,
      "tiles": [],
      "chart": null,
      "models": []
    };
  });
}

// The bar's limits: weekly and session of the group with the least weekly quota left
function antigravityBarLimits(usage) {
  var result = {
    "primary": emptyLimit("weekly"),
    "secondary": emptyLimit("session")
  };
  var best = null;
  ((usage && usage.groups) || []).forEach(function (g) {
    var weekly = g.limits.find(function (l) {
      return l.kind === "weekly";
    });
    if (weekly && (!best || weekly.percent > best.weekly.percent))
      best = {
        "group": g,
        "weekly": weekly
      };
  });
  if (!best)
    return result;
  result.primary = best.weekly;
  result.secondary = best.group.limits.find(function (l) {
    return l.kind === "session";
  }) || result.secondary;
  return result;
}

function capitalize(s) {
  s = String(s || "");
  return s ? s.charAt(0).toUpperCase() + s.slice(1) : "";
}

// Free-tier Copilot quota for one key, or null when not reported
function copilotQuota(left, monthly, key, kind, resetAt) {
  if (typeof left[key] !== "number" || typeof monthly[key] !== "number" || !(monthly[key] > 0))
    return null;
  var used = monthly[key] - left[key];
  return {
    "percent": Math.min(100, Math.max(0, Math.round(used / monthly[key] * 100))) / 100,
    "resetAt": resetAt,
    "kind": kind,
    "params": {
      "used": used,
      "total": monthly[key]
    }
  };
}

// Response of https://api.github.com/copilot_internal/user
function parseCopilotUsage(data) {
  var result = {
    "tier": capitalize(data.copilot_plan),
    "primary": emptyLimit("premium"),
    "secondary": emptyLimit("chat")
  };

  var snapshots = data.quota_snapshots;
  var reset = normalizeResetAt(data.quota_reset_date);
  if (snapshots) {
    var premium = snapshots.premium_interactions;
    if (premium && typeof premium.percent_remaining === "number") {
      var usedPremium = Math.min(100, Math.max(0, 100 - premium.percent_remaining));
      result.primary = {
        "percent": usedPremium / 100,
        "resetAt": reset,
        "kind": "premium",
        "params": {
          "percent": Math.round(usedPremium)
        }
      };
    }
    var chat = snapshots.chat;
    if (chat && typeof chat.percent_remaining === "number") {
      var usedChat = Math.min(100, Math.max(0, 100 - chat.percent_remaining));
      result.secondary = {
        "percent": usedChat / 100,
        "resetAt": reset,
        "kind": "chat",
        "params": {
          "percent": Math.round(usedChat)
        }
      };
    }
  }

  // Free tier
  var lq = data.limited_user_quotas;
  var mq = data.monthly_quotas;
  if (lq && mq) {
    var freeReset = normalizeResetAt(data.limited_user_reset_date);
    var chatQuota = copilotQuota(lq, mq, "chat", "chat-count", freeReset);
    var completionsQuota = copilotQuota(lq, mq, "completions", "completions-count", freeReset);
    if (chatQuota)
      result.primary = chatQuota;
    if (completionsQuota)
      result.secondary = completionsQuota;
  }
  return result;
}

function finiteOr(value, fallback) {
  if (value === null || value === undefined)
    return fallback;
  var n = Number(value);
  return isFinite(n) ? n : fallback;
}

// data field of https://openrouter.ai/api/v1/key
function parseOpenRouterKey(info) {
  var weekly = finiteOr(info.usage_weekly, 0);
  var limit = finiteOr(info.limit, -1);
  var remaining = finiteOr(info.limit_remaining, -1);
  var primary = emptyLimit("no-limit");
  primary.resetAt = normalizeResetAt(info.limit_reset);
  if (limit > 0) {
    primary.percent = Math.min(1, Math.max(0, weekly / limit));
    primary.kind = "spending";
    primary.params = {
      "used": weekly.toFixed(2),
      "limit": limit.toFixed(2)
    };
  } else if (remaining >= 0 && weekly + remaining > 0) {
    var budget = weekly + remaining;
    primary.percent = Math.min(1, Math.max(0, weekly / budget));
    primary.kind = "budget";
    primary.params = {
      "used": weekly.toFixed(2),
      "limit": budget.toFixed(2)
    };
  } else {
    primary.percent = 0;
  }
  return {
    "primary": primary,
    "freeTier": !!info.is_free_tier
  };
}

// Per-day OpenRouter activity ({ date: [entries] }) -> stats for the last days
function aggregateOpenRouterActivity(days, entriesByDate) {
  var recentDays = [];
  var models = {};
  for (var i = 0; i < days.length; i++) {
    var entries = entriesByDate[days[i]] || [];
    var requests = 0;
    for (var j = 0; j < entries.length; j++) {
      var e = entries[j];
      var model = e.model || "unknown";
      requests += e.requests || 0;
      if (!models[model])
        models[model] = {
          "inputTokens": 0,
          "outputTokens": 0,
          "cacheReadInputTokens": 0,
          "cacheCreationInputTokens": 0
        };
      models[model].inputTokens += e.prompt_tokens || 0;
      models[model].outputTokens += e.completion_tokens || 0;
    }
    recentDays.push({
                      "date": days[i],
                      "messageCount": requests
                    });
  }

  var today = entriesByDate[days[days.length - 1]] || [];
  var todayByModel = {};
  var todayTokens = 0;
  for (var k = 0; k < today.length; k++) {
    var t = (today[k].prompt_tokens || 0) + (today[k].completion_tokens || 0);
    var m = today[k].model || "unknown";
    todayByModel[m] = (todayByModel[m] || 0) + t;
    todayTokens += t;
  }
  return {
    "recentDays": recentDays,
    "modelUsage": models,
    "todayPrompts": recentDays.length > 0 ? recentDays[recentDays.length - 1].messageCount : 0,
    "todayTotalTokens": todayTokens,
    "todayTokensByModel": todayByModel
  };
}

// First non-empty value: environment variables in order, then the configured key
function resolveApiKey(envValues, configured) {
  for (var i = 0; i < envValues.length; i++) {
    if (envValues[i])
      return envValues[i];
  }
  return configured || "";
}

// Text shown in the bar for a provider snapshot and metric ("prompts", "tokens" or "usage").
// With `nowMs`, limits whose reset time has passed read as rolled over.
function barText(provider, metric, nowMs) {
  if (!provider)
    return "—";
  if (metric === "usage") {
    var percentOf = function (l) {
      if (!l)
        return -1;
      return (nowMs !== undefined ? rollStaleLimit(l, nowMs) : l).percent;
    };
    var p = percentOf(provider.primary);
    var s = percentOf(provider.secondary);
    if (!(p >= 0))
      return provider.statusText ? provider.statusText : "—";
    var text = Math.round(p * 100) + "%";
    if (s >= 0)
      text += "·" + Math.round(s * 100) + "%";
    return text;
  }
  if (metric === "tokens")
    return formatTokenCount(provider.todayTotalTokens);
  return String(provider.todayPrompts || 0);
}

// Index of the provider to show, kept in range as providers are toggled
function clampIndex(index, count) {
  if (count <= 0 || index < 0 || index >= count)
    return 0;
  return index;
}

// How many cards fit side by side in `width`; the rest wrap onto more rows so a
// narrow panel (vertical bar, small screen) scrolls instead of squeezing the gauges
function gridColumns(width, count, minCardWidth, spacing) {
  if (count <= 1 || !(width > 0))
    return 1;
  var fit = Math.floor((width + spacing) / (minCardWidth + spacing));
  return Math.max(1, Math.min(count, fit));
}

// Sorted object entries as [{ key, value }] for repeaters
function entries(obj) {
  var result = [];
  for (var k in (obj || {}))
    result.push({
                  "key": k,
                  "value": obj[k]
                });
  result.sort(function (a, b) {
    return a.key < b.key ? -1 : (a.key > b.key ? 1 : 0);
  });
  return result;
}

// --- Pace and columns for the panel ------------------------------------------
//
// The panel shows each provider as one or more columns (Claude: one per saved
// account). A column is { id, title, subtitle, active, status, fetchedAtMs,
// limits, tiles, chart, models }:
//   limits  rate limits as above, plus an optional severity ("normal", "high", "critical")
//   tiles   [{ label (translation key), value, detail }] big numbers under the gauges
//   chart   { dates, values, details, todayIndex } one bar per day, or null
//   models  [{ name, tokens }] biggest first

var hourMs = 3600000;
var dayMs = 24 * hourMs;

// Length of a limit's window in ms, 0 when unknown
function limitDurationMs(limit) {
  if (!limit)
    return 0;
  if (limit.durationMs > 0)
    return limit.durationMs;
  switch (limit.kind) {
  case "session":
    return 5 * hourMs;
  case "weekly":
  case "scoped":
    return 7 * dayMs;
  case "window":
    return ((limit.params && limit.params.hours) || 0) * hourMs;
  case "premium":
  case "chat":
  case "chat-count":
  case "completions-count":
    return 30 * dayMs;
  }
  return 0;
}

// A cached limit whose reset time has passed has rolled over: nothing is used any more.
// A weekly window resets at the same time every week, so its next reset is known; a
// session window only starts again with the next message.
function rollStaleLimit(limit, nowMs) {
  if (!limit || !limit.resetAt)
    return limit;
  var reset = new Date(limit.resetAt).getTime();
  if (isNaN(reset) || reset > nowMs)
    return limit;
  var rolled = Object.assign({}, limit, {
                               "percent": limit.percent >= 0 ? 0 : limit.percent,
                               "resetAt": "",
                               "severity": "normal",
                               "stale": true
                             });
  var duration = limitDurationMs(limit);
  if (duration >= 2 * dayMs) {
    while (reset <= nowMs)
      reset += duration;
    rolled.resetAt = new Date(reset).toISOString();
  }
  return rolled;
}

// Whether a limit is used faster than an even daily budget: { status, allowed }.
// Windows of 2 days or more are split into 1-day slices; the current day counts in
// full, and unused budget carries over. status:
//   full   the limit is used up
//   over   more used than allowed so far ("ahead of pace": runs out before the reset)
//   under  at least 2 days' worth below what is allowed ("room to spare")
//   on     in between
// Shorter windows (the 5-hour session) and limits without a reset get no pace math:
// over when 10% or less is left, on otherwise. allowed is the allowed share in
// percent, or -1 when there is no pace math. Unknown limits give "unknown".
function limitPace(limit, nowMs) {
  if (!limit || !(limit.percent >= 0))
    return {
      "status": "unknown",
      "allowed": -1
    };
  var used = limit.percent * 100;
  if (used >= 100)
    return {
      "status": "full",
      "allowed": -1
    };
  var duration = limitDurationMs(limit);
  var reset = limit.resetAt ? new Date(limit.resetAt).getTime() : NaN;
  if (duration < 2 * dayMs || isNaN(reset))
    return {
      "status": used >= 90 ? "over" : "on",
      "allowed": -1
    };
  var days = Math.max(1, Math.round(duration / dayMs));
  var perSlice = 100 / days;
  var elapsed = Math.max(0, Math.min(duration - 1, duration - (reset - nowMs)));
  var allowed = Math.min(days, Math.floor(elapsed / dayMs) + 1) * perSlice;
  var status = "on";
  if (used > allowed)
    status = "over";
  else if (used <= allowed - 2 * perSlice)
    status = "under";
  return {
    "status": status,
    "allowed": allowed
  };
}

var paceRank = {
  "unknown": 0,
  "under": 0,
  "on": 0,
  "over": 1,
  "full": 2
};

// What a gauge shows for a limit at `nowMs`: { percent, resetAt, status, allowed, stale }.
// The vendor's own severity outranks the pace when it is worse, so a gauge never reads
// calmer than the provider says.
function limitView(limit, nowMs) {
  var l = rollStaleLimit(limit, nowMs) || emptyLimit("");
  var pace = limitPace(l, nowMs);
  var status = pace.status;
  var vendor = l.severity === "critical" ? "full" : (l.severity === "high" ? "over" : "");
  if (vendor && paceRank[vendor] > paceRank[status])
    status = vendor;
  return {
    "percent": l.percent,
    "resetAt": l.resetAt,
    "status": status,
    "allowed": pace.allowed,
    "stale": !!l.stale
  };
}

// What a gauge's capsule holds for a limit view: the liquid is what is left, so a
// fresh limit reads full. { left, pace } in percent 0-100: left is -1 when the usage
// is unknown; pace is how much should still be left by the end of today's budget,
// drawn as a line on the capsule, or -1 when the window has no pace math (the 5-hour
// session) or is used up. Liquid below the line means ahead of pace.
function gaugeLevels(view) {
  if (!view || !(view.percent >= 0))
    return {
      "left": -1,
      "pace": -1
    };
  var left = Math.max(0, Math.min(100, 100 - view.percent * 100));
  var pace = view.allowed >= 0 && view.status !== "full" ? Math.max(0, Math.min(100, 100 - view.allowed)) : -1;
  return {
    "left": left,
    "pace": pace
  };
}

// The countdown inside a used-up gauge until the limit resets, down to the second:
// one line per unit from the largest one down ("03h", "41m", "31s"), each two digits
// so the lines line up in a fixed-width font. [] while anything is left (the gauge
// reads above "0% left") or the reset time is unknown or past.
function limitCountdown(view, nowMs) {
  if (!view || !(view.percent >= 0.995) || !view.resetAt)
    return [];
  var diffMs = new Date(view.resetAt).getTime() - nowMs;
  if (!(diffMs > 0))
    return [];
  var total = Math.ceil(diffMs / 1000);
  var parts = [[Math.floor(total / 86400), "d"], [Math.floor((total % 86400) / 3600), "h"], [Math.floor((total % 3600) / 60), "m"], [total % 60, "s"]];
  while (parts.length > 1 && parts[0][0] === 0)
    parts.shift();
  return parts.map(function (p) {
    return (p[0] < 10 ? "0" : "") + p[0] + p[1];
  });
}

// "$0.00", "$13.2", "$344", "$1.1K"
function formatCost(usd) {
  var n = Number(usd) || 0;
  if (n >= 1000)
    return "$" + (n / 1000).toFixed(1) + "K";
  if (n >= 100)
    return "$" + Math.round(n);
  if (n >= 10)
    return "$" + n.toFixed(1);
  return "$" + n.toFixed(2);
}

// Limit row of Scripts/python/src/model-usage/{claude,codex}-usage.py (percent 0-100) -> limit.
// windowSeconds (Codex) gives the window's length.
function accountLimit(row) {
  var limit = emptyLimit("weekly");
  if (row.kind === "session")
    limit.kind = "session";
  else if (row.model) {
    limit.kind = "scoped";
    limit.params = {
      "model": row.model
    };
  } else if (row.group !== "weekly" && row.kind !== "weekly_all") {
    limit.kind = "window";
  }
  limit.percent = normalizeUtilization(row.percent / 100);
  limit.resetAt = normalizeResetAt(row.resetAt);
  limit.severity = row.severity || "normal";
  if (row.windowSeconds > 0) {
    limit.durationMs = row.windowSeconds * 1000;
    if (limit.kind === "window")
      limit.params = {
        "hours": Math.round(row.windowSeconds / 3600)
      };
  }
  return limit;
}

// Today / week / month token tiles with their cost
function tokenTiles(tokens, priced) {
  var t = tokens || {};
  return [["today", "today", "todayCost"], ["week", "week", "weekCost"], ["month", "month", "monthCost"]].map(function (k) {
    return {
      "label": "model-usage.period." + k[0],
      "value": formatTokenCount(t[k[1]] || 0),
      "detail": priced ? formatCost(t[k[2]]) : ""
    };
  });
}

// One bar per day of the week starting `weekStart` (ISO date), today highlighted
function weekChart(weekStart, today, tokens, priced) {
  var t = tokens || {};
  var start = new Date(weekStart + "T00:00:00");
  if (isNaN(start.getTime()))
    return null;
  var dates = [];
  for (var i = 0; i < 7; i++)
    dates.push(localDateString(new Date(start.getFullYear(), start.getMonth(), start.getDate() + i)));
  var costs = t.dailyCost || [];
  return {
    "dates": dates,
    "values": (t.daily || []).slice(0, 7),
    "details": dates.map(function (d, i) {
      return priced ? formatCost(costs[i]) : "";
    }),
    "todayIndex": dates.indexOf(today)
  };
}

// { model: tokens } -> [{ name, tokens }], biggest first
function modelList(models) {
  var list = [];
  for (var k in (models || {})) {
    if (models[k] > 0)
      list.push({
                  "name": friendlyModelName(k),
                  "tokens": models[k]
                });
  }
  list.sort(function (a, b) {
    return b.tokens - a.tokens;
  });
  return list;
}

// Report of claude-usage.py or codex-usage.py -> one column per account
function accountColumns(report) {
  if (!report || !report.accounts)
    return [];
  return report.accounts.map(function (a) {
    return {
      "id": a.id,
      "title": a.id,
      "subtitle": planLabel(a.plan, a.tier),
      "active": !!a.active,
      "status": a.status || "",
      "fetchedAtMs": a.fetchedAtMs || 0,
      "limits": (a.limits || []).map(accountLimit),
      "tiles": tokenTiles(a.tokens, report.priced),
      "chart": weekChart(report.weekStart, report.today, a.tokens, report.priced),
      "models": modelList(a.tokens ? a.tokens.models : {})
    };
  });
}

// Combined totals of every account, or null with fewer than two
function accountTotals(report) {
  if (!report || !report.accounts || report.accounts.length < 2)
    return null;
  return {
    "tiles": tokenTiles(report.total, report.priced),
    "models": modelList(report.total ? report.total.models : {})
  };
}

// The active account's weekly and session limits, for the bar: { primary, secondary }
function activeAccountLimits(report) {
  var result = {
    "primary": emptyLimit("weekly"),
    "secondary": emptyLimit("session")
  };
  var accounts = (report && report.accounts) || [];
  var active = accounts.find(function (a) {
    return a.active;
  }) || accounts[0];
  if (!active)
    return result;
  var limits = (active.limits || []).map(accountLimit);
  result.primary = limits.find(function (l) {
    return l.kind === "weekly";
  }) || result.primary;
  result.secondary = limits.find(function (l) {
    return l.kind === "session";
  }) || result.secondary;
  return result;
}

// --- Overall tab ----------------------------------------------------------------

// Every card of every provider, for the overall tab. groups: [{ id, name, columns }].
// Account cards get the provider in their subtitle ("Codex · Plus"); a provider's own
// card is already titled with its name.
function overallColumns(groups) {
  var out = [];
  (groups || []).forEach(function (g) {
    (g.columns || []).forEach(function (c) {
      var own = c.title === g.name;
      out.push(Object.assign({}, c, {
                               "id": g.id + ":" + c.id,
                               "subtitle": own ? c.subtitle : (c.subtitle ? g.name + " · " + c.subtitle : g.name)
                             }));
    });
  });
  return out;
}

// How a card lays out its limits: { hero, bars }. hero is the account-wide weekly limit
// (or the first limit when there is none), drawn as the capsule; bars are the others as
// slim bars, the 5-hour session first, shown even before a session has started.
function cardLimits(limits) {
  var list = (limits || []).filter(function (l) {
    return !!l;
  });
  var hero = null;
  for (var i = 0; i < list.length && !hero; i++) {
    if (list[i].kind === "weekly")
      hero = list[i];
  }
  if (!hero && list.length > 0)
    hero = list[0];
  var rest = list.filter(function (l) {
    return l !== hero;
  });
  var bars = rest.filter(function (l) {
    return l.kind === "session";
  }).concat(rest.filter(function (l) {
    return l.kind !== "session";
  }));
  return {
    "hero": hero,
    "bars": bars
  };
}

// Spending of every subscription together: the today / week / month tiles summed over
// the providers that count tokens per account. spends: [{ total, priced }] (a report's
// total), null entries skipped. null when no provider reports spending.
function overallTotals(spends) {
  var list = (spends || []).filter(function (x) {
    return x && x.total;
  });
  if (list.length === 0)
    return null;
  var sum = {};
  ["today", "week", "month", "todayCost", "weekCost", "monthCost"].forEach(function (k) {
    sum[k] = list.reduce(function (acc, x) {
      return acc + (Number(x.total[k]) || 0);
    }, 0);
  });
  return {
    "tiles": tokenTiles(sum, list.some(function (x) {
      return x.priced;
    }))
  };
}

// The single column of a provider without accounts, from its common properties
function providerColumn(p) {
  var limits = [p.primary, p.secondary].filter(function (l) {
    return l && l.percent >= 0;
  });
  var tiles = !p.hasLocalStats ? [] : [
                                      {
                                        "label": "model-usage.prompts-today",
                                        "value": String(p.todayPrompts || 0),
                                        "detail": ""
                                      },
                                      {
                                        "label": "model-usage.sessions-today",
                                        "value": String(p.todaySessions || 0),
                                        "detail": ""
                                      },
                                      {
                                        "label": "model-usage.tokens-today",
                                        "value": formatTokenCount(p.todayTotalTokens || 0),
                                        "detail": ""
                                      }
                                    ];
  var days = (p.recentDays || []).slice(-7);
  return {
    "id": p.providerId || "",
    "title": p.providerName || "",
    "subtitle": p.tierLabel || "",
    "active": false,
    "status": "",
    "fetchedAtMs": 0,
    "limits": limits,
    "tiles": tiles,
    "chart": days.length === 0 ? null : {
                                         "dates": days.map(function (d) {
                                           return d.date;
                                         }),
                                         "values": days.map(function (d) {
                                           return d.messageCount || 0;
                                         }),
                                         "details": days.map(function () {
                                           return "";
                                         }),
                                         "todayIndex": -1
                                       },
    "models": modelList(p.todayTokensByModel)
  };
}

// --- Migration from the "model-usage" plugin -------------------------------

var pluginWidgetId = "plugin:model-usage";
var widgetId = "ModelUsage";

// Plugin settings.json -> values for Settings.data.modelUsage
function settingsFromPlugin(plugin) {
  plugin = plugin || {};
  var providers = plugin.providers || {};
  var enabled = {};
  for (var i = 0; i < providerIds.length; i++) {
    var p = providers[providerIds[i]];
    enabled[providerIds[i]] = !!(p && p.enabled);
  }
  var refresh = Number(plugin.refreshIntervalSec);
  return {
    "enabled": enabled,
    "refreshIntervalSec": (isFinite(refresh) && refresh >= 5) ? Math.min(300, Math.round(refresh)) : 30,
    "openrouterApiKey": (providers.openrouter && providers.openrouter.apiKey) || "",
    "zenApiKey": (providers.zen && providers.zen.apiKey) || ""
  };
}

// Plugin settings.json -> per-widget settings of the native bar widget
function widgetFromPlugin(plugin) {
  plugin = plugin || {};
  var cycle = Number(plugin.barCycleIntervalSec);
  return {
    "id": widgetId,
    "displayMode": plugin.barDisplayMode === "cycle" ? "cycle" : "active",
    "cycleIntervalSec": (isFinite(cycle) && cycle >= 2) ? Math.min(60, Math.round(cycle)) : 5,
    "metric": ["prompts", "tokens", "usage"].indexOf(plugin.barMetric) >= 0 ? plugin.barMetric : "prompts"
  };
}

// Replaces the plugin bar widget in { left, center, right } sections. When the bar
// already has the native widget, the plugin widget is dropped instead so it is not
// shown twice. Returns a new object, or null when there was nothing to change.
function migrateBarWidgets(sections, plugin) {
  if (!sections)
    return null;
  var hasNative = false;
  for (var s in sections) {
    if (Array.isArray(sections[s]) && sections[s].some(function (w) {
      return w && w.id === widgetId;
    }))
      hasNative = true;
  }
  var changed = false;
  var result = {};
  for (var key in sections) {
    var list = sections[key];
    if (!Array.isArray(list)) {
      result[key] = list;
      continue;
    }
    var migrated = [];
    for (var i = 0; i < list.length; i++) {
      var w = list[i];
      if (w && w.id === pluginWidgetId) {
        changed = true;
        if (!hasNative) {
          migrated.push(widgetFromPlugin(plugin));
          hasNative = true;
        }
      } else {
        migrated.push(w);
      }
    }
    result[key] = migrated;
  }
  return changed ? result : null;
}
