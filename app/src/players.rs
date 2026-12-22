//! Finds the video players on this PC and opens a video in the chosen one.

use std::path::{Path, PathBuf};

use crate::engine;

/// Name, program, and where its installers put it. The first place is under Program Files.
const KNOWN: [(&str, &str, &[&str]); 10] = [
    ("VLC", "vlc.exe", &["VideoLAN\\VLC"]),
    ("mpv", "mpv.exe", &["mpv", "MPV Player"]),
    ("MPC-HC", "mpc-hc64.exe", &["MPC-HC", "K-Lite Codec Pack\\MPC-HC64"]),
    ("MPC-BE", "mpc-be64.exe", &["MPC-BE x64", "MPC-BE"]),
    ("PotPlayer", "PotPlayerMini64.exe", &["DAUM\\PotPlayer"]),
    ("KMPlayer", "KMPlayer64.exe", &["KMPlayer 64X"]),
    ("SMPlayer", "smplayer.exe", &["SMPlayer"]),
    ("GOM Player", "GOM64.exe", &["GOM\\GOMPlayerPlus"]),
    ("Kodi", "kodi.exe", &["Kodi"]),
    ("Windows Media Player (classic)", "wmplayer.exe", &["Windows Media Player"]),
];

/// The player that comes with FFmpeg. It closes by itself when the clip ends.
fn own() -> PathBuf {
    engine::work_dir().join("intro").join("ffmpeg").join("ffplay.exe")
}

/// Every choice as (program, label). An empty program is the Windows default.
/// `chosen` is kept in the list if it still exists, also when Koroarch does not know it.
#[must_use]
pub fn list(chosen: &str) -> Vec<(String, String)> {
    let mut all = vec![(String::new(), "Windows default".to_owned())];
    let mut add = |path: &Path, name: &str| {
        let text = path.display().to_string();
        if path.is_file() && !all.iter().any(|(p, n)| p.eq_ignore_ascii_case(&text) || n == name) {
            all.push((text, name.to_owned()));
        }
    };
    add(&own(), "Koroarch's simple player");
    let bases: Vec<PathBuf> = ["ProgramW6432", "ProgramFiles", "ProgramFiles(x86)"].iter().filter_map(std::env::var_os).map(PathBuf::from).collect();
    let home = std::env::var_os("USERPROFILE").map(PathBuf::from);
    for (name, exe, places) in KNOWN {
        if let Some(p) = registered(exe) {
            add(&p, name);
        }
        for b in &bases {
            for place in places {
                add(&b.join(place).join(exe), name);
            }
        }
        if let Some(h) = &home {
            add(&h.join("AppData\\Local\\Programs").join(places[0]).join(exe), name);
            add(&h.join("scoop\\apps").join(name.to_lowercase()).join("current").join(exe), name);
        }
    }
    let other = Path::new(chosen);
    if !chosen.is_empty() {
        add(other, other.file_stem().and_then(|s| s.to_str()).unwrap_or(chosen));
    }
    all
}

/// Where Windows says a program is, wherever it was installed.
#[cfg(windows)]
fn registered(exe: &str) -> Option<PathBuf> {
    use windows::Win32::System::Registry::{HKEY_CURRENT_USER, HKEY_LOCAL_MACHINE, RRF_RT_REG_SZ, RegGetValueW};
    use windows::core::HSTRING;
    let key = HSTRING::from(format!("Software\\Microsoft\\Windows\\CurrentVersion\\App Paths\\{exe}"));
    for root in [HKEY_CURRENT_USER, HKEY_LOCAL_MACHINE] {
        let mut text = [0u16; 1024];
        let mut bytes = size_of_val(&text) as u32;
        // SAFETY: the buffer and its size belong together, and both outlive the call.
        let r = unsafe { RegGetValueW(root, &key, None, RRF_RT_REG_SZ, None, Some(text.as_mut_ptr().cast()), Some(&raw mut bytes)) };
        if r.is_ok() {
            let end = text.iter().position(|&c| c == 0).unwrap_or(text.len());
            let path = String::from_utf16_lossy(&text[..end]);
            return Some(PathBuf::from(path.trim_matches('"')));
        }
    }
    None
}
#[cfg(not(windows))]
fn registered(_exe: &str) -> Option<PathBuf> {
    None
}

/// Opens a video. An empty `player` leaves it to Windows.
pub fn play(player: &str, video: &str) -> Result<(), String> {
    if !Path::new(video).is_file() {
        return Err("This video is no longer there.".into());
    }
    if player.is_empty() {
        engine::open(video);
        return Ok(());
    }
    let mut c = std::process::Command::new(player);
    if Path::new(player).file_name().is_some_and(|n| n.eq_ignore_ascii_case("ffplay.exe")) {
        #[cfg(windows)]
        {
            use std::os::windows::process::CommandExt;
            c.creation_flags(0x0800_0000); // no console window
        }
        c.args(["-autoexit", "-loglevel", "quiet", "-x", "1280", "-y", "720", "-window_title", "Koroarch"]);
    }
    c.arg(video).stdin(std::process::Stdio::null()).stdout(std::process::Stdio::null()).stderr(std::process::Stdio::null());
    c.spawn().map(drop).map_err(|e| format!("{player} could not be opened: {e}"))
}
