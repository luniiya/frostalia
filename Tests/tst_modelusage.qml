import QtQuick
import QtTest
import "../Helpers/ModelUsageLogic.js" as ModelUsage

TestCase {
  name: "ModelUsage"

  function test_formatTokenCount_data() {
    return [
          {
            tag: "small",
            n: 42,
            e: "42"
          },
          {
            tag: "thousands",
            n: 1500,
            e: "1.5K"
          },
          {
            tag: "millions",
            n: 2340000,
            e: "2.3M"
          },
          {
            tag: "billions",
            n: 7e9,
            e: "7.0B"
          },
          {
            tag: "null",
            n: null,
            e: "0"
          },
          {
            tag: "undefined",
            n: undefined,
            e: "0"
          }
        ];
  }
  function test_formatTokenCount(d) {
    compare(ModelUsage.formatTokenCount(d.n), d.e);
  }

  function test_friendlyModelName_data() {
    return [
          {
            tag: "dated claude",
            id: "claude-opus-4-5-20251101",
            e: "Opus 4.5"
          },
          {
            tag: "bare gpt",
            id: "gpt-5",
            e: "GPT-5"
          },
          {
            tag: "gpt with variant",
            id: "gpt-6.3-astra",
            e: "GPT-6.3 Astra"
          },
          {
            tag: "gpt multi-word variant",
            id: "gpt-5.1-codex-max",
            e: "GPT-5.1 Codex Max"
          },
          {
            tag: "single",
            id: "codex",
            e: "Codex"
          },
          {
            tag: "empty",
            id: "",
            e: "Unknown"
          }
        ];
  }
  function test_friendlyModelName(d) {
    compare(ModelUsage.friendlyModelName(d.id), d.e);
  }

  function test_formatResetTime() {
    var now = Date.UTC(2026, 0, 1, 12, 0, 0);
    compare(ModelUsage.formatResetTime("", now), "");
    compare(ModelUsage.formatResetTime("garbage", now), "");
    compare(ModelUsage.formatResetTime(new Date(now - 1000).toISOString(), now), "now");
    compare(ModelUsage.formatResetTime(new Date(now + 5 * 60000).toISOString(), now), "5m");
    compare(ModelUsage.formatResetTime(new Date(now + 3 * 3600000 + 7 * 60000).toISOString(), now), "3h 7m");
    compare(ModelUsage.formatResetTime(new Date(now + 50 * 3600000).toISOString(), now), "2d 2h");
  }

  function test_normalizeUtilization_data() {
    return [
          {
            tag: "fraction",
            v: 0.25,
            e: 0.25
          },
          {
            tag: "percent",
            v: 42,
            e: 0.42
          },
          {
            tag: "percent string",
            v: "80%",
            e: 0.8
          },
          {
            tag: "over 100 clamps",
            v: 150,
            e: 1
          },
          {
            tag: "null",
            v: null,
            e: -1
          },
          {
            tag: "negative",
            v: -3,
            e: -1
          },
          {
            tag: "junk",
            v: "abc",
            e: -1
          }
        ];
  }
  function test_normalizeUtilization(d) {
    fuzzyCompare(ModelUsage.normalizeUtilization(d.v), d.e, 1e-9);
  }

  function test_normalizeResetAt() {
    var iso = "2026-01-01T00:00:00.000Z";
    var secs = Date.parse(iso) / 1000;
    compare(ModelUsage.normalizeResetAt(secs), iso);
    compare(ModelUsage.normalizeResetAt(String(secs)), iso);
    compare(ModelUsage.normalizeResetAt(secs * 1000), iso);
    compare(ModelUsage.normalizeResetAt(iso), iso);
    compare(ModelUsage.normalizeResetAt(""), "");
    compare(ModelUsage.normalizeResetAt(null), "");
    compare(ModelUsage.normalizeResetAt("not a date"), "");
  }

  function test_lastDates() {
    compare(ModelUsage.lastDates(new Date(2026, 2, 2), 3), ["2026-02-28", "2026-03-01", "2026-03-02"]);
  }

  function test_usageLevel() {
    compare(ModelUsage.usageLevel(0.5), "normal");
    compare(ModelUsage.usageLevel(0.7), "warning");
    compare(ModelUsage.usageLevel(0.95), "critical");
  }

  function test_countTodayHistory_claude() {
    var day = new Date(2026, 0, 2).getTime();
    var content = [JSON.stringify({
                                    timestamp: day - 1000,
                                    sessionId: "old"
                                  }), JSON.stringify({
                                                       timestamp: day + 1000,
                                                       sessionId: "a"
                                                     }), "not json", JSON.stringify({
                                                                                      timestamp: day + 2000,
                                                                                      sessionId: "a"
                                                                                    }), JSON.stringify({
                                                                                                         timestamp: day + 3000,
                                                                                                         sessionId: "b"
                                                                                                       }), ""].join("\n");
    var r = ModelUsage.countTodayHistory(content, day, "timestamp", 1, "sessionId");
    compare(r.prompts, 3);
    compare(r.sessions, 2);
  }

  function test_countTodayHistory_codexSeconds() {
    var day = new Date(2026, 0, 2).getTime();
    var content = [JSON.stringify({
                                    ts: day / 1000 - 5,
                                    session_id: "old"
                                  }), JSON.stringify({
                                                       ts: day / 1000 + 5,
                                                       session_id: "x"
                                                     })].join("\n");
    var r = ModelUsage.countTodayHistory(content, day, "ts", 0.001, "session_id");
    compare(r.prompts, 1);
    compare(r.sessions, 1);
  }

  function test_planLabel() {
    compare(ModelUsage.planLabel("max", "default_claude_max_20x"), "Max 20x");
    compare(ModelUsage.planLabel("pro", "default_claude_ai"), "Pro");
    compare(ModelUsage.planLabel("", ""), "");
    // Codex: plan_type only
    compare(ModelUsage.planLabel("plus", ""), "Plus");
  }

  // --- pace (daily budget for windows of 2 days or more) ---

  readonly property real day: 24 * 3600000
  readonly property real now: Date.UTC(2026, 11, 12, 12, 0, 0)

  // Weekly limit used `percent`, on day `dayNumber` (1-7) of its window
  function weekly(percent, dayNumber) {
    // Half a day into day `dayNumber`
    var reset = now + (7 - (dayNumber - 1) - 0.5) * day;
    return {
      percent: percent,
      resetAt: new Date(reset).toISOString(),
      kind: "weekly",
      params: {}
    };
  }

  function test_limitPace_weekly_data() {
    // Day 3: allowed 3/7 = 42.9%; "under" at 2 days' worth (28.6%) below that, i.e. <= 14.3%
    return [
          {
            tag: "over",
            l: weekly(0.5, 3),
            e: "over"
          },
          {
            tag: "on",
            l: weekly(0.3, 3),
            e: "on"
          },
          {
            tag: "under",
            l: weekly(0.1, 3),
            e: "under"
          },
          {
            tag: "under boundary",
            l: weekly(1 / 7, 3),
            e: "under"
          },
          {
            tag: "day 1 counts in full",
            l: weekly(0.14, 1),
            e: "on"
          },
          {
            tag: "day 1 over",
            l: weekly(0.2, 1),
            e: "over"
          },
          {
            tag: "full",
            l: weekly(1, 7),
            e: "full"
          },
          {
            tag: "last day nearly full is on",
            l: weekly(0.95, 7),
            e: "on"
          }
        ];
  }

  function test_limitPace_weekly(d) {
    compare(ModelUsage.limitPace(d.l, now).status, d.e);
  }

  function test_limitPace_allowed() {
    fuzzyCompare(ModelUsage.limitPace(weekly(0.3, 3), now).allowed, 300 / 7, 0.001);
  }

  function test_limitPace_shortWindow() {
    var session = {
      percent: 0.89,
      resetAt: new Date(now + 3600000).toISOString(),
      kind: "session",
      params: {}
    };
    compare(ModelUsage.limitPace(session, now).status, "on");
    compare(ModelUsage.limitPace(session, now).allowed, -1);
    session.percent = 0.9;
    compare(ModelUsage.limitPace(session, now).status, "over");
    session.percent = 1;
    compare(ModelUsage.limitPace(session, now).status, "full");
  }

  function test_limitPace_noReset() {
    var l = weekly(0.95, 1);
    l.resetAt = "";
    compare(ModelUsage.limitPace(l, now).status, "over");
    compare(ModelUsage.limitPace(ModelUsage.emptyLimit("weekly"), now).status, "unknown");
  }

  function test_limitDurationMs() {
    compare(ModelUsage.limitDurationMs({
                                         kind: "session"
                                       }), 5 * 3600000);
    compare(ModelUsage.limitDurationMs({
                                         kind: "scoped"
                                       }), 7 * day);
    compare(ModelUsage.limitDurationMs({
                                         kind: "window",
                                         params: {
                                           hours: 3
                                         }
                                       }), 3 * 3600000);
    compare(ModelUsage.limitDurationMs({
                                         kind: "budget"
                                       }), 0);
    compare(ModelUsage.limitDurationMs({
                                         kind: "session",
                                         durationMs: 42
                                       }), 42);
  }

  function test_rollStaleLimit_weekly() {
    var l = weekly(0.6, 1);
    l.resetAt = new Date(now - 2 * day).toISOString();
    l.severity = "high";
    var r = ModelUsage.rollStaleLimit(l, now);
    compare(r.percent, 0);
    verify(r.stale);
    compare(r.severity, "normal");
    compare(r.resetAt, new Date(now + 5 * day).toISOString());
    // The original is left alone
    compare(l.percent, 0.6);
  }

  function test_rollStaleLimit_session() {
    var l = {
      percent: 1,
      resetAt: new Date(now - 60000).toISOString(),
      kind: "session",
      params: {}
    };
    var r = ModelUsage.rollStaleLimit(l, now);
    compare(r.percent, 0);
    compare(r.resetAt, "");
    // Not yet reset: unchanged
    var fresh = weekly(0.4, 2);
    compare(ModelUsage.rollStaleLimit(fresh, now), fresh);
  }

  function test_limitView_vendorSeverity() {
    var l = weekly(0.1, 3);
    compare(ModelUsage.limitView(l, now).status, "under");
    l.severity = "high";
    compare(ModelUsage.limitView(l, now).status, "over");
    l.severity = "critical";
    compare(ModelUsage.limitView(l, now).status, "full");
    // A worse pace is not softened by a calm vendor
    var over = weekly(0.9, 2);
    over.severity = "normal";
    compare(ModelUsage.limitView(over, now).status, "over");
  }

  function test_limitView_stale() {
    var l = weekly(0.9, 1);
    l.resetAt = new Date(now - 1000).toISOString();
    var v = ModelUsage.limitView(l, now);
    compare(v.percent, 0);
    verify(v.stale);
    // Day 1 of the new week: nothing used is on pace, there is no 2-day slack yet
    compare(v.status, "on");
  }

  function test_limitCountdown_data() {
    return [
          {
            tag: "days",
            percent: 1,
            inMs: (44 * 3600 + 59 * 60) * 1000,
            e: ["01d", "20h", "59m", "00s"]
          },
          {
            tag: "hours",
            percent: 1,
            inMs: (3 * 3600 + 7 * 60 + 30) * 1000,
            e: ["03h", "07m", "30s"]
          },
          {
            tag: "whole hours keep minutes",
            percent: 1,
            inMs: 2 * 3600 * 1000,
            e: ["02h", "00m", "00s"]
          },
          {
            tag: "minutes",
            percent: 1,
            inMs: (49 * 60 + 5) * 1000,
            e: ["49m", "05s"]
          },
          {
            tag: "last seconds",
            percent: 1,
            inMs: 12000,
            e: ["12s"]
          },
          {
            tag: "partial second rounds up",
            percent: 1,
            inMs: 400,
            e: ["01s"]
          },
          {
            tag: "reads 0% left",
            percent: 0.996,
            inMs: 60000,
            e: ["01m", "00s"]
          },
          {
            tag: "something left",
            percent: 0.99,
            inMs: 60000,
            e: []
          },
          {
            tag: "reset passed",
            percent: 1,
            inMs: -1000,
            e: []
          }
        ];
  }

  function test_limitCountdown(d) {
    var view = {
      percent: d.percent,
      resetAt: new Date(now + d.inMs).toISOString()
    };
    compare(ModelUsage.limitCountdown(view, now), d.e);
  }

  function test_limitCountdown_unknown() {
    compare(ModelUsage.limitCountdown(null, now), []);
    compare(ModelUsage.limitCountdown({
                                        percent: 1,
                                        resetAt: ""
                                      }, now), []);
    compare(ModelUsage.limitCountdown({
                                        percent: -1,
                                        resetAt: new Date(now + 60000).toISOString()
                                      }, now), []);
  }

  function test_gaugeLevels_liquidIsWhatIsLeft() {
    // Nothing used: a full capsule
    compare(ModelUsage.gaugeLevels(ModelUsage.limitView(weekly(0, 1), now)).left, 100);
    fuzzyCompare(ModelUsage.gaugeLevels(ModelUsage.limitView(weekly(0.39, 2), now)).left, 61, 0.001);
    compare(ModelUsage.gaugeLevels(ModelUsage.limitView(weekly(1, 5), now)).left, 0);
  }

  function test_gaugeLevels_weeklyPaceLine() {
    // Day 2: 2/7 may be used, so 5/7 should still be left
    var levels = ModelUsage.gaugeLevels(ModelUsage.limitView(weekly(0.39, 2), now));
    fuzzyCompare(levels.pace, 500 / 7, 0.001);
    // Liquid below the line: ahead of pace
    verify(levels.left < levels.pace);
    var calm = ModelUsage.gaugeLevels(ModelUsage.limitView(weekly(0.31, 6), now));
    verify(calm.left > calm.pace);
  }

  function test_gaugeLevels_noPaceLineForSessionOrFull() {
    var session = {
      percent: 0.75,
      resetAt: new Date(now + 2 * 3600000).toISOString(),
      kind: "session",
      params: {}
    };
    var levels = ModelUsage.gaugeLevels(ModelUsage.limitView(session, now));
    compare(levels.left, 25);
    compare(levels.pace, -1);
    compare(ModelUsage.gaugeLevels(ModelUsage.limitView(weekly(1, 3), now)).pace, -1);
  }

  function test_gaugeLevels_unknown() {
    compare(ModelUsage.gaugeLevels(ModelUsage.limitView(null, now)).left, -1);
    compare(ModelUsage.gaugeLevels(ModelUsage.limitView(null, now)).pace, -1);
    compare(ModelUsage.gaugeLevels(null).left, -1);
  }

  function test_formatCost_data() {
    return [
          {
            tag: "zero",
            v: 0,
            e: "$0.00"
          },
          {
            tag: "cents",
            v: 1.754,
            e: "$1.75"
          },
          {
            tag: "tens",
            v: 13.24,
            e: "$13.2"
          },
          {
            tag: "hundreds",
            v: 344.4,
            e: "$344"
          },
          {
            tag: "thousands",
            v: 1100,
            e: "$1.1K"
          },
          {
            tag: "missing",
            v: undefined,
            e: "$0.00"
          }
        ];
  }

  function test_formatCost(d) {
    compare(ModelUsage.formatCost(d.v), d.e);
  }

  // --- Claude accounts (output of Scripts/python/src/model-usage/claude-usage.py) ---

  function tokens(today, week, month) {
    return {
      today: today,
      week: week,
      month: month,
      todayCost: 1.5,
      weekCost: 20,
      monthCost: 150,
      daily: [0, 1, 2, 3, today, 0, 0],
      dailyCost: [0, 0.1, 0.2, 0.3, 1.5, 0, 0],
      models: {
        "claude-opus-5-5": week - 10,
        "claude-haiku-5-5": 10,
        "<synthetic>": 0
      }
    };
  }

  function report() {
    return {
      weekStart: "2026-12-07",
      today: "2026-12-11",
      priced: true,
      accounts: [
        {
          id: "luk",
          active: true,
          plan: "pro",
          tier: "default_claude_ai",
          status: "",
          fetchedAtMs: 1000,
          limits: [
            {
              kind: "session",
              group: "session",
              model: "",
              percent: 63,
              resetAt: "2026-12-12T14:40:00.369783+00:00",
              severity: "normal"
            },
            {
              kind: "weekly_all",
              group: "weekly",
              model: "",
              percent: 36,
              resetAt: "2026-12-17T23:00:00+00:00",
              severity: "normal"
            }
          ],
          tokens: tokens(5000, 20000, 90000)
        },
        {
          id: "narpwa",
          active: false,
          plan: "max",
          tier: "default_claude_max_5x",
          status: "expired",
          fetchedAtMs: 500,
          limits: [
            {
              kind: "weekly_scoped",
              group: "weekly",
              model: "Fable",
              percent: 80,
              resetAt: "2026-12-14T15:00:00+00:00",
              severity: "high"
            }
          ],
          tokens: tokens(0, 1000, 2000)
        }
      ],
      total: tokens(5000, 21000, 92000)
    };
  }

  function test_accountLimit() {
    var r = report();
    var session = ModelUsage.accountLimit(r.accounts[0].limits[0]);
    compare(session.kind, "session");
    fuzzyCompare(session.percent, 0.63, 1e-9);
    compare(session.resetAt, "2026-12-12T14:40:00.370Z");
    compare(ModelUsage.accountLimit(r.accounts[0].limits[1]).kind, "weekly");
    var scoped = ModelUsage.accountLimit(r.accounts[1].limits[0]);
    compare(scoped.kind, "scoped");
    compare(scoped.params.model, "Fable");
    compare(scoped.severity, "high");
  }

  function test_accountColumns() {
    var cols = ModelUsage.accountColumns(report());
    compare(cols.length, 2);
    compare(cols[0].title, "luk");
    compare(cols[0].subtitle, "Pro");
    verify(cols[0].active);
    compare(cols[0].limits.length, 2);
    compare(cols[0].tiles.map(t => t.value), ["5.0K", "20.0K", "90.0K"]);
    compare(cols[0].tiles.map(t => t.detail), ["$1.50", "$20.0", "$150"]);
    compare(cols[0].tiles[1].label, "model-usage.period.week");
    compare(cols[0].chart.dates[0], "2026-12-07");
    compare(cols[0].chart.dates[6], "2026-12-13");
    compare(cols[0].chart.todayIndex, 4);
    compare(cols[0].chart.values[4], 5000);
    compare(cols[0].chart.details[4], "$1.50");
    // Zero-token models are left out, biggest first
    compare(cols[0].models.map(m => m.name), ["Opus 5.5", "Haiku 5.5"]);
    compare(cols[1].subtitle, "Max 5x");
    compare(cols[1].status, "expired");
    verify(!cols[1].active);
    compare(ModelUsage.accountColumns(null), []);
  }

  function test_accountColumns_unpriced() {
    var r = report();
    r.priced = false;
    var cols = ModelUsage.accountColumns(r);
    compare(cols[0].tiles[0].detail, "");
    compare(cols[0].chart.details[4], "");
  }

  function test_accountTotals() {
    var t = ModelUsage.accountTotals(report());
    compare(t.tiles.map(x => x.value), ["5.0K", "21.0K", "92.0K"]);
    compare(t.models[0].name, "Opus 5.5");
    // One account: its column already says it all
    var single = report();
    single.accounts.pop();
    compare(ModelUsage.accountTotals(single), null);
  }

  function test_activeAccountLimits() {
    var r = report();
    var l = ModelUsage.activeAccountLimits(r);
    fuzzyCompare(l.primary.percent, 0.36, 1e-9);
    fuzzyCompare(l.secondary.percent, 0.63, 1e-9);
    // The active account is used even when it is not first
    r.accounts[0].active = false;
    r.accounts[1].active = true;
    l = ModelUsage.activeAccountLimits(r);
    compare(l.primary.percent, -1);
    compare(l.secondary.percent, -1);
    compare(ModelUsage.activeAccountLimits(null).primary.percent, -1);
  }

  function test_accountLimit_codexWindows() {
    var session = ModelUsage.accountLimit({
                                            kind: "session",
                                            group: "session",
                                            model: "",
                                            percent: 93,
                                            resetAt: "2026-12-14T23:06:24+00:00",
                                            windowSeconds: 18000
                                          });
    compare(session.kind, "session");
    compare(session.durationMs, 5 * 3600000);
    fuzzyCompare(session.percent, 0.93, 1e-9);
    var odd = ModelUsage.accountLimit({
                                        kind: "window",
                                        group: "window",
                                        model: "",
                                        percent: 10,
                                        resetAt: "",
                                        windowSeconds: 3 * 86400
                                      });
    compare(odd.kind, "window");
    compare(odd.params.hours, 72);
    compare(ModelUsage.limitDurationMs(odd), 3 * 86400000);
  }

  function test_overallColumns() {
    var cols = ModelUsage.overallColumns([
                                           {
                                             id: "claude",
                                             name: "Claude Code",
                                             columns: ModelUsage.accountColumns(report())
                                           },
                                           {
                                             id: "codex",
                                             name: "Codex",
                                             columns: [
                                               {
                                                 id: "luk",
                                                 title: "luk",
                                                 subtitle: ""
                                               }
                                             ]
                                           },
                                           {
                                             id: "antigravity",
                                             name: "Antigravity",
                                             columns: [
                                               {
                                                 id: "gemini",
                                                 title: "Gemini",
                                                 subtitle: ""
                                               }
                                             ]
                                           }
                                         ]);
    compare(cols.map(c => c.id), ["claude:luk", "claude:narpwa", "codex:luk", "antigravity:gemini"]);
    compare(cols.map(c => c.subtitle), ["Claude Code · Pro", "Claude Code · Max 5x", "Codex", "Antigravity"]);
    // Everything else of a card is kept
    compare(cols[0].tiles.length, 3);
    verify(cols[0].active);
    compare(ModelUsage.overallColumns(null), []);
  }

  function test_cardLimits() {
    var weekly = {
      kind: "weekly",
      percent: 0.3,
      resetAt: "",
      params: {}
    };
    var scoped = {
      kind: "scoped",
      percent: 0.9,
      resetAt: "",
      params: {
        model: "Fable"
      }
    };
    var idle = {
      kind: "session",
      percent: 0,
      resetAt: "",
      params: {}
    };
    // Weekly is the capsule; the session comes first among the bars, even unused
    var r = ModelUsage.cardLimits([scoped, weekly, idle]);
    compare(r.hero, weekly);
    compare(r.bars.length, 2);
    compare(r.bars[0], idle);
    compare(r.bars[1], scoped);
    // Without a weekly limit the first one is the capsule
    var premium = {
      kind: "premium",
      percent: 0.2,
      resetAt: "",
      params: {}
    };
    var chat = {
      kind: "chat",
      percent: 0.1,
      resetAt: "",
      params: {}
    };
    var c = ModelUsage.cardLimits([premium, null, chat]);
    compare(c.hero, premium);
    compare(c.bars, [chat]);
    var none = ModelUsage.cardLimits(null);
    compare(none.hero, null);
    compare(none.bars, []);
  }

  function test_overallTotals() {
    var t = ModelUsage.overallTotals([
                                       {
                                         total: {
                                           today: 1000,
                                           week: 5000,
                                           month: 9000,
                                           todayCost: 1,
                                           weekCost: 5,
                                           monthCost: 90
                                         },
                                         priced: true
                                       },
                                       null,
                                       {
                                         total: {
                                           today: 500,
                                           week: 500,
                                           month: 1000,
                                           todayCost: 0.5,
                                           weekCost: 0.5,
                                           monthCost: 20
                                         },
                                         priced: true
                                       }
                                     ]);
    compare(t.tiles.map(x => x.value), ["1.5K", "5.5K", "10.0K"]);
    compare(t.tiles.map(x => x.detail), ["$1.50", "$5.50", "$110"]);
    compare(ModelUsage.overallTotals([null,
                                      {
                                        total: null
                                      }
                                     ]), null);
    compare(ModelUsage.overallTotals([
                                       {
                                         total: {
                                           today: 1
                                         },
                                         priced: false
                                       }
                                     ]).tiles[0].detail, "");
  }

  function test_providerColumn() {
    var col = ModelUsage.providerColumn({
                                          providerId: "codex",
                                          providerName: "Codex",
                                          tierLabel: "chatgpt",
                                          hasLocalStats: true,
                                          todayPrompts: 4,
                                          todaySessions: 2,
                                          todayTotalTokens: 1500,
                                          primary: {
                                            percent: 0.3,
                                            resetAt: "",
                                            kind: "weekly",
                                            params: {}
                                          },
                                          secondary: ModelUsage.emptyLimit(""),
                                          recentDays: [],
                                          todayTokensByModel: {
                                            "gpt-5": 1500
                                          }
                                        });
    compare(col.title, "Codex");
    compare(col.subtitle, "chatgpt");
    compare(col.limits.length, 1);
    compare(col.tiles.map(t => t.value), ["4", "2", "1.5K"]);
    compare(col.chart, null);
    compare(col.models.length, 1);
  }

  function test_providerColumn_noLocalStats() {
    var col = ModelUsage.providerColumn({
                                          providerId: "openrouter",
                                          hasLocalStats: false,
                                          primary: ModelUsage.emptyLimit("budget"),
                                          secondary: ModelUsage.emptyLimit(""),
                                          recentDays: [
                                            {
                                              date: "2026-12-10",
                                              messageCount: 3
                                            },
                                            {
                                              date: "2026-12-11",
                                              messageCount: 5
                                            }
                                          ]
                                        });
    compare(col.limits.length, 0);
    compare(col.tiles.length, 0);
    compare(col.chart.values, [3, 5]);
    compare(col.chart.dates[1], "2026-12-11");
  }

  function antigravityReport() {
    return JSON.stringify({
                            status: "SUCCESS",
                            command: {
                              name: "usage",
                              data: {
                                groups: [
                                  {
                                    name: "Gemini Models",
                                    buckets: [
                                      {
                                        id: "gemini-weekly",
                                        window: "weekly",
                                        remaining_fraction: 0.56,
                                        reset_time: "2026-12-19T22:59:47Z"
                                      },
                                      {
                                        id: "gemini-5h",
                                        window: "5h",
                                        remaining_fraction: 0.82,
                                        reset_time: "2026-12-14T22:10:13Z"
                                      }
                                    ]
                                  },
                                  {
                                    name: "Claude and GPT models",
                                    buckets: [
                                      {
                                        id: "3p-weekly",
                                        window: "weekly",
                                        remaining_fraction: 1
                                      },
                                      {
                                        id: "3p-5h",
                                        window: "5h",
                                        remaining_fraction: 1
                                      }
                                    ]
                                  }
                                ]
                              }
                            }
                          });
  }

  function test_parseAntigravityUsage() {
    var u = ModelUsage.parseAntigravityUsage(antigravityReport());
    compare(u.groups.map(g => g.id), ["gemini", "3p"]);
    compare(u.groups.map(g => g.name), ["Gemini", "Claude and GPT"]);
    var gemini = u.groups[0].limits;
    compare(gemini.map(l => l.kind), ["weekly", "session"]);
    fuzzyCompare(gemini[0].percent, 0.44, 1e-9);
    compare(gemini[0].resetAt, "2026-12-19T22:59:47.000Z");
    // Untouched quota has no reset time
    compare(u.groups[1].limits[0].percent, 0);
    compare(u.groups[1].limits[0].resetAt, "");
    compare(ModelUsage.parseAntigravityUsage("not json"), null);
    compare(ModelUsage.parseAntigravityUsage("{\"status\":\"ERROR\"}"), null);
  }

  function test_antigravityColumnsAndBar() {
    var u = ModelUsage.parseAntigravityUsage(antigravityReport());
    var cols = ModelUsage.antigravityColumns(u, 1234);
    compare(cols.map(c => c.title), ["Gemini", "Claude and GPT"]);
    compare(cols[0].limits.length, 2);
    compare(cols[0].fetchedAtMs, 1234);
    compare(cols[0].tiles, []);
    compare(ModelUsage.antigravityColumns(null, 0), []);
    // The bar follows the group with the least weekly quota left
    var bar = ModelUsage.antigravityBarLimits(u);
    fuzzyCompare(bar.primary.percent, 0.44, 1e-9);
    compare(bar.secondary.kind, "session");
    compare(ModelUsage.antigravityBarLimits(null).primary.percent, -1);
  }

  function test_parseCopilotUsage_paid() {
    var r = ModelUsage.parseCopilotUsage({
                                           copilot_plan: "individual",
                                           quota_reset_date: "2026-02-01",
                                           quota_snapshots: {
                                             premium_interactions: {
                                               percent_remaining: 75
                                             },
                                             chat: {
                                               percent_remaining: 100
                                             }
                                           }
                                         });
    compare(r.tier, "Individual");
    fuzzyCompare(r.primary.percent, 0.25, 1e-9);
    compare(r.primary.kind, "premium");
    compare(r.primary.params.percent, 25);
    compare(r.secondary.percent, 0);
    verify(r.primary.resetAt !== "");
  }

  function test_parseCopilotUsage_free() {
    var r = ModelUsage.parseCopilotUsage({
                                           limited_user_quotas: {
                                             chat: 40,
                                             completions: 1000
                                           },
                                           monthly_quotas: {
                                             chat: 50,
                                             completions: 2000
                                           }
                                         });
    fuzzyCompare(r.primary.percent, 0.2, 1e-9);
    compare(r.primary.kind, "chat-count");
    compare(r.primary.params.used, 10);
    compare(r.secondary.kind, "completions-count");
    fuzzyCompare(r.secondary.percent, 0.5, 1e-9);
  }

  function test_parseOpenRouterKey() {
    var withLimit = ModelUsage.parseOpenRouterKey({
                                                    usage_weekly: 5,
                                                    limit: 20,
                                                    is_free_tier: false
                                                  });
    fuzzyCompare(withLimit.primary.percent, 0.25, 1e-9);
    compare(withLimit.primary.kind, "spending");
    compare(withLimit.primary.params.limit, "20.00");
    verify(!withLimit.freeTier);

    var budget = ModelUsage.parseOpenRouterKey({
                                                 usage_weekly: 3,
                                                 limit_remaining: 1
                                               });
    compare(budget.primary.kind, "budget");
    fuzzyCompare(budget.primary.percent, 0.75, 1e-9);

    var none = ModelUsage.parseOpenRouterKey({
                                               is_free_tier: true
                                             });
    compare(none.primary.kind, "no-limit");
    compare(none.primary.percent, 0);
    verify(none.freeTier);
  }

  function test_aggregateOpenRouterActivity() {
    var days = ["2026-01-01", "2026-01-02"];
    var r = ModelUsage.aggregateOpenRouterActivity(days, {
                                                     "2026-01-01": [
                                                       {
                                                         model: "a",
                                                         requests: 2,
                                                         prompt_tokens: 10,
                                                         completion_tokens: 5
                                                       }
                                                     ],
                                                     "2026-01-02": [
                                                       {
                                                         model: "a",
                                                         requests: 1,
                                                         prompt_tokens: 1,
                                                         completion_tokens: 1
                                                       },
                                                       {
                                                         model: "b",
                                                         requests: 3,
                                                         prompt_tokens: 4,
                                                         completion_tokens: 0
                                                       }
                                                     ]
                                                   });
    compare(r.recentDays.length, 2);
    compare(r.recentDays[0].messageCount, 2);
    compare(r.todayPrompts, 4);
    compare(r.todayTotalTokens, 6);
    compare(r.todayTokensByModel["b"], 4);
    compare(r.modelUsage["a"].inputTokens, 11);
  }

  function test_resolveApiKey() {
    compare(ModelUsage.resolveApiKey(["", "env2"], "cfg"), "env2");
    compare(ModelUsage.resolveApiKey(["", ""], "cfg"), "cfg");
    compare(ModelUsage.resolveApiKey([], ""), "");
  }

  function test_barText() {
    var p = {
      todayPrompts: 12,
      todayTotalTokens: 3400,
      primary: {
        percent: 0.4
      },
      secondary: {
        percent: 0.05
      },
      statusText: ""
    };
    compare(ModelUsage.barText(p, "prompts"), "12");
    compare(ModelUsage.barText(p, "tokens"), "3.4K");
    compare(ModelUsage.barText(p, "usage"), "40%·5%");
    compare(ModelUsage.barText({
                                 primary: {
                                   percent: -1
                                 },
                                 secondary: {
                                   percent: -1
                                 },
                                 statusText: "Token expired"
                               }, "usage"), "Token expired");
    compare(ModelUsage.barText({
                                 primary: {
                                   percent: -1
                                 },
                                 statusText: ""
                               }, "usage"), "—");
    compare(ModelUsage.barText(null, "prompts"), "—");
  }

  function test_barText_rollsOverPastResets() {
    var p = {
      primary: {
        percent: 0.4,
        resetAt: new Date(now + day).toISOString(),
        kind: "weekly"
      },
      secondary: {
        percent: 1,
        resetAt: new Date(now - 60000).toISOString(),
        kind: "session"
      },
      statusText: ""
    };
    compare(ModelUsage.barText(p, "usage", now), "40%·0%");
    // Without a clock the snapshot is shown as is
    compare(ModelUsage.barText(p, "usage"), "40%·100%");
  }

  function test_clampIndex() {
    compare(ModelUsage.clampIndex(2, 3), 2);
    compare(ModelUsage.clampIndex(3, 3), 0);
    compare(ModelUsage.clampIndex(1, 0), 0);
  }

  function test_gridColumns_data() {
    return [
          {
            tag: "wide fits all",
            width: 640,
            count: 2,
            cols: 2
          },
          {
            tag: "narrow wraps",
            width: 420,
            count: 2,
            cols: 1
          },
          {
            tag: "never more than cards",
            width: 2000,
            count: 2,
            cols: 2
          },
          {
            tag: "no cards",
            width: 500,
            count: 0,
            cols: 1
          },
          {
            tag: "unknown width",
            width: 0,
            count: 3,
            cols: 1
          },
          {
            tag: "exact fit",
            width: 2 * 260 + 12,
            count: 3,
            cols: 2
          }
        ];
  }

  function test_gridColumns(data) {
    compare(ModelUsage.gridColumns(data.width, data.count, 260, 12), data.cols);
  }

  function test_entriesSorted() {
    compare(ModelUsage.entries({
                                 b: 1,
                                 a: 2
                               }), [
              {
                key: "a",
                value: 2
              },
              {
                key: "b",
                value: 1
              }
            ]);
    compare(ModelUsage.entries(null), []);
  }

  function test_settingsFromPlugin() {
    var s = ModelUsage.settingsFromPlugin({
                                            providers: {
                                              claude: {
                                                enabled: true
                                              },
                                              codex: {
                                                enabled: true
                                              },
                                              zen: {
                                                enabled: false,
                                                apiKey: "zk"
                                              },
                                              openrouter: {
                                                apiKey: "ok"
                                              }
                                            },
                                            refreshIntervalSec: 1000
                                          });
    verify(s.enabled.claude);
    verify(s.enabled.codex);
    verify(!s.enabled.antigravity);
    compare(s.refreshIntervalSec, 300);
    compare(s.zenApiKey, "zk");
    compare(s.openrouterApiKey, "ok");
    compare(ModelUsage.settingsFromPlugin(null).refreshIntervalSec, 30);
  }

  function test_widgetFromPlugin() {
    compare(ModelUsage.widgetFromPlugin({
                                          barDisplayMode: "cycle",
                                          barCycleIntervalSec: 10,
                                          barMetric: "usage"
                                        }), {
              id: "ModelUsage",
              displayMode: "cycle",
              cycleIntervalSec: 10,
              metric: "usage"
            });
    compare(ModelUsage.widgetFromPlugin({
                                          barMetric: "bogus",
                                          barCycleIntervalSec: 0
                                        }), {
              id: "ModelUsage",
              displayMode: "active",
              cycleIntervalSec: 5,
              metric: "prompts"
            });
  }

  function test_migrateBarWidgets() {
    var sections = {
      left: [
        {
          id: "Clock"
        },
        {
          id: "plugin:model-usage"
        }
      ],
      center: [],
      right: [
        {
          id: "Tray"
        }
      ]
    };
    var r = ModelUsage.migrateBarWidgets(sections, {
                                           barMetric: "tokens"
                                         });
    compare(r.left[0].id, "Clock");
    compare(r.left[1].id, "ModelUsage");
    compare(r.left[1].metric, "tokens");
    compare(r.right[0].id, "Tray");
    compare(ModelUsage.migrateBarWidgets({
                                           left: [
                                             {
                                               id: "Clock"
                                             }
                                           ]
                                         }, {}), null);
  }

  // Regression: a bar that already had the native widget ended up with two of them
  function test_migrateBarWidgets_keepsExistingNative() {
    var r = ModelUsage.migrateBarWidgets({
                                           left: [
                                             {
                                               id: "plugin:model-usage"
                                             },
                                             {
                                               id: "ModelUsage",
                                               metric: "usage"
                                             }
                                           ],
                                           right: []
                                         }, {
                                           barMetric: "tokens"
                                         });
    compare(r.left.length, 1);
    compare(r.left[0].metric, "usage");
  }

  function test_migrateBarWidgets_onlyOneReplacement() {
    var r = ModelUsage.migrateBarWidgets({
                                           left: [
                                             {
                                               id: "plugin:model-usage"
                                             }
                                           ],
                                           right: [
                                             {
                                               id: "plugin:model-usage"
                                             }
                                           ]
                                         }, {});
    compare(r.left.length, 1);
    compare(r.left[0].id, "ModelUsage");
    compare(r.right.length, 0);
    compare(ModelUsage.migrateBarWidgets(null, {}), null);
  }
}
