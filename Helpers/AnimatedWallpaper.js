.pragma library

// Animated (GIF) wallpapers for the shell's own renderer (Tests/tst_animatedwallpaper.qml).
//
// A GIF is turned once into an H.264 video cut to the screen, which plays with a fraction
// of the memory and CPU of decoding every GIF frame at full size: Qt's AnimatedImage keeps
// up to 8 bytes a pixel for each of them. ffmpeg streams it, so memory stays flat.

function quote(s) {
  return "'" + String(s).replace(/'/g, "'\\''") + "'";
}

// H.264 with yuv420p needs even sides
function even(n) {
  return Math.max(2, Math.ceil(n / 2) * 2);
}

// Short loops are repeated to about this long, so the player seeks back less often
var loopSeconds = 20;

// Make `output` (.mp4) from `input`, filling width x height. Written next to it and moved
// into place, so a half-written file is never a cache hit. Transparency goes on black.
function convertCommand(input, output, width, height) {
  var src = quote(input);
  var tmp = quote(String(output).replace(/\.mp4$/, ".tmp.mp4"));
  var size = even(width) + ":" + even(height);
  return "d=$(ffprobe -v error -show_entries format=duration -of csv=p=0 " + src + "); " //
      + "n=$(awk -v d=\"$d\" 'BEGIN { print (d > 0 && d < " + loopSeconds + ") ? int(" + loopSeconds + " / d) : 0 }'); " //
      + "nice -n 19 ffmpeg -v error -nostdin -y -stream_loop \"$n\" -i " + src //
      + " -vf 'format=gbrap,premultiply=inplace=1,scale=" + size + ":force_original_aspect_ratio=increase:flags=lanczos:out_color_matrix=bt709:out_range=tv,crop=" + size + ",format=yuv420p'" //
      + " -fps_mode vfr -an -c:v libx264 -preset veryfast -crf 20 -colorspace bt709 -color_primaries bt709 -color_trc bt709 -movflags +faststart " + tmp //
      + " && mv -f " + tmp + " " + quote(output);
}

// `videos` ({ still picture: video }) with one more, keeping only the stills in `inUse`
function withVideo(videos, still, video, inUse) {
  var out = {};
  for (var key in videos || {}) {
    if ((inUse || []).indexOf(key) !== -1)
      out[key] = videos[key];
  }
  out[still] = video;
  return out;
}
