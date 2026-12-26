import QtQuick
import QtTest
import "../Helpers/BatteryLiquid.js" as BatteryLiquid

TestCase {
  name: "BatteryLiquid"

  function test_fillFraction_data() {
    return [
          {
            "percent": 0,
            "ready": true,
            "expected": 0
          },
          {
            "percent": 50,
            "ready": true,
            "expected": 0.5
          },
          {
            "percent": 100,
            "ready": true,
            "expected": 1
          },
          {
            "percent": 140,
            "ready": true,
            "expected": 1
          },
          {
            "percent": -5,
            "ready": true,
            "expected": 0
          },
          {
            "percent": 80,
            "ready": false,
            "expected": 0
          },
          {
            "percent": NaN,
            "ready": true,
            "expected": 0
          }
        ];
  }

  function test_fillFraction(data) {
    fuzzyCompare(BatteryLiquid.fillFraction(data.percent, data.ready), data.expected, 1e-9);
  }

  function test_liquidColorRole_data() {
    return [
          {
            "ready": true,
            "low": false,
            "critical": false,
            "expected": "primary"
          },
          {
            "ready": true,
            "low": true,
            "critical": false,
            "expected": "error"
          },
          {
            "ready": true,
            "low": false,
            "critical": true,
            "expected": "error"
          },
          {
            "ready": false,
            "low": true,
            "critical": true,
            "expected": "primary"
          }
        ];
  }

  function test_liquidColorRole(data) {
    compare(BatteryLiquid.liquidColorRole(data.ready, data.low, data.critical), data.expected);
  }

  function test_waveItemY_emptyHidesWaveBelowContainer() {
    var a = BatteryLiquid.waveAmplitude(28, 40);
    // crest of the wave (top of the item) must sit at or below the container bottom
    verify(BatteryLiquid.waveItemY(0, 40, a) >= 40);
  }

  function test_waveItemY_fullCoversContainer() {
    var a = BatteryLiquid.waveAmplitude(28, 40);
    var y = BatteryLiquid.waveItemY(1, 40, a);
    // the lowest point of the surface (item y + 2 * amplitude) is at or above the container top
    verify(y + 2 * a <= 0 + 1e-9);
  }

  function test_waveItemY_risesWithCharge() {
    var a = BatteryLiquid.waveAmplitude(28, 40);
    verify(BatteryLiquid.waveItemY(0.8, 40, a) < BatteryLiquid.waveItemY(0.2, 40, a));
  }

  function test_markerY_matchesTheLiquidSurface() {
    var a = BatteryLiquid.waveAmplitude(54, 112);
    // A marker sits where the wave's resting surface would be at that level
    fuzzyCompare(BatteryLiquid.markerY(40, 112, a), BatteryLiquid.waveItemY(0.4, 112, a) + BatteryLiquid.surfaceOffset(a), 0.001);
    verify(BatteryLiquid.markerY(80, 112, a) < BatteryLiquid.markerY(20, 112, a));
  }

  function test_markerY_staysInsideTheContainer() {
    var a = BatteryLiquid.waveAmplitude(54, 112);
    compare(BatteryLiquid.markerY(0, 112, a), 112);
    compare(BatteryLiquid.markerY(100, 112, a), 0);
    compare(BatteryLiquid.markerY(-20, 112, a), 112);
    compare(BatteryLiquid.markerY(150, 112, a), 0);
    // Near the top it is not snapped to full like the liquid is
    verify(BatteryLiquid.markerY(97, 112, a) > 0);
  }

  function test_markerY_keepsTheRingVisibleAtTheEnds() {
    // Regression: a pace of 0 (the last day of a weekly limit) put the ring at the very
    // bottom, where the capsule closes to a point and the ring shrank to nothing
    var a = BatteryLiquid.waveAmplitude(54, 112);
    var bottom = BatteryLiquid.markerY(0, 112, a, 27);
    var top = BatteryLiquid.markerY(100, 112, a, 27);
    fuzzyCompare(BatteryLiquid.markerRing(bottom, 54, 112, 27).rx, 27 * 0.6, 0.001);
    fuzzyCompare(BatteryLiquid.markerRing(top, 54, 112, 27).rx, 27 * 0.6, 0.001);
    fuzzyCompare(top, 112 - bottom, 0.001);
    // Levels on the straight part are not moved
    compare(BatteryLiquid.markerY(50, 112, a, 27), BatteryLiquid.markerY(50, 112, a));
  }

  function test_markerEndMargin_scalesWithTheRadius() {
    compare(BatteryLiquid.markerEndMargin(0), 0);
    compare(BatteryLiquid.markerEndMargin(undefined), 0);
    fuzzyCompare(BatteryLiquid.markerEndMargin(27), 27 * 0.2, 0.001);
  }

  function test_wallInset_followsTheRoundedEnds() {
    // 54x112 capsule, radius 27: straight sides between y 27 and 85
    compare(BatteryLiquid.wallInset(56, 54, 112, 27), 0);
    compare(BatteryLiquid.wallInset(27, 54, 112, 27), 0);
    compare(BatteryLiquid.wallInset(0, 54, 112, 27), 27);
    compare(BatteryLiquid.wallInset(112, 54, 112, 27), 27);
    fuzzyCompare(BatteryLiquid.wallInset(10, 54, 112, 27), 27 - Math.sqrt(27 * 27 - 17 * 17), 0.001);
    compare(BatteryLiquid.wallInset(10, 54, 112, 27), BatteryLiquid.wallInset(102, 54, 112, 27));
    // Outside the container it is clamped to the ends
    compare(BatteryLiquid.wallInset(-5, 54, 112, 27), 27);
  }

  function test_markerRing_spansWallToWall() {
    // Straight part of a 54x112 capsule: the full width, centred
    var r = BatteryLiquid.markerRing(56, 54, 112, 27);
    compare(r.cx, 27);
    compare(r.rx, 27);
    fuzzyCompare(r.ry, 27 * 0.28, 0.001);
  }

  function test_markerRing_shrinksThroughTheRoundedEnds() {
    var mid = BatteryLiquid.markerRing(56, 54, 112, 27);
    var low = BatteryLiquid.markerRing(100, 54, 112, 27);
    verify(low.rx < mid.rx && low.ry < mid.ry);
    fuzzyCompare(low.rx, 27 - BatteryLiquid.wallInset(100, 54, 112, 27), 0.001);
    compare(BatteryLiquid.markerRing(112, 54, 112, 27).rx, 0);
  }

  function test_markerSubmerged_underTheLiquidOnly() {
    verify(BatteryLiquid.markerSubmerged(30, 60, true));
    verify(!BatteryLiquid.markerSubmerged(70, 60, true));
    verify(!BatteryLiquid.markerSubmerged(60, 60, true));
    // No liquid drawn yet: the marker is on the empty container
    verify(!BatteryLiquid.markerSubmerged(30, 60, false));
  }

  function test_waveAmplitude_ignoresContainerLength() {
    // a taller container must not get taller waves
    compare(BatteryLiquid.waveAmplitude(28, 46), BatteryLiquid.waveAmplitude(28, 90));
    verify(BatteryLiquid.waveAmplitude(28, 90) < 2);
  }

  function test_waveAmplitude_hasMinimum() {
    compare(BatteryLiquid.waveAmplitude(10, 10), 1.2);
    verify(BatteryLiquid.waveAmplitude(100, 100) > 1.2);
  }

  function test_wavePolygon_loopsSeamlesslyAfterOneWavelength() {
    var pts = BatteryLiquid.wavePolygon(30, 2, 2, 60, 0, 16);
    // 2 periods * 16 steps + 1 surface points, plus the two bottom corners
    compare(pts.length, 33 + 2);
    // the surface at x and x + wavelength is identical
    fuzzyCompare(pts[0].y, pts[16].y, 1e-9);
    fuzzyCompare(pts[5].y, pts[21].y, 1e-9);
  }

  function test_wavePolygon_closesAlongTheBottom() {
    var pts = BatteryLiquid.wavePolygon(30, 2, 2, 60, 0);
    var n = pts.length;
    compare(pts[n - 2].x, 60);
    compare(pts[n - 2].y, 60);
    compare(pts[n - 1].x, 0);
    compare(pts[n - 1].y, 60);
  }

  function test_wavePolygon_surfaceStaysWithinAmplitude() {
    var pts = BatteryLiquid.wavePolygon(30, 2, 3, 60, 1.2);
    for (var i = 0; i < pts.length - 2; i++) {
      verify(pts[i].y >= -1e-9 && pts[i].y <= 6 + 1e-9);
    }
  }

  function test_containerLength() {
    compare(BatteryLiquid.containerLength(28), 90);
    compare(BatteryLiquid.containerLength(28, 1), 28);
  }

  function test_migrateDisplayMode_convertsIconAlways() {
    var sections = {
      "left": [
        {
          "id": "Clock"
        }
      ],
      "right": [
        {
          "id": "Battery",
          "displayMode": "icon-always",
          "hideIfIdle": false
        }
      ]
    };
    var migrated = BatteryLiquid.migrateDisplayMode(sections);
    compare(migrated.right[0].displayMode, "liquid");
    compare(migrated.right[0].hideIfIdle, false);
    compare(migrated.left[0].id, "Clock");
    // input is left untouched
    compare(sections.right[0].displayMode, "icon-always");
  }

  function test_migrateDisplayMode_leavesOtherModesAlone() {
    compare(BatteryLiquid.migrateDisplayMode({
                                               "right": [
                                                 {
                                                   "id": "Battery",
                                                   "displayMode": "graphic"
                                                 },
                                                 {
                                                   "id": "Volume",
                                                   "displayMode": "icon-always"
                                                 }
                                               ]
                                             }), null);
    compare(BatteryLiquid.migrateDisplayMode(null), null);
    compare(BatteryLiquid.migrateDisplayMode({
                                               "left": []
                                             }), null);
  }

  function test_migrateDisplayMode_acceptsArrayLikeLists() {
    // lists read from the settings file are not always real Arrays
    var list = {
      "length": 2,
      "0": {
        "id": "Clock"
      },
      "1": {
        "id": "Battery",
        "displayMode": "icon-always"
      }
    };
    var migrated = BatteryLiquid.migrateDisplayMode({
                                                      "right": list
                                                    });
    compare(migrated.right.length, 2);
    compare(migrated.right[1].displayMode, "liquid");
    compare(migrated.right[0].id, "Clock");
  }

  // rand stub: always returns the given value
  function constant(v) {
    return function () {
      return v;
    };
  }

  function test_bubbleSpec_staysInsideTheContainer_data() {
    return [
          {
            "r": 0
          },
          {
            "r": 0.5
          },
          {
            "r": 0.999
          }
        ];
  }

  function test_bubbleSpec_staysInsideTheContainer(data) {
    var spec = BatteryLiquid.bubbleSpec(constant(data.r), 28, 30);
    verify(spec.size >= 1.5);
    verify(spec.x - spec.size / 2 >= 0);
    verify(spec.x + spec.size / 2 <= 28);
    verify(spec.wobble <= 2.5);
  }

  function test_bubbleSpec_restsBetweenRises() {
    var spec = BatteryLiquid.bubbleSpec(constant(0), 28, 30);
    verify(spec.rest >= 1500);
    verify(spec.duration >= 2800);
  }

  function test_bubbleSpec_variesWithTheRandomSource() {
    var a = BatteryLiquid.bubbleSpec(constant(0.1), 28, 30);
    var b = BatteryLiquid.bubbleSpec(constant(0.9), 28, 30);
    verify(a.size < b.size);
    verify(a.duration < b.duration);
  }

  function test_bubbleSpec_narrowContainerDoesNotGoNegative() {
    var spec = BatteryLiquid.bubbleSpec(constant(0.7), 2, 30);
    verify(isFinite(spec.x));
    verify(spec.wobble >= 0);
  }

  function test_bubblePosition_risesThroughTheWholeContainer() {
    var spec = {
      "size": 4,
      "x": 10,
      "wobble": 2,
      "cycles": 1,
      "duration": 3000,
      "rest": 5000
    };
    var start = BatteryLiquid.bubblePosition(spec, 0, 30);
    var end = BatteryLiquid.bubblePosition(spec, 1, 30);
    fuzzyCompare(start.y, 32, 1e-9);
    fuzzyCompare(end.y, -2, 1e-9);
    var mid = BatteryLiquid.bubblePosition(spec, 0.5, 30);
    verify(mid.y < start.y && mid.y > end.y);
    // wobble keeps the bubble within its range
    verify(Math.abs(mid.x - 10) <= 2 + 1e-9);
  }

  function test_bubbleOpacity_fadesInAndOutAndIsFaint() {
    compare(BatteryLiquid.bubbleOpacity(0, 0.3), 0);
    compare(BatteryLiquid.bubbleOpacity(1, 0.3), 0);
    fuzzyCompare(BatteryLiquid.bubbleOpacity(0.5, 0.3), 0.3, 1e-9);
    verify(BatteryLiquid.bubbleOpacity(0.05, 0.3) < 0.3);
    verify(BatteryLiquid.bubbleOpacity(0.95, 0.3) < 0.3);
  }

  // Regression: at a low charge the liquid is a few pixels tall, and bubbles sized and
  // clipped by it could not be seen at all
  function test_bubbleSpec_isSizedByTheContainerNotTheLiquid() {
    var spec = BatteryLiquid.bubbleSpec(constant(0.5), 28, 30);
    verify(spec.size > 3, spec.size);
  }

  function test_bubbleAbove_insideAcrossAndAboveTheSurface() {
    // surface line at y=20, waves 2 px either side
    compare(BatteryLiquid.bubbleAbove(25, 20, 2), 0);
    compare(BatteryLiquid.bubbleAbove(22, 20, 2), 0);
    fuzzyCompare(BatteryLiquid.bubbleAbove(20, 20, 2), 0.5, 1e-9);
    compare(BatteryLiquid.bubbleAbove(18, 20, 2), 1);
    compare(BatteryLiquid.bubbleAbove(5, 20, 2), 1);
  }

  function test_bubbleAbove_tinyAmplitudeStillBlends() {
    fuzzyCompare(BatteryLiquid.bubbleAbove(20, 20, 0), 0.5, 1e-9);
  }

  function test_bubbleAbove_lowChargeBubbleSpendsMostOfItsRiseAbove() {
    var spec = {
      "size": 4,
      "x": 10,
      "wobble": 0,
      "cycles": 1,
      "duration": 3000,
      "rest": 5000
    };
    // 10% charge: surface near the bottom of a 30 px container
    var above = 0;
    for (var i = 0; i <= 10; i++)
      above += BatteryLiquid.bubbleAbove(BatteryLiquid.bubblePosition(spec, i / 10, 30).y, 27, 1.5);
    verify(above / 11 > 0.7, above / 11);
  }

  function test_bubblePeakOpacity_strongerAboveTheLiquid() {
    fuzzyCompare(BatteryLiquid.bubblePeakOpacity(0), 0.4, 1e-9);
    fuzzyCompare(BatteryLiquid.bubblePeakOpacity(1), 0.85, 1e-9);
    verify(BatteryLiquid.bubblePeakOpacity(0.5) > 0.4 && BatteryLiquid.bubblePeakOpacity(0.5) < 0.85);
  }

  function test_wavesStepped() {
    verify(BatteryLiquid.wavesStepped(23));
    verify(!BatteryLiquid.wavesStepped(120));
    verify(!BatteryLiquid.wavesStepped(0));
  }

  function test_advancePhase() {
    fuzzyCompare(BatteryLiquid.advancePhase(0, 100, 5000), 0.02, 1e-9);
    fuzzyCompare(BatteryLiquid.advancePhase(0.99, 100, 5000), 0.01, 1e-9);
    compare(BatteryLiquid.advancePhase(0.5, 100, 0), 0.5);
    let phase = 0;
    for (let i = 0; i < 50; i++)
      phase = BatteryLiquid.advancePhase(phase, 100, 5000);
    verify(phase < 1e-9 || phase > 1 - 1e-9);
  }
}
