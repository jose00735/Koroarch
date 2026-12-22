//! The clip studio: records an emulator with its sound, finds where the intro starts and ends, repairs its motion
//! and makes the final clip. Runs as `koroarch.exe --studio <command> key=value...`, called by `Intro.ps1`,
//! and reports progress as `@@{json}` lines. All of it happens on this PC.

use std::collections::BTreeMap;
use std::fmt::Write as _;
use std::io::{BufRead, BufReader, Read, Write};
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Stdio};

use serde_json::{Value, json};

type Res<T> = Result<T, String>;
/// Size of the small grey pictures used to study motion.
const SW: usize = 160;
const SH: usize = 120;
const SRC: f64 = 60.0;

fn send(v: &Value) {
    println!("@@{v}");
    let _ = std::io::stdout().flush();
}
fn step(text: &str, percent: f64) {
    send(&json!({"type":"step","text":text,"percent":percent.clamp(0.0, 100.0) as u32}));
}

pub struct Args(BTreeMap<String, String>);
impl Args {
    pub fn parse(items: impl Iterator<Item = String>) -> Self {
        Args(items.filter_map(|a| a.split_once('=').map(|(k, v)| (k.to_owned(), v.to_owned()))).collect())
    }
    fn text(&self, k: &str) -> &str {
        self.0.get(k).map_or("", String::as_str)
    }
    fn need(&self, k: &str) -> Res<&str> {
        self.0.get(k).filter(|v| !v.is_empty()).map(String::as_str).ok_or_else(|| format!("Missing setting: {k}"))
    }
    fn num(&self, k: &str, or: f64) -> f64 {
        self.text(k).parse().unwrap_or(or)
    }
}

fn program(path: &str) -> Command {
    let mut c = Command::new(path);
    #[cfg(windows)]
    {
        use std::os::windows::process::CommandExt;
        c.creation_flags(0x0800_0000); // no console window
    }
    c.stdin(Stdio::null());
    c
}
/// Runs FFmpeg and returns what it says.
fn ffmpeg(exe: &str, args: &[&str]) -> Res<String> {
    let o = program(exe).args(["-hide_banner", "-nostdin", "-y"]).args(args).output().map_err(|e| format!("The video tool could not start: {e}"))?;
    let text = String::from_utf8_lossy(&o.stderr).into_owned();
    if o.status.success() { Ok(text) } else { Err(tail(&text)) }
}
fn tail(text: &str) -> String {
    let l: Vec<&str> = text.lines().map(str::trim).filter(|l| !l.is_empty()).collect();
    l[l.len().saturating_sub(3)..].join(" ")
}
fn s(n: f64) -> String {
    format!("{n:.6}")
}

// ---- studying a recording ----

pub struct Study {
    /// Small grey pictures, 60 a second.
    pub frames: Vec<Vec<u8>>,
}
impl Study {
    /// `crop` is an FFmpeg filter that keeps only the console's picture.
    fn load(exe: &str, file: &str, from: f64, len: Option<f64>, crop: &str) -> Res<Self> {
        let from = s(from);
        let len = len.map(s);
        let vf = format!("{crop}fps=60,scale={SW}:{SH}:flags=area,format=gray");
        let mut args = vec!["-hide_banner", "-nostdin", "-v", "error", "-ss", &from];
        if let Some(l) = &len {
            args.extend(["-t", l]);
        }
        args.extend(["-i", file, "-an", "-vf", &vf, "-f", "rawvideo", "-"]);
        let o = program(exe).args(args).output().map_err(|e| e.to_string())?;
        if o.stdout.len() < SW * SH {
            return Err(format!("The recording has no pictures. {}", tail(&String::from_utf8_lossy(&o.stderr))));
        }
        Ok(Study { frames: o.stdout.chunks_exact(SW * SH).map(<[u8]>::to_vec).collect() })
    }
    fn mean(&self, i: usize) -> f64 {
        self.frames[i].iter().map(|&p| f64::from(p)).sum::<f64>() / (SW * SH) as f64
    }
    /// Black even if a few pixels glow.
    fn black(&self, i: usize) -> bool {
        self.mean(i) < 20.0 && self.frames[i].iter().filter(|&&p| p > 34).count() < 6
    }
    /// How different two pictures are: average change, and how many points clearly changed.
    fn change(&self, a: usize, b: usize) -> (f64, usize) {
        let (mut sum, mut n) = (0u64, 0);
        for (&x, &y) in self.frames[a].iter().zip(&self.frames[b]) {
            let d = x.abs_diff(y);
            sum += u64::from(d);
            n += usize::from(d > 2);
        }
        (sum as f64 / (SW * SH) as f64, n)
    }
    fn same(&self, a: usize, b: usize) -> bool {
        let (avg, n) = self.change(a, b);
        avg < 0.05 && n < 4
    }
}

/// Where an intro starts and how long it lasts, in seconds.
#[derive(Debug)]
pub struct Cut {
    pub start: f64,
    pub length: f64,
    /// The end was seen, not assumed.
    pub sure: bool,
    /// How many screens followed each other, with black between them.
    pub screens: usize,
}

/// `sound` lists loudness per 10 ms. `screens` is 2 when a game disc adds the console's logo after the first screen:
/// then the black between both is not the end.
#[must_use]
pub fn find_cut(st: &Study, sound: &[f32], after: f64, least: f64, most: f64, screens: usize) -> Cut {
    let n = st.frames.len();
    let begin = ((after * SRC) as usize).min(n - 1);
    // The emulator's window opens black. If it does not, within 3 s, the intro is already on: then nothing may be skipped,
    // or the first black in the middle of the intro would be taken for its beginning.
    let mut i = begin;
    let mut run = 0;
    while i < n.min(begin + 180) && run < 4 {
        run = if st.black(i) { run + 1 } else { 0 };
        i += 1;
    }
    if run < 4 {
        i = begin;
    }
    let dark = i;
    while i < n && st.black(i) {
        i += 1;
    }
    let mut start = if i < n { i.saturating_sub(1) as f64 / SRC } else { after };
    // If the sound begins first, the intro begins with it.
    let loud = sound.iter().enumerate().skip((dark as f64 / SRC * 100.0) as usize).find(|(_, v)| **v > 0.004).map(|(k, _)| k as f64 / 100.0);
    if let Some(l) = loud {
        if l < start && start - l < 4.0 {
            start = (l - 0.02).max(0.0);
        }
    }
    // It ends where the screen goes black and quiet again, after the last expected screen.
    let from = ((start + least.min(3.0)) * SRC) as usize;
    let (mut quiet_run, mut dark_run, mut lit_run, mut seen) = (0, 0, 0, 1);
    let mut gap = false;
    let mut last_dark = None;
    for k in from..n.min(((start + most) * SRC) as usize) {
        let t = (k as f64 / SRC * 100.0) as usize;
        if st.black(k) {
            dark_run += 1;
            lit_run = 0;
            quiet_run = if sound.get(t).copied().unwrap_or(0.0) < 0.01 { quiet_run + 1 } else { 0 };
            gap |= dark_run >= 6;
        } else {
            (dark_run, quiet_run) = (0, 0);
            lit_run += 1;
            // Half a second of picture is a new screen. Less is only a flicker while the console changes its video mode.
            if gap && lit_run >= 30 {
                seen += 1;
                gap = false;
            }
        }
        if quiet_run >= 18 && k as f64 / SRC >= start + least {
            let end = (k + 1 - quiet_run) as f64 / SRC - start + 0.1;
            if seen >= screens {
                return Cut { start, length: end, sure: true, screens: seen };
            }
            if quiet_run == 18 {
                last_dark = Some(end);
            }
            // The second screen never came.
            if quiet_run >= 360 {
                break;
            }
        }
    }
    let rest = most.min(n as f64 / SRC - start);
    Cut { start, length: if seen < screens { last_dark.unwrap_or(rest) } else { rest }, sure: false, screens: seen }
}

/// One picture of the final clip: a real one, or one between two real ones.
#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Pick {
    Real(usize),
    Between(usize, usize, f64),
}
pub struct Plan {
    pub picks: Vec<Pick>,
    /// The console's own rate during movement, and stutters that will be repaired.
    pub native: f64,
    pub hiccups: usize,
}

/// Decides every picture of the clip. Repeated pictures are not real motion, so they are replaced by in-between ones;
/// pauses and hard cuts stay as they are. The length never changes.
#[must_use]
pub fn plan(st: &Study, length: f64, fps: f64, smooth: bool) -> Plan {
    let n = st.frames.len();
    let mut keys = vec![0usize];
    for i in 1..n {
        if !st.same(i, *keys.last().unwrap_or(&0)) {
            keys.push(i);
        }
    }
    let gaps: Vec<usize> = keys.windows(2).map(|w| w[1] - w[0]).collect();
    // The usual distance between new pictures: 1 is 60 a second, 2 is 30.
    let usual = (1..=6).max_by_key(|g| (gaps.iter().filter(|&&x| x == *g).count() * g, usize::MAX - g)).unwrap_or(1);
    let hiccups = gaps.iter().filter(|&&g| g > usual && g <= usual + 6).count();
    let total = (length * fps).round().max(1.0) as usize;
    let mut picks = Vec::with_capacity(total);
    let mut k = 0;
    for j in 0..total {
        let t = j as f64 / fps * SRC;
        while k + 1 < keys.len() && keys[k + 1] as f64 <= t + 1e-6 {
            k += 1;
        }
        let a = keys[k];
        let Some(&b) = keys.get(k + 1) else {
            picks.push(Pick::Real(a));
            continue;
        };
        // After a real pause, movement starts again just before the next new picture.
        let from = if b - a > usual + 6 { (b - usual) as f64 } else { a as f64 };
        let x = (t - from) / (b as f64 - from);
        let cut = st.change(a, b).0 > 45.0;
        picks.push(if !smooth || cut || x < 0.02 { Pick::Real(a) } else if x > 0.98 { Pick::Real(b) } else { Pick::Between(a, b, x) });
    }
    Plan { picks, native: SRC / usual as f64, hiccups }
}

/// The FFmpeg filter that gives a console picture the shape of the screen.
#[must_use]
pub fn shape_filter(shape: &str, w: u32, h: u32, cw: u32, ch: u32) -> String {
    let even = |v: f64| (v / 2.0).round() as u32 * 2;
    let end = "setsar=1";
    match shape {
        // Same proportions, with the edge of the background carried on to both sides.
        "fill" => {
            let iw = even(f64::from(h) * f64::from(cw) / f64::from(ch)).min(w);
            let ih = even(f64::from(iw) * f64::from(ch) / f64::from(cw)).min(h);
            let (l, t) = ((w - iw) / 2, (h - ih) / 2);
            if l + t == 0 {
                return format!("scale={w}:{h}:flags=lanczos,{end}");
            }
            // The outermost points can be the emulator's own dark border, so a hair is cut first.
            format!(
                "crop=iw-8:ih-8,scale={iw}:{ih}:flags=lanczos,pad={w}:{h}:{l}:{t},fillborders=left={l}:right={}:top={t}:bottom={}:mode=smear,{end}",
                w - iw - l,
                h - ih - t
            )
        }
        "zoom" => format!("scale={w}:{h}:force_original_aspect_ratio=increase:flags=lanczos,crop={w}:{h},{end}"),
        "wide" => format!("scale={w}:{h}:flags=lanczos,{end}"),
        _ => format!("scale={w}:{h}:force_original_aspect_ratio=decrease:flags=lanczos,pad={w}:{h}:(ow-iw)/2:(oh-ih)/2,{end}"),
    }
}

fn probe(exe: &str, file: &str) -> Res<(u32, u32, f64, bool)> {
    let o = program(exe).args(["-hide_banner", "-nostdin", "-i", file]).output().map_err(|e| e.to_string())?;
    let t = String::from_utf8_lossy(&o.stderr);
    let video = t.lines().find(|l| l.contains("Video:")).ok_or("This file has no video.")?;
    let size = video
        .split([' ', ',', '['])
        .find_map(|w| w.split_once('x').and_then(|(a, b)| Some((a.parse::<u32>().ok()?, b.parse::<u32>().ok()?))).filter(|(a, b)| *a > 15 && *b > 15))
        .ok_or("The video's size could not be read.")?;
    let dur = t
        .lines()
        .find_map(|l| l.trim().strip_prefix("Duration: "))
        .and_then(|d| {
            let p: Vec<f64> = d.split(',').next()?.split(':').filter_map(|x| x.parse().ok()).collect();
            (p.len() == 3).then(|| p[0] * 3600.0 + p[1] * 60.0 + p[2])
        })
        .unwrap_or(0.0);
    Ok((size.0, size.1, dur, t.contains("Audio:")))
}
/// Loudness of the recording for every 10 ms.
fn loudness(exe: &str, file: &str) -> Vec<f32> {
    let o = program(exe).args(["-hide_banner", "-nostdin", "-v", "error", "-i", file, "-vn", "-ac", "1", "-ar", "8000", "-f", "f32le", "-"]).output();
    let Ok(o) = o else { return Vec::new() };
    let v: Vec<f32> = o.stdout.chunks_exact(4).map(|b| f32::from_le_bytes([b[0], b[1], b[2], b[3]])).collect();
    v.chunks(80).map(|c| c.iter().fold(0.0f32, |m, x| m.max(x.abs()))).collect()
}

/// The part of a screen recording that holds a 4:3 picture as tall as the screen.
fn console_crop(shape: &str, w: u32, h: u32, screen: bool) -> (String, u32, u32) {
    let cw = (f64::from(h) * 4.0 / 3.0 / 2.0).round() as u32 * 2;
    if !screen || shape == "wide" || cw >= w { (String::new(), w, h) } else { (format!("crop={cw}:{h}:{}:0,", (w - cw) / 2), cw, h) }
}

// ---- commands ----

/// cut: ffmpeg= in= shape= after= least= most=  -> start and length
fn cmd_cut(a: &Args) -> Res<()> {
    let (exe, file) = (a.need("ffmpeg")?, a.need("in")?);
    step("Finding where the intro starts and ends", 85.0);
    let (w, h, _, _) = probe(exe, file)?;
    let (crop, _, _) = console_crop(a.text("shape"), w, h, true);
    let st = Study::load(exe, file, 0.0, None, &crop)?;
    let screens = a.num("screens", 1.0).max(1.0) as usize;
    let c = find_cut(&st, &loudness(exe, file), a.num("after", 0.0), a.num("least", 4.0), a.num("most", 20.0), screens);
    send(&json!({"type":"trim","console":a.text("console"),"start":(c.start * 1000.0).round() / 1000.0,"length":(c.length * 1000.0).round() / 1000.0,"sure":c.sure,"logo":c.screens >= screens}));
    Ok(())
}

/// make: ffmpeg= rife= in= out= work= start= length= width= height= fps= shape= smooth=0|1 screen=0|1
fn cmd_make(a: &Args) -> Res<()> {
    let (exe, file, out) = (a.need("ffmpeg")?, a.need("in")?, a.need("out")?);
    let work = PathBuf::from(a.need("work")?).join("studio-pictures");
    let (iw, ih, dur, audio) = probe(exe, file)?;
    let start = a.num("start", 0.0).max(0.0);
    let mut length = a.num("length", 0.0);
    if length <= 0.0 {
        length = dur - start;
    }
    length = length.min(dur - start);
    if !(0.5..=30.0).contains(&length) {
        return Err(format!("The clip must last between 0.5 and 30 seconds, and this cut lasts {length:.1}."));
    }
    let screen = a.text("screen") == "1";
    let (w, h) = match (a.num("width", 0.0) as u32 & !1, a.num("height", 0.0) as u32 & !1) {
        (0, _) | (_, 0) if screen => (iw & !1, ih & !1), // a recording has the size of the screen
        (0, _) | (_, 0) => crate::sound::screen_size(),
        size => size,
    };
    let fps = if a.num("fps", 60.0) > 90.0 && h <= 1440 { 120.0 } else { 60.0 };
    let smooth = a.text("smooth") != "0";
    let (crop, cw, ch) = console_crop(a.text("shape"), iw, ih, screen);

    step("Studying the movement", 2.0);
    let st = Study::load(exe, file, start, Some(length), &crop)?;
    let p = plan(&st, length, fps, smooth);
    let between = p.picks.iter().filter(|x| matches!(x, Pick::Between(..))).count();

    fresh(&work)?;
    let (real, made, seq) = (work.join("real"), work.join("made"), work.join("seq"));
    for d in [&real, &made, &seq] {
        std::fs::create_dir_all(d).map_err(|e| e.to_string())?;
    }
    step("Taking the pictures out of the recording", 6.0);
    // Never larger than the screen: more points would only cost time.
    let vf = format!("{crop}fps=60,scale='min(iw,{w})':'min(ih,{h})':force_original_aspect_ratio=decrease:flags=lanczos,crop=trunc(iw/2)*2:trunc(ih/2)*2,format=rgb24");
    let real_pattern = real.join("%06d.png").display().to_string();
    ffmpeg(exe, &["-v", "error", "-ss", &s(start), "-t", &s(length), "-i", file, "-an", "-vf", &vf, "-start_number", "0", "-compression_level", "1", &real_pattern])?;
    let count = std::fs::read_dir(&real).map_err(|e| e.to_string())?.count();
    if count == 0 {
        return Err("The cut has no pictures.".into());
    }
    let real_file = |i: usize| real.join(format!("{:06}.png", i.min(count - 1)));

    let mut done: BTreeMap<(usize, usize, i64), PathBuf> = BTreeMap::new();
    if between > 0 {
        let rife = a.need("rife").map_err(|_| "Smooth motion needs the frame creator. Download it first, or turn Smooth motion off.".to_owned())?;
        done = create_between(rife, a.text("card"), &p, &real_file, &made, ih.max(h) > 1200)?;
    }
    for (j, pick) in p.picks.iter().enumerate() {
        let src = match *pick {
            Pick::Real(i) => real_file(i),
            Pick::Between(x, y, f) => done.get(&(x, y, key(f))).cloned().unwrap_or_else(|| real_file(if f < 0.5 { x } else { y })),
        };
        let dst = seq.join(format!("{j:06}.png"));
        if std::fs::hard_link(&src, &dst).is_err() {
            std::fs::copy(&src, &dst).map_err(|e| format!("The disk may be full: {e}"))?;
        }
    }

    step("Checking the sound", 78.0);
    let mut gain = 0.0;
    let mut silent = false;
    if audio {
        let t = ffmpeg(exe, &["-ss", &s(start), "-t", &s(length), "-i", file, "-vn", "-af", "volumedetect", "-f", "null", "-"])?;
        let peak = t.lines().find_map(|l| l.split("max_volume: ").nth(1)).and_then(|v| v.split(' ').next()?.parse::<f64>().ok()).unwrap_or(0.0);
        // The same loudest point for every console, but silence is not blown up.
        silent = peak < -60.0;
        gain = if silent { 0.0 } else { (-1.5 - peak).clamp(-20.0, 24.0) };
    }
    let seq_pattern = seq.join("%06d.png").display().to_string();
    let vf = format!("{},scale=out_color_matrix=bt709:out_range=tv,format=yuv420p", shape_filter(a.text("shape"), w, h, cw, ch));
    let frames = p.picks.len().to_string();
    let fade = format!("volume={gain:.2}dB,afade=t=in:d=0.005,afade=t=out:st={:.4}:d=0.03,apad", (length - 0.03).max(0.0));
    let rate = format!("{fps}");
    let part = format!("{out}.part.mp4");
    let common = |codec: &[&str]| -> Res<String> {
        let mut v: Vec<&str> = vec!["-v", "error", "-framerate", &rate, "-start_number", "0", "-i", &seq_pattern];
        let (st, le) = (s(start), s(length));
        if audio {
            v.extend(["-ss", &st, "-t", &le, "-i", file, "-map", "0:v", "-map", "1:a:0", "-af", &fade, "-ar", "48000", "-ac", "2", "-c:a", "aac", "-b:a", "256k"]);
        }
        v.extend(["-frames:v", &frames, "-t", &le, "-vf", &vf]);
        v.extend(codec);
        v.extend(["-colorspace", "bt709", "-color_primaries", "bt709", "-color_trc", "bt709", "-color_range", "tv", "-movflags", "+faststart", &part]);
        ffmpeg(exe, &v)
    };
    let gpu = ["-c:v", "h264_amf", "-quality", "quality", "-rc", "cqp", "-qp_i", "15", "-qp_p", "17", "-bf", "0", "-g", "120", "-profile:v", "high"];
    let cpu = ["-c:v", "libx264", "-preset", "medium", "-crf", "15", "-tune", "animation", "-g", "120", "-profile:v", "high"];
    let mut encoder = "graphics card";
    step("Encoding the clip on the graphics card", 82.0);
    let want_gpu = a.text("gpu") != "0" && fps < 90.0;
    if !want_gpu || common(&gpu).is_err() {
        encoder = "processor";
        step("Encoding the clip on the processor", 84.0);
        common(&cpu)?;
    }
    let (ow, oh, od, _) = probe(exe, &part)?;
    if (ow, oh) != (w, h) || (od - length).abs() > 0.06 {
        return Err(format!("The finished clip is {ow}x{oh} and {od:.2} s instead of {w}x{h} and {length:.2} s."));
    }
    std::fs::rename(&part, out).map_err(|e| e.to_string())?;
    let _ = std::fs::remove_dir_all(&work);
    send(&json!({"type":"clip","console":a.text("console"),"seconds":(length * 1000.0).round() / 1000.0,"width":w,"height":h,"fps":fps,"native":p.native,
        "created":between,"repaired":p.hiccups,"encoder":encoder,"sound":audio && !silent}));
    Ok(())
}

/// Empties the studio's own folder of temporary pictures. Any other folder is refused.
fn fresh(dir: &Path) -> Res<()> {
    if dir.file_name().and_then(|n| n.to_str()) != Some("studio-pictures") {
        return Err("Unexpected work folder.".into());
    }
    if dir.exists() {
        std::fs::remove_dir_all(dir).map_err(|e| e.to_string())?;
    }
    Ok(())
}
fn key(f: f64) -> i64 {
    (f * 1000.0).round() as i64
}

/// Runs of the same regular step go to the frame creator as one folder, which is fast. Odd steps go one by one.
#[must_use]
pub fn group(p: &Plan) -> (Vec<Vec<usize>>, Vec<(usize, usize, f64)>) {
    let mut halves: Vec<(usize, usize)> = Vec::new();
    let mut odd = Vec::new();
    let mut per: BTreeMap<(usize, usize), Vec<f64>> = BTreeMap::new();
    for x in &p.picks {
        if let Pick::Between(a, b, f) = *x {
            per.entry((a, b)).or_default().push(f);
        }
    }
    for ((a, b), v) in per {
        if v.len() == 1 && (v[0] - 0.5).abs() < 0.01 { halves.push((a, b)) } else { odd.extend(v.into_iter().map(|f| (a, b, f))) }
    }
    let mut runs: Vec<Vec<usize>> = Vec::new();
    for (a, b) in halves {
        match runs.last_mut() {
            Some(r) if r.last() == Some(&a) => r.push(b),
            _ => runs.push(vec![a, b]),
        }
    }
    (runs, odd)
}

fn create_between(rife: &str, card: &str, p: &Plan, real: &dyn Fn(usize) -> PathBuf, made: &Path, large: bool) -> Res<BTreeMap<(usize, usize, i64), PathBuf>> {
    let (runs, odd) = group(p);
    let model = Path::new(rife).parent().unwrap_or(Path::new(".")).join("rife-v4.6").display().to_string();
    let total: usize = runs.iter().map(|r| r.len() - 1).sum::<usize>() + odd.len();
    let mut have = 0;
    let mut out = BTreeMap::new();
    let run = |args: &[String]| -> Res<()> {
        let mut c = program(rife);
        c.args(["-m", &model]).args(args);
        if large {
            c.arg("-u");
        }
        if !card.is_empty() {
            c.args(["-g", card]);
        }
        let o = c.output().map_err(|e| format!("The frame creator could not start: {e}"))?;
        if o.status.success() { Ok(()) } else { Err(format!("The frame creator stopped: {}", tail(&String::from_utf8_lossy(&o.stderr)))) }
    };
    let progress = |have: usize| step(&format!("Creating in-between pictures on the graphics card: {have} of {total}"), 12.0 + 64.0 * have as f64 / total.max(1) as f64);
    progress(0);
    for (r, keys) in runs.iter().enumerate() {
        // At most 120 pictures at a time, so the progress moves and one failure costs little.
        let mut at = 0;
        while at + 1 < keys.len() {
            let part = &keys[at..(at + 121).min(keys.len())];
            let (i, o) = (made.join(format!("in-{r}-{at}")), made.join(format!("out-{r}-{at}")));
            for d in [&i, &o] {
                std::fs::create_dir_all(d).map_err(|e| e.to_string())?;
            }
            for (n, &k) in part.iter().enumerate() {
                let d = i.join(format!("{n:06}.png"));
                if std::fs::hard_link(real(k), &d).is_err() {
                    std::fs::copy(real(k), &d).map_err(|e| e.to_string())?;
                }
            }
            run(&["-i".into(), i.display().to_string(), "-o".into(), o.display().to_string(), "-n".into(), (part.len() * 2).to_string(), "-j".into(), "2:2:4".into()])?;
            // The result alternates: real, between, real, between... and its numbers start at 1.
            for n in 0..part.len() - 1 {
                let f = o.join(format!("{:08}.png", n * 2 + 2));
                if !f.exists() {
                    return Err("The frame creator did not make every picture. Its download may be incomplete.".into());
                }
                out.insert((part[n], part[n + 1], 500), f);
            }
            have += part.len() - 1;
            at += part.len() - 1;
            progress(have);
        }
    }
    for (a, b, f) in odd {
        let o = made.join(format!("odd-{a}-{b}-{}.png", key(f)));
        run(&["-0".into(), real(a).display().to_string(), "-1".into(), real(b).display().to_string(), "-s".into(), format!("{f:.4}"), "-o".into(), o.display().to_string()])?;
        if !o.exists() {
            return Err("The frame creator did not make a picture.".into());
        }
        out.insert((a, b, key(f)), o);
        have += 1;
        progress(have);
    }
    Ok(out)
}

/// The emulator, with its sound led to `card` if there is one.
fn emulator(a: &Args, card: Option<&crate::sound::Card>) -> Res<Child> {
    let mut c = Command::new(a.need("exe")?);
    c.args(a.text("args").split('|').filter(|x| !x.is_empty())).current_dir(a.need("dir")?);
    if let Some(card) = card {
        for (new, old, value) in [("SDL_AUDIO_DRIVER", "SDL_AUDIODRIVER", "disk"), ("SDL_AUDIO_DISK_OUTPUT_FILE", "SDL_DISKAUDIOFILE", card.path()), ("SDL_AUDIO_DISK_TIMESCALE", "SDL_DISKAUDIODELAY", "0")] {
            c.env(new, value).env(old, value);
        }
        if !a.text("sdl").is_empty() {
            c.env("SDL3_DYNAMIC_API", a.text("sdl")); // xemu's own SDL was built without this output
        }
    }
    c.spawn().map_err(|e| format!("The emulator could not start: {e}"))
}
fn card(a: &Args) -> Res<Option<crate::sound::Card>> {
    if a.text("rate").is_empty() { Ok(None) } else { crate::sound::Card::start(a.num("rate", 48000.0) as u32, a.text("float") == "1").map(Some) }
}

/// practice: exe= dir= args= seconds= rate= float= [sdl=] -> whether the emulator's sound arrives directly
fn cmd_practice(a: &Args) -> Res<()> {
    let card = card(a)?;
    let mut emu = emulator(a, card.as_ref())?;
    let began = std::time::Instant::now();
    let mut closed = false;
    while began.elapsed().as_secs_f64() < a.num("seconds", 14.0) && !closed {
        std::thread::sleep(std::time::Duration::from_millis(100));
        closed = matches!(emu.try_wait(), Ok(Some(_)));
    }
    let _ = emu.kill();
    let _ = emu.wait();
    if closed {
        return Err("The emulator closed by itself. Check the BIOS file (and for Xbox, that boot ROM and BIOS belong together).".into());
    }
    send(&json!({"type":"practiced","direct":card.is_some_and(|c| c.used())}));
    Ok(())
}

/// record: ffmpeg= out= work= seconds= exe= dir= args=(separated by |) [grab=] -> a recording with picture and sound in step
fn cmd_record(a: &Args) -> Res<()> {
    let exe = a.need("ffmpeg")?;
    let work = PathBuf::from(a.need("work")?);
    let seconds = a.num("seconds", 25.0);
    let (video, wav) = (work.join("rec-video.mkv"), work.join("rec-sound.wav"));
    let grab = if a.text("grab").is_empty() { "-f lavfi -i ddagrab=output_idx=0:framerate=60:draw_mouse=0,hwdownload,format=bgra" } else { a.text("grab") };
    step("Preparing the recorder", 30.0);
    let card = card(a)?;
    let speaker = if card.is_none() { Some(crate::sound::Recorder::start()?) } else { None };
    let total = s(seconds + 4.0);
    let mut c = program(exe);
    c.args(["-hide_banner", "-nostdin", "-y", "-stats_period", "0.1", "-progress", "pipe:1"]).args(grab.split(' ')).args(["-t", &total]);
    c.args(["-c:v", "libx264", "-preset", "ultrafast", "-crf", "6", "-pix_fmt", "yuv420p"]).arg(&video).stdout(Stdio::piped()).stderr(Stdio::piped());
    let mut rec = c.spawn().map_err(|e| format!("The recorder could not start: {e}"))?;
    let mut err = rec.stderr.take();
    let err = std::thread::spawn(move || {
        let mut t = String::new();
        if let Some(e) = err.as_mut() {
            let _ = e.read_to_string(&mut t);
        }
        t
    });
    // Wait until pictures are really being recorded.
    let mut lines = BufReader::new(rec.stdout.take().ok_or("no output")?).lines();
    let running = lines.by_ref().map_while(Result::ok).any(|l| l.strip_prefix("frame=").and_then(|v| v.trim().parse::<u32>().ok()).is_some_and(|n| n > 12));
    let drain = std::thread::spawn(move || lines.map_while(Result::ok).for_each(drop));
    if !running {
        let _ = rec.wait();
        return Err(format!("The screen could not be recorded. {}", tail(&err.join().unwrap_or_default())));
    }
    // One colour over the whole screen for a moment: it marks the same instant in the picture and in the sound clock.
    let mark = crate::sound::flash()?;
    std::thread::sleep(std::time::Duration::from_millis(250));
    step("Recording. Do not touch the PC.", 45.0);
    let began = std::time::Instant::now();
    let mut covers = crate::sound::Covers::default();
    let mut emu = emulator(a, card.as_ref())?;
    let mut opened = None;
    let mut early = false;
    while began.elapsed().as_secs_f64() < seconds {
        // Pop-ups of other programs would end up in the clip.
        covers.hide(emu.id());
        if opened.is_none() && crate::sound::window_covers_screen(emu.id()) {
            opened = Some(crate::sound::clock());
        }
        std::thread::sleep(std::time::Duration::from_millis(5));
        if matches!(emu.try_wait(), Ok(Some(_))) {
            early = began.elapsed().as_secs_f64() < seconds - 1.0;
            break;
        }
    }
    let _ = emu.kill();
    let _ = emu.wait();
    let _ = rec.wait();
    drop(covers); // shows them again
    let _ = drain.join();
    let _ = err.join();
    let (samples, rate, first) = match (card, speaker) {
        (Some(c), _) => c.stop(),
        (_, Some(s)) => s.stop(),
        _ => (Vec::new(), 48000, mark),
    };
    if early {
        return Err("The emulator closed by itself. Check the BIOS file and try again.".into());
    }
    write_wav(&wav, &samples, rate)?;
    step("Matching sound and picture", 75.0);
    let at = find_flash(exe, &video.display().to_string())?;
    let shift = at + (first - mark);
    let mut args: Vec<String> = vec!["-v".into(), "error".into(), "-i".into(), video.display().to_string()];
    // Cut the sound if it began earlier, delay it if it began later.
    if shift < 0.0 {
        args.extend(["-ss".into(), s(-shift)]);
    } else {
        args.extend(["-itsoffset".into(), s(shift)]);
    }
    args.extend(["-i", &wav.display().to_string(), "-map", "0:v", "-map", "1:a", "-c:v", "copy", "-af", "aresample=async=1:first_pts=0", "-c:a", "flac", a.need("out")?].map(String::from));
    ffmpeg(exe, &args.iter().map(String::as_str).collect::<Vec<_>>())?;
    for f in [&video, &wav] {
        let _ = std::fs::remove_file(f);
    }
    let loud = samples.iter().fold(0.0f32, |m, x| m.max(x.abs()));
    let after = opened.map_or(at + 0.3, |o| (at + o - mark).max(at + 0.3));
    send(&json!({"type":"recorded","after":after,"window":opened.is_some(),"silent":loud < 0.001}));
    Ok(())
}

/// Console memory for PCSX2 that says the PlayStation 2 is already set up.
/// With an empty one, a full start goes to the console's first-time setup and never opens the disc:
/// PCSX2 sets that mark by itself only for fast starts, which skip the intro.
pub fn ready_memory(bios: &[u8]) -> Res<[u8; 1024]> {
    // The BIOS lists its files from the entry "RESET" on: name (10), extra size (2), size (4).
    let first = bios.windows(6).step_by(16).take(1 << 19).position(|w| w == b"RESET\0").ok_or("This does not look like a PlayStation 2 BIOS.")? * 16;
    let (mut at, mut entry) = (0usize, first);
    let version = loop {
        let e = bios.get(entry..entry + 16).filter(|e| e[0] != 0).ok_or("The BIOS has no version, so it may be damaged.")?;
        let size = u32::from_le_bytes([e[12], e[13], e[14], e[15]]) as usize;
        if e.starts_with(b"ROMVER\0") {
            break bios.get(at..at + 14).ok_or("The BIOS file is too short.")?;
        }
        at = at.saturating_add(size.saturating_add(15) & !15);
        entry += 16;
    };
    let number = |a: usize| u32::from(version[a].wrapping_sub(b'0')) * 10 + u32::from(version[a + 1].wrapping_sub(b'0'));
    let (major, minor) = (number(0), number(2));
    // First config block, link id, and region of the late models, as laid out in PCSX2.
    let (config, link) = if (major, minor) >= (1, 70) { (0x2B0, 0x1E0) } else { (0x300, 0x1C0) };
    let (region, language): (&[u8; 7], [u8; 2]) = match version[4] {
        b'J' => (b"JJjpnJJ", [0x20, 0x20]),
        b'E' => (b"EEengEE", [0x30, 0x21]),
        b'H' => (b"HHengJA", [0x30, 0x21]),
        b'C' => (b"CCschJC", [0x30, 0x2B]),
        _ => (b"AAengAU", [0x30, 0x21]),
    };
    let mut m = [0u8; 1024];
    if major == 2 && minor != 10 {
        m[0x180..0x187].copy_from_slice(region);
    }
    m[link..link + 8].copy_from_slice(&[0x00, 0xAC, 0xFF, 0xFF, 0xFF, 0xFF, 0xB9, 0x86]);
    if config == 0x2B0 {
        m[link + 9] = 0x18;
    }
    let block = &mut m[config + 0x10..config + 0x20];
    block[..2].copy_from_slice(&language);
    block[2] = 0x80; // "already set up"
    block[5] = 0x70;
    block[15] = block[..15].iter().fold(0u8, |a, b| a.wrapping_add(*b));
    Ok(m)
}
fn cmd_memory(a: &Args) -> Res<()> {
    let bios = std::fs::read(a.need("bios")?).map_err(|e| e.to_string())?;
    std::fs::write(a.need("out")?, ready_memory(&bios)?).map_err(|e| e.to_string())
}

/// When the marker colour (pure magenta) appears in the recording, in seconds.
fn find_flash(exe: &str, video: &str) -> Res<f64> {
    let o = program(exe)
        .args(["-hide_banner", "-nostdin", "-v", "error", "-t", "8", "-i", video, "-an", "-vf", "fps=60,scale=8:8:flags=area,format=rgb24", "-f", "rawvideo", "-"])
        .output()
        .map_err(|e| e.to_string())?;
    o.stdout
        .chunks_exact(192)
        .position(|f| f.chunks_exact(3).filter(|p| p[0] > 200 && p[1] < 60 && p[2] > 200).count() > 56)
        .map(|i| i as f64 / SRC)
        .ok_or_else(|| "The marker was not found in the recording, so sound and picture cannot be matched. Close other full-screen programs and record again.".into())
}

pub fn write_wav(path: &Path, samples: &[f32], rate: u32) -> Res<()> {
    let bytes = (samples.len() * 4) as u32;
    let mut b = Vec::with_capacity(samples.len() * 4 + 44);
    b.extend(b"RIFF");
    b.extend((36 + bytes).to_le_bytes());
    b.extend(b"WAVEfmt ");
    b.extend(16u32.to_le_bytes());
    b.extend(3u16.to_le_bytes()); // float
    b.extend(2u16.to_le_bytes());
    b.extend(rate.to_le_bytes());
    b.extend((rate * 8).to_le_bytes());
    b.extend(8u16.to_le_bytes());
    b.extend(32u16.to_le_bytes());
    b.extend(b"data");
    b.extend(bytes.to_le_bytes());
    for x in samples {
        b.extend(x.to_le_bytes());
    }
    std::fs::write(path, b).map_err(|e| e.to_string())
}

/// Entry point of `--studio`. Returns the exit code.
pub fn main(mut items: impl Iterator<Item = String>) -> i32 {
    let cmd = items.next().unwrap_or_default();
    let args = Args::parse(items);
    let r = match cmd.as_str() {
        "practice" => cmd_practice(&args),
        "record" => cmd_record(&args),
        "cut" => cmd_cut(&args),
        "make" => cmd_make(&args),
        "memory" => cmd_memory(&args),
        _ => Err("Unknown studio command.".into()),
    };
    match r {
        Ok(()) => 0,
        Err(e) => {
            let mut line = String::new();
            let _ = write!(line, "{e}");
            send(&json!({"type":"studio-error","text":line}));
            1
        }
    }
}
