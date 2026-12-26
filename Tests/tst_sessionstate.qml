import QtQuick
import QtTest
import "../Helpers/SessionState.js" as SessionLogic
import "../Plugins/timer/TimerLogic.js" as TimerLogic

TestCase {
  name: "SessionState"

  readonly property real now: 1800000000000
  readonly property int nowSeconds: 1800000000

  function timer(changes) {
    return Object.assign({
                           timerMode: "stopwatch",
                           cdRunning: false,
                           cdStartTimestamp: 0,
                           cdTotalSeconds: 0,
                           cdRemainingSeconds: 0,
                           cdSoundPlaying: false,
                           swRunning: false,
                           swStartTimestamp: 0,
                           swPausedAt: 0,
                           swElapsedSeconds: 0,
                           pmState: null
                         }, changes);
  }

  function after(state, seconds) {
    return TimerLogic.restore(TimerLogic.snapshot(state), now + seconds * 1000);
  }

  function test_parse_survives_missing_and_broken_files() {
    compare(SessionLogic.parse(""), {});
    compare(SessionLogic.parse(undefined), {});
    compare(SessionLogic.parse("{oops"), {});
    compare(SessionLogic.parse("[1]"), {});
    compare(SessionLogic.parse("{\"a\":1}").a, 1);
  }

  function test_withValue_sets_and_removes_without_touching_the_original() {
    const before = {
      "a": 1
    };
    compare(SessionLogic.withValue(before, "b", 2).b, 2);
    compare(Object.keys(SessionLogic.withValue(before, "a", null)).length, 0);
    compare(before.a, 1);
  }

  function test_keepAwake() {
    compare(SessionLogic.keepAwake(false, null, now), null);
    compare(SessionLogic.restoreKeepAwake(null, now), null);
    compare(SessionLogic.restoreKeepAwake(SessionLogic.keepAwake(true, null, now), now + 9e9).timeout, null);
    const timed = SessionLogic.keepAwake(true, 600, now);
    compare(SessionLogic.restoreKeepAwake(timed, now + 60000).timeout, 540);
    compare(SessionLogic.restoreKeepAwake(timed, now + 600000), null);
  }

  function test_running_countdown_goes_on() {
    const state = timer({
                          timerMode: "countdown",
                          cdRunning: true,
                          cdStartTimestamp: nowSeconds - 100,
                          cdTotalSeconds: 300,
                          cdRemainingSeconds: 200
                        });
    const back = after(state, 20);
    compare(back.timerMode, "countdown");
    verify(back.cdRunning);
    compare(back.cdTotalSeconds, 300);
    compare(back.cdRemainingSeconds, 180);
    // Ended while the shell was away: still running at 0, so the next tick rings
    const ended = after(state, 1000);
    verify(ended.cdRunning);
    compare(ended.cdRemainingSeconds, 0);
  }

  function test_ringing_countdown_rings_again() {
    const back = after(timer({
                               timerMode: "countdown",
                               cdTotalSeconds: 60,
                               cdSoundPlaying: true
                             }), 5);
    verify(back.cdRunning);
    compare(back.cdStartTimestamp + back.cdTotalSeconds, nowSeconds + 5);
  }

  function test_paused_timers_stay_put() {
    const back = after(timer({
                               cdRemainingSeconds: 90,
                               cdTotalSeconds: 300,
                               swElapsedSeconds: 42,
                               swPausedAt: 42,
                               pmState: {
                                 phase: "break",
                                 running: false,
                                 remainingMs: 5000,
                                 deadline: 0
                               }
                             }), 500);
    verify(!back.cdRunning);
    compare(back.cdRemainingSeconds, 90);
    verify(!back.swRunning);
    compare(back.swElapsedSeconds, 42);
    compare(back.pmState.phase, "break");
    verify(!back.pmState.running);
    compare(back.pmState.remainingMs, 5000);
  }

  function test_running_stopwatch_and_pomodoro_go_on() {
    const back = after(timer({
                               swRunning: true,
                               swStartTimestamp: nowSeconds - 10,
                               swPausedAt: 30,
                               swElapsedSeconds: 40,
                               pmState: {
                                 phase: "work",
                                 running: true,
                                 remainingMs: 60000,
                                 deadline: now + 60000
                               }
                             }), 15);
    verify(back.swRunning);
    compare(back.swElapsedSeconds, 55);
    verify(back.pmState.running);
    compare(back.pmState.deadline, now + 60000);
    compare(back.pmState.remainingMs, 45000);
  }

  function test_snapshot_does_not_change_while_ticking() {
    const state = timer({
                          swRunning: true,
                          swStartTimestamp: nowSeconds,
                          swElapsedSeconds: 1
                        });
    const first = TimerLogic.snapshot(state);
    state.swElapsedSeconds = 2;
    compare(TimerLogic.snapshot(state), first);
  }

  function test_nothing_saved() {
    compare(TimerLogic.restore(null, now), null);
    compare(TimerLogic.restore("{oops", now), null);
  }
}
