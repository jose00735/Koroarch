//! Unpacks the scripts and runs them, turning their output into events.

use std::io::{BufRead, BufReader};
use std::path::PathBuf;
use std::process::{Command, Stdio};
use std::sync::mpsc::Sender;

use cpui::Waker;
use include_dir::{Dir, include_dir};
use serde_json::Value;

static KIT: Dir<'_> = include_dir!("$CARGO_MANIFEST_DIR/../kit");

/// `C:\ProgramData\Koroarch`, readable and writable by administrators only.
pub fn work_dir() -> PathBuf {
    let base = std::env::var_os("ProgramData").map_or_else(std::env::temp_dir, PathBuf::from);
    base.join("Koroarch")
}

fn command(program: &str) -> Command {
    let mut cmd = Command::new(program);
    #[cfg(windows)]
    {
        use std::os::windows::process::CommandExt;
        cmd.creation_flags(0x0800_0000); // CREATE_NO_WINDOW
    }
    cmd.stdin(Stdio::null());
    cmd
}

fn system32(exe: &str) -> String {
    let root = std::env::var("SystemRoot").unwrap_or_else(|_| "C:\\Windows".into());
    format!("{root}\\System32\\{exe}")
}

/// Writes the embedded scripts fresh on every run, into a folder ordinary programs cannot change.
fn unpack() -> Result<PathBuf, String> {
    let work = work_dir();
    let kit = work.join("kit");
    std::fs::create_dir_all(&work).map_err(|e| e.to_string())?;
    if cfg!(windows) {
        let status = command(&system32("icacls.exe"))
            .arg(&work)
            .args(["/inheritance:r", "/grant:r", "*S-1-5-32-544:(OI)(CI)F", "*S-1-5-18:(OI)(CI)F", "/Q"])
            .stdout(Stdio::null())
            .stderr(Stdio::null())
            .status()
            .map_err(|e| e.to_string())?;
        if !status.success() {
            return Err("The work folder could not be protected.".into());
        }
    }
    let _ = std::fs::remove_dir_all(&kit);
    std::fs::create_dir_all(&kit).map_err(|e| e.to_string())?;
    KIT.extract(&kit).map_err(|e| e.to_string())?;
    Ok(kit)
}

fn event(kind: &str, text: impl Into<String>) -> Value {
    serde_json::json!({ "type": kind, "text": text.into() })
}

/// Runs a script on another thread. `request` travels in the process environment, never on disk.
pub fn run(script: &'static str, args: Vec<String>, request: Option<String>, out: Sender<Value>, waker: Waker) {
    std::thread::spawn(move || {
        let send = |v: Value| {
            let _ = out.send(v);
            waker.wake();
        };
        if !cfg!(windows) {
            send(event("error", "Koroarch only works on Windows."));
            send(event("closed", ""));
            return;
        }
        let kit = match unpack() {
            Ok(kit) => kit,
            Err(e) => {
                send(event("error", format!("The installer files could not be unpacked: {e}")));
                send(event("closed", ""));
                return;
            }
        };
        let mut cmd = command(&system32("WindowsPowerShell\\v1.0\\powershell.exe"));
        cmd.args(["-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-File"])
            .arg(kit.join(script))
            .args(&args)
            .stdout(Stdio::piped())
            .stderr(Stdio::piped());
        if let Ok(exe) = std::env::current_exe() {
            cmd.env("KOROARCH_EXE", exe); // the clip studio is inside this program
        }
        if let Some(request) = request {
            cmd.env("KOROARCH_REQUEST", request);
        }
        match cmd.spawn() {
            Ok(mut child) => {
                let stderr = child.stderr.take();
                let err_thread = std::thread::spawn(move || {
                    let mut text = String::new();
                    if let Some(mut e) = stderr {
                        let _ = std::io::Read::read_to_string(&mut e, &mut text);
                    }
                    text
                });
                let mut reported = false;
                if let Some(stdout) = child.stdout.take() {
                    for line in BufReader::new(stdout).split(b'\n').map_while(Result::ok) {
                        let line = String::from_utf8_lossy(&line);
                        if let Some(json) = line.trim_end().strip_prefix("@@") {
                            if let Ok(v) = serde_json::from_str::<Value>(json) {
                                reported |= v["type"] == "error" || v["type"] == "done";
                                send(v);
                            }
                        }
                    }
                }
                let _ = child.wait();
                let errors = err_thread.join().unwrap_or_default();
                if !reported {
                    let first: String = errors.lines().take(3).collect::<Vec<_>>().join(" ");
                    send(event("error", if first.is_empty() { "The script stopped without an answer.".into() } else { first }));
                }
            }
            Err(e) => send(event("error", format!("PowerShell could not start: {e}"))),
        }
        send(event("closed", ""));
    });
}

pub fn open(path: &str) {
    if cfg!(windows) {
        let _ = command(&system32("cmd.exe")).args(["/C", "start", "", path]).spawn();
    }
}

pub fn restart() {
    if cfg!(windows) {
        let _ = command(&system32("shutdown.exe")).args(["/r", "/t", "3"]).spawn();
    }
}
