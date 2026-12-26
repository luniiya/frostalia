import QtQuick
import QtTest
import "../Helpers/AnimatedWallpaper.js" as AnimatedWallpaper

TestCase {
  name: "AnimatedWallpaper"

  function test_evenSides() {
    compare(AnimatedWallpaper.even(2256), 2256);
    compare(AnimatedWallpaper.even(1503), 1504);
    compare(AnimatedWallpaper.even(1503.2), 1504);
    compare(AnimatedWallpaper.even(0), 2);
  }

  function test_commandQuotesPaths() {
    const c = AnimatedWallpaper.convertCommand("/w/it's a.gif", "/c/k.mp4", 1921, 1080);
    verify(c.indexOf("'/w/it'\\''s a.gif'") !== -1);
    verify(c.indexOf("scale=1922:1080:") !== -1);
    verify(c.indexOf("crop=1922:1080,") !== -1);
  }

  function test_commandWritesThenMoves() {
    const c = AnimatedWallpaper.convertCommand("/w/a.gif", "/c/k.mp4", 100, 100);
    verify(c.endsWith("'/c/k.tmp.mp4' && mv -f '/c/k.tmp.mp4' '/c/k.mp4'"));
  }

  function test_commandRunsNiced() {
    verify(AnimatedWallpaper.convertCommand("/w/a.gif", "/c/k.mp4", 100, 100).indexOf("nice -n 19 ffmpeg") !== -1);
  }

  function test_withVideoAddsAndKeepsOnlyUsed() {
    const before = {
      "/s/old.jpg": "/s/old.mp4",
      "/s/out.jpg": "/s/out.mp4"
    };
    const after = AnimatedWallpaper.withVideo(before, "/s/in.jpg", "/s/in.mp4", ["/s/out.jpg", "/s/in.jpg"]);
    compare(Object.keys(after).sort(), ["/s/in.jpg", "/s/out.jpg"]);
    compare(after["/s/in.jpg"], "/s/in.mp4");
    compare(Object.keys(before).length, 2);
  }

  function test_withVideoFromNothing() {
    compare(AnimatedWallpaper.withVideo(null, "a", "b", null)["a"], "b");
  }
}
