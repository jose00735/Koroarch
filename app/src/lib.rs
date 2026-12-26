//! Koroarch: the interface. Every change to the PC happens in the PowerShell scripts under `kit/`.

mod engine;
pub mod players;
mod sound;
pub mod studio;

use std::path::PathBuf;
use std::sync::mpsc::{Receiver, Sender, channel};

use cpui::{App, Appearance, Color, FileDialog, IconName, Theme, Ui};
use serde_json::{Value, json};

#[must_use]
pub fn matrix_theme() -> Theme {
    let _ = Appearance::Dark;
    Theme {
        background: Color::hex(0x050b07),
        surface: Color::hex(0x0b1510),
        muted: Color::hex(0x12221a),
        border: Color::hex(0x1b3326),
        border_strong: Color::hex(0x2c5a40),
        foreground: Color::hex(0xdff7e6),
        muted_foreground: Color::hex(0x8fb79d),
        success: Color::hex(0x4ade80),
        radius_lg: 12.0,
        ..Theme::dark().with_accent(Color::hex(0x22c55e)).with_radius(8.0)
    }
}

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Page {
    Check,
    Decisions,
    Account,
    Intro,
    Install,
    Remove,
}

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Job {
    Check,
    Install,
    Upgrade,
    Undo,
    Intro(&'static str),
}

pub struct CheckRow {
    pub id: String,
    pub title: String,
    pub status: String,
    pub detail: String,
}

/// The consoles whose start-up animation can be recorded.
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Console {
    Xbox,
    Ps1,
    Ps2,
}
impl Console {
    const ALL: [Console; 3] = [Console::Xbox, Console::Ps1, Console::Ps2];
    fn id(self) -> &'static str {
        ["xbox", "ps1", "ps2"][self as usize]
    }
    fn name(self) -> &'static str {
        ["Xbox", "PlayStation", "PlayStation 2"][self as usize]
    }
}

#[derive(Default, Clone)]
pub struct ConsoleFiles {
    pub emu: bool,
    pub bios: bool,
    pub raw: bool,
    pub raw_path: String,
    pub disc: String,
    pub start: f64,
    pub length: f64,
    /// The end was found in the recording, not assumed.
    pub sure: bool,
    /// Why the logo of a used disc is missing. Empty when all is well.
    pub no_logo: String,
}

pub struct Clip {
    pub id: String,
    pub path: String,
    pub info: String,
}

#[derive(Default)]
pub struct IntroFiles {
    pub ffmpeg: bool,
    pub rife: bool,
    pub rom: bool,
    pub disk: bool,
    pub consoles: [ConsoleFiles; 3],
    pub clips: Vec<Clip>,
}

/// How the intros are improved and played. Saved with the decisions.
pub struct IntroOptions {
    pub shape: [&'static str; 3],
    pub smooth: bool,
    pub fps: i32,
    pub edges: i32,
    pub gpu: bool,
    pub sound: bool,
    pub volume: i32,
    /// The program that Watch opens. Empty: the Windows default.
    pub player: String,
}
impl Default for IntroOptions {
    fn default() -> Self {
        IntroOptions { shape: ["fill"; 3], smooth: true, fps: 60, edges: 1, gpu: true, sound: true, volume: 60, player: String::new() }
    }
}
const SHAPES: [(&str, &str); 4] = [
    ("fill", "Fill 16:9, background extended"),
    ("wide", "Widescreen from the emulator"),
    ("zoom", "Zoom, cuts top and bottom"),
    ("original", "Original 4:3, black sides"),
];
const RATES: [(i32, &str); 2] = [(60, "60 pictures a second"), (120, "120, for fast monitors up to 1440p")];
const EDGES: [(i32, &str); 3] = [(0, "Light"), (1, "High"), (2, "Maximum, the slowest")];

pub struct Decisions {
    pub size_gb: i32,
    pub kernel: &'static str,
    pub grub_default: &'static str,
    pub locale: &'static str,
    pub keyboard: &'static str,
    pub yakuake: bool,
    pub koroui: bool,
    pub claude_code: bool,
    pub claude_desktop: bool,
    pub claude_web: bool,
    pub user: String,
    pub host: String,
    pub wifi_name: String,
    pub intro: IntroOptions,
}

impl Default for Decisions {
    fn default() -> Self {
        Decisions {
            size_gb: 60,
            kernel: "zen3",
            grub_default: "last",
            locale: "en_US.UTF-8",
            keyboard: "us",
            yakuake: true,
            koroui: true,
            claude_code: true,
            claude_desktop: true,
            claude_web: true,
            user: "jose".into(),
            host: "koroarch".into(),
            wifi_name: String::new(),
            intro: IntroOptions::default(),
        }
    }
}

const KERNELS: [(&str, &str); 2] = [("zen3", "Compiled on this PC for its processor"), ("linux", "Standard Arch kernel only")];
const BOOTS: [(&str, &str); 3] = [("last", "The last system used"), ("windows", "Windows 11"), ("arch", "Arch Linux")];
const LOCALES: [(&str, &str); 3] = [("en_US.UTF-8", "English"), ("es_CO.UTF-8", "Spanish (Colombia)"), ("pt_BR.UTF-8", "Portuguese (Brazil)")];
const KEYBOARDS: [(&str, &str); 3] = [("us", "US"), ("latam", "Latin American"), ("es", "Spanish (Spain)")];

fn pick(options: &[(&'static str, &str)], value: &Value, current: &'static str) -> &'static str {
    options.iter().find(|(v, _)| value == v).map_or(current, |(v, _)| v)
}
fn label<'a>(options: &'a [(&str, &str)], value: &str) -> &'a str {
    options.iter().find(|(v, _)| *v == value).map_or("", |(_, l)| l)
}

impl IntroOptions {
    fn to_json(&self) -> Value {
        json!({"shape": {"xbox": self.shape[0], "ps1": self.shape[1], "ps2": self.shape[2]}, "smooth": self.smooth, "fps": self.fps,
            "edges": self.edges, "gpu": self.gpu, "sound": self.sound, "volume": self.volume, "player": self.player})
    }
    fn from_json(v: &Value) -> Self {
        let d = IntroOptions::default();
        let number = |k: &str, or: i32| v[k].as_i64().and_then(|n| i32::try_from(n).ok()).unwrap_or(or);
        IntroOptions {
            shape: Console::ALL.map(|c| pick(&SHAPES, &v["shape"][c.id()], "fill")),
            smooth: v["smooth"].as_bool().unwrap_or(d.smooth),
            fps: if number("fps", d.fps) == 120 { 120 } else { 60 },
            edges: number("edges", d.edges).clamp(0, 2),
            gpu: v["gpu"].as_bool().unwrap_or(d.gpu),
            sound: v["sound"].as_bool().unwrap_or(d.sound),
            volume: number("volume", d.volume).clamp(0, 100),
            player: v["player"].as_str().unwrap_or_default().to_owned(),
        }
    }
}

impl Decisions {
    fn to_json(&self) -> Value {
        json!({
            "note": "Your Koroarch decisions. Passwords are never saved here.",
            "sizeGB": self.size_gb, "takeSpaceFrom": "C:", "method": "automatic installer after one restart",
            "secureBoot": "on, Microsoft-signed shim plus your own key", "encryption": "none",
            "desktop": if self.koroui { "KDE Plasma with KoroUITalgias (Mavericks skin)" } else { "KDE Plasma with WhiteSur (macOS look)" }, "bootMenu": "GRUB, Matrix theme",
            "terminal": "Alacritty", "browser": "Brave", "timezone": "America/Bogota",
            "kernel": self.kernel, "grubDefault": self.grub_default, "locale": self.locale, "keyboard": self.keyboard,
            "yakuake": self.yakuake, "koroui": self.koroui, "claudeCode": self.claude_code, "claudeDesktop": self.claude_desktop, "claudeWeb": self.claude_web,
            "user": self.user, "host": self.host, "wifiName": self.wifi_name, "intros": self.intro.to_json(),
        })
    }

    fn from_json(v: &Value) -> Self {
        let d = Decisions::default();
        let flag = |k: &str, or: bool| v[k].as_bool().unwrap_or(or);
        let text = |k: &str, or: &str| v[k].as_str().unwrap_or(or).to_owned();
        Decisions {
            size_gb: v["sizeGB"].as_i64().and_then(|n| i32::try_from(n).ok()).unwrap_or(d.size_gb).clamp(40, 500),
            kernel: pick(&KERNELS, &v["kernel"], d.kernel),
            grub_default: pick(&BOOTS, &v["grubDefault"], d.grub_default),
            locale: pick(&LOCALES, &v["locale"], d.locale),
            keyboard: pick(&KEYBOARDS, &v["keyboard"], d.keyboard),
            yakuake: flag("yakuake", d.yakuake),
            koroui: flag("koroui", d.koroui),
            claude_code: flag("claudeCode", d.claude_code),
            claude_desktop: flag("claudeDesktop", d.claude_desktop),
            claude_web: flag("claudeWeb", d.claude_web),
            user: text("user", &d.user),
            host: text("host", &d.host),
            wifi_name: text("wifiName", &d.wifi_name),
            intro: IntroOptions::from_json(&v["intros"]),
        }
    }
}

fn decisions_file() -> PathBuf {
    std::env::current_exe()
        .ok()
        .and_then(|p| p.parent().map(|d| d.join("koroarch-decisions.json")))
        .unwrap_or_else(|| "koroarch-decisions.json".into())
}

pub struct Koroarch {
    pub page: Page,
    pub d: Decisions,
    pub password: String,
    pub password2: String,
    pub wifi_password: String,
    pub checks: Vec<CheckRow>,
    pub checked: bool,
    pub failed: usize,
    pub wired: bool,
    pub installed: bool,
    /// What the check found on the disk: none, unfinished, stopped, installed or broken.
    pub existing: String,
    pub existing_version: String,
    pub new_version: String,
    pub upgraded: Option<String>,
    pub intro: IntroFiles,
    pub console: Console,
    /// Where the last package for Arch was written.
    pub exported: Option<String>,
    /// Video players on this PC: program and name.
    pub players: Vec<(String, String)>,
    pub job: Option<Job>,
    pub step: String,
    pub percent: u32,
    pub log: Vec<String>,
    pub error: Option<(Job, String)>,
    pub ready: bool,
    pub removed: bool,
    pub backup: bool,
    pub typed: String,
    pub typed_remove: String,
    saved: String,
    persist: bool,
    first: bool,
    tx: Sender<Value>,
    rx: Receiver<Value>,
}

impl Koroarch {
    /// The state without any effect on the PC, as the tests use it.
    #[must_use]
    pub fn new() -> Self {
        let (tx, rx) = channel();
        Koroarch {
            page: Page::Check,
            d: Decisions::default(),
            password: String::new(),
            password2: String::new(),
            wifi_password: String::new(),
            checks: Vec::new(),
            checked: false,
            failed: 0,
            wired: true,
            installed: false,
            existing: "none".into(),
            existing_version: String::new(),
            new_version: env!("CARGO_PKG_VERSION").into(),
            upgraded: None,
            intro: IntroFiles::default(),
            console: Console::Xbox,
            exported: None,
            players: vec![(String::new(), "Windows default".into())],
            job: None,
            step: String::new(),
            percent: 0,
            log: Vec::new(),
            error: None,
            ready: false,
            removed: false,
            backup: false,
            typed: String::new(),
            typed_remove: String::new(),
            saved: String::new(),
            persist: false,
            first: false,
            tx,
            rx,
        }
    }

    /// Loads saved decisions and checks the PC as soon as the window opens.
    #[must_use]
    pub fn start() -> Self {
        let mut app = Self::new();
        if let Some(v) = std::fs::read_to_string(decisions_file()).ok().and_then(|t| serde_json::from_str(&t).ok()) {
            app.d = Decisions::from_json(&v);
        }
        app.find_players();
        app.persist = true;
        app.first = true;
        app
    }

    /// Looks for players again. A chosen one that was uninstalled goes back to the Windows default.
    fn find_players(&mut self) {
        self.players = players::list(&self.d.intro.player);
        if !self.players.iter().any(|(p, _)| *p == self.d.intro.player) {
            self.d.intro.player.clear();
        }
    }

    fn save(&mut self) {
        if !self.persist {
            return;
        }
        let text = serde_json::to_string_pretty(&self.d.to_json()).unwrap_or_default();
        if text != self.saved {
            let _ = std::fs::write(decisions_file(), &text);
            self.saved = text;
        }
    }

    pub fn account_problem(&self) -> Option<&'static str> {
        let mut chars = self.d.user.chars();
        let first_ok = chars.next().is_some_and(|c| c.is_ascii_lowercase() || c == '_');
        if !first_ok || self.d.user.len() > 31 || !chars.all(|c| c.is_ascii_lowercase() || c.is_ascii_digit() || c == '_' || c == '-') {
            return Some("The user name must start with a lowercase letter and use only lowercase letters, numbers, - and _.");
        }
        if ["root", "builder", "bin", "daemon", "mail", "ftp", "http", "nobody", "sddm", "git"].contains(&self.d.user.as_str()) {
            return Some("That user name is reserved. Choose another one.");
        }
        let h = &self.d.host;
        if h.is_empty() || h.len() > 63 || h.starts_with('-') || h.ends_with('-') || !h.chars().all(|c| c.is_ascii_alphanumeric() || c == '-') {
            return Some("The computer name can use only letters, numbers and -.");
        }
        if self.password.chars().count() < 4 {
            return Some("Choose a password of at least 4 characters.");
        }
        if self.password != self.password2 {
            return Some("The two passwords are different.");
        }
        if !self.wired && self.d.wifi_name.trim().is_empty() {
            return Some("Connect a network cable or enter your Wi-Fi name.");
        }
        if !self.wired && !self.wifi_password.is_empty() && !(8..=63).contains(&self.wifi_password.len()) {
            return Some("A Wi-Fi password has 8 to 63 characters.");
        }
        None
    }

    fn request(&self) -> String {
        let (keymap, xkb) = match self.d.keyboard {
            "latam" => ("la-latin1", "latam"),
            "es" => ("es", "es"),
            _ => ("us", "us"),
        };
        json!({
            "sizeGB": self.d.size_gb, "kernel": self.d.kernel, "grubDefault": self.d.grub_default,
            "locale": self.d.locale, "keymap": keymap, "xkb": xkb,
            "quake": if self.d.yakuake { "yakuake" } else { "none" },
            "koroui": self.d.koroui,
            "claudeCode": self.d.claude_code, "claudeDesktop": self.d.claude_desktop, "claudeWeb": self.d.claude_web,
            "user": self.d.user, "host": self.d.host, "password": self.password,
            "wifiName": if self.wired { "" } else { self.d.wifi_name.trim() },
            "wifiPassword": if self.wired { "" } else { self.wifi_password.as_str() }, "clips": self.clip_paths(),
        })
        .to_string()
    }

    fn clip_paths(&self) -> Vec<&str> {
        self.intro.clips.iter().map(|c| c.path.as_str()).collect()
    }

    /// Only what may have changed since the first preparation: the network and the intro clip.
    fn upgrade_request(&self) -> String {
        let wifi = if self.wired || self.wifi_password.is_empty() { "" } else { self.d.wifi_name.trim() };
        json!({ "wifiName": wifi, "wifiPassword": self.wifi_password, "clips": self.clip_paths() }).to_string()
    }

    fn launch(&mut self, ui: &Ui<'_>, job: Job, extra: &[String]) {
        if self.job.is_some() {
            return;
        }
        self.job = Some(job);
        self.error = None;
        self.step = "Starting".into();
        self.percent = 0;
        self.log.clear();
        let (script, mut args, request) = match job {
            Job::Check => {
                self.checks.clear();
                self.checked = false;
                ("Engine.ps1", vec!["-Mode".into(), "Check".into(), "-SizeGB".into(), self.d.size_gb.to_string()], None)
            }
            Job::Install => ("Engine.ps1", vec!["-Mode".into(), "Install".into()], Some(self.request())),
            Job::Upgrade => ("Engine.ps1", vec!["-Mode".into(), "Upgrade".into()], Some(self.upgrade_request())),
            Job::Undo => ("Engine.ps1", vec!["-Mode".into(), "Undo".into()], None),
            Job::Intro(mode) => ("Intro.ps1", vec!["-Mode".into(), mode.into()], Some(self.d.intro.to_json().to_string())),
        };
        args.extend_from_slice(extra);
        engine::run(script, args, request, self.tx.clone(), ui.waker());
    }

    pub fn handle(&mut self, v: &Value) {
        let text = v["text"].as_str().unwrap_or_default().to_owned();
        let flag = |k: &str| v[k].as_bool().unwrap_or(false);
        let string = |k: &str| v[k].as_str().unwrap_or_default().to_owned();
        match v["type"].as_str().unwrap_or_default() {
            "check" => {
                let row = CheckRow { id: string("id"), title: string("title"), status: string("status"), detail: string("detail") };
                match self.checks.iter_mut().find(|c| c.id == row.id) {
                    Some(old) => *old = row,
                    None => self.checks.push(row),
                }
            }
            "facts" => {
                self.wired = flag("wired");
                self.installed = flag("installed");
                self.existing = v["existing"].as_str().unwrap_or("none").to_owned();
                self.existing_version = string("existingVersion");
                if let Some(new) = v["newVersion"].as_str() {
                    self.new_version = new.to_owned();
                }
                if self.d.wifi_name.is_empty() {
                    self.d.wifi_name = string("ssid");
                }
            }
            "step" => {
                // Download progress replaces the previous line.
                let same = |a: &str, b: &str| a.split(':').next() == b.split(':').next();
                if self.log.last().is_some_and(|l| same(l, &text)) {
                    self.log.pop();
                }
                self.log.push(text.clone());
                self.step = text;
                self.percent = v["percent"].as_u64().and_then(|p| u32::try_from(p).ok()).unwrap_or(0).min(100);
            }
            "log" => self.log.push(format!("  {text}")),
            "intro" => {
                let old = std::mem::take(&mut self.intro.consoles);
                self.intro = IntroFiles {
                    ffmpeg: flag("ffmpeg"),
                    rife: flag("rife"),
                    rom: flag("rom"),
                    disk: flag("disk"),
                    consoles: Console::ALL.map(|c| {
                        let (f, o) = (&v["consoles"][c.id()], &old[c as usize]);
                        let yes = |k: &str| f[k].as_bool().unwrap_or(false);
                        let word = |k: &str| f[k].as_str().unwrap_or_default().to_owned();
                        ConsoleFiles { emu: yes("emu"), bios: yes("bios"), raw: yes("raw"), raw_path: word("rawPath"), disc: word("disc"), start: o.start, length: if o.length > 0.0 { o.length } else { 9.0 }, sure: o.sure, no_logo: o.no_logo.clone() }
                    }),
                    clips: v["clips"].as_array().map_or_else(Vec::new, |l| {
                        let word = |c: &Value, k: &str| c[k].as_str().unwrap_or_default().to_owned();
                        l.iter().map(|c| Clip { id: word(c, "id"), path: word(c, "path"), info: word(c, "info") }).collect()
                    }),
                };
                if self.persist {
                    self.find_players(); // the video tool brings one
                }
            }
            "trim" => {
                if let Some(c) = Console::ALL.iter().find(|c| v["console"] == c.id()) {
                    let f = &mut self.intro.consoles[*c as usize];
                    f.start = v["start"].as_f64().unwrap_or(0.0);
                    f.length = v["length"].as_f64().unwrap_or(9.0);
                    f.sure = flag("sure");
                    f.no_logo = v["why"].as_str().unwrap_or_default().to_owned();
                }
            }
            "exported" => self.exported = Some(string("path")),
            "done" => match v["mode"].as_str() {
                Some("check") => {
                    self.checked = true;
                    self.failed = v["failed"].as_u64().and_then(|n| usize::try_from(n).ok()).unwrap_or(0);
                }
                Some("install") => {
                    self.ready = true;
                    self.installed = true;
                    self.password.clear();
                    self.password2.clear();
                    self.wifi_password.clear();
                }
                Some("upgrade") => {
                    self.upgraded = Some(string("existing"));
                    self.wifi_password.clear();
                }
                Some("undo") => {
                    self.existing = "none".into();
                    self.upgraded = None;
                    self.removed = true;
                    self.installed = false;
                    self.ready = false;
                }
                _ => {}
            },
            "error" => {
                let job = self.job.unwrap_or(Job::Check);
                self.error = Some((job, text));
                if job == Job::Install {
                    self.installed = true; // something may have been prepared, so offer to undo it
                }
            }
            "closed" => self.job = None,
            _ => {}
        }
    }

    fn busy(&self, job: Job) -> bool {
        self.job == Some(job)
    }

    // ---- pages ----

    fn sidebar(&mut self, ui: &mut Ui<'_>) {
        ui.column().w(230).h_fill().p(14).gap(4).bg_surface().children(|ui| {
            ui.heading("Koroarch");
            ui.text("Arch Linux next to Windows").muted().text_sm();
            ui.row().h(12).children(|_| {});
            ui.sidebar_item(&mut self.page, Page::Check, "1. Check this PC").icon(IconName::Monitor);
            ui.sidebar_item(&mut self.page, Page::Decisions, "2. Decisions").icon(IconName::Settings);
            ui.sidebar_item(&mut self.page, Page::Account, "3. Account").icon(IconName::User);
            ui.sidebar_item(&mut self.page, Page::Intro, "4. Start-up intros").icon(IconName::Film);
            ui.sidebar_item(&mut self.page, Page::Install, "5. Install").icon(IconName::Download);
            ui.spacer();
            ui.sidebar_item(&mut self.page, Page::Remove, "Remove Arch").icon(IconName::Trash);
        });
    }

    fn error_box(&self, ui: &mut Ui<'_>, wanted: fn(Job) -> bool) {
        if let Some((job, text)) = &self.error {
            if wanted(*job) {
                ui.alert(text).title("That did not work").danger();
            }
        }
    }

    fn page_check(&mut self, ui: &mut Ui<'_>) {
        ui.title("Check this PC");
        ui.text("Nothing is changed here. Every line must pass before anything can be installed.").muted();
        let mut again = false;
        ui.row().gap(10).children(|ui| {
            let b = ui.button("Check again").icon(IconName::Monitor).loading(self.busy(Job::Check));
            again = b.disabled(self.job.is_some()).clicked();
            if self.checked {
                if self.failed == 0 {
                    ui.badge("Ready to install").success();
                } else {
                    ui.badge(format_args!("{} to fix", self.failed)).danger();
                }
            }
        });
        if again {
            self.launch(ui, Job::Check, &[]);
        }
        self.error_box(ui, |j| j == Job::Check);
        for row in &self.checks {
            ui.key(&row.id, |ui| {
                ui.row().w_fill().p(12).gap(12).bg_surface().bordered().rounded_md().items_start().children(|ui| {
                    match row.status.as_str() {
                        "ok" => ui.badge("OK").success(),
                        "warn" => ui.badge("Note").warning(),
                        _ => ui.badge("Fix").danger(),
                    };
                    ui.column().w_fill().gap(3).children(|ui| {
                        ui.text(&row.title);
                        ui.text(&row.detail).muted().text_sm();
                    });
                });
            });
        }
    }

    fn page_decisions(&mut self, ui: &mut Ui<'_>) {
        ui.title("Decisions");
        ui.text("Your answers from our chat are filled in. Changes are saved next to this program.").muted();
        let d = &mut self.d;
        ui.card().w_fill().children(|ui| {
            ui.heading("System");
            ui.field("Space for Arch, in GB").description("Taken from drive C:").children(|ui| {
                ui.number_input(&mut d.size_gb, 40..=500).step(5);
            });
            ui.field("Kernel").description("The standard kernel is always installed too, as a fallback.").children(|ui| {
                ui.select(&mut d.kernel, &KERNELS).w_fill();
            });
            ui.field("Start by default").children(|ui| {
                ui.select(&mut d.grub_default, &BOOTS).w_fill();
            });
            ui.field("Language").children(|ui| {
                ui.select(&mut d.locale, &LOCALES).w_fill();
            });
            ui.field("Keyboard").children(|ui| {
                ui.select(&mut d.keyboard, &KEYBOARDS).w_fill();
            });
        });
        ui.card().w_fill().children(|ui| {
            ui.heading("Apps");
            ui.switch(&mut d.claude_code, "Claude Code (terminal)");
            ui.switch(&mut d.claude_desktop, "Claude desktop app (made for Debian and Ubuntu; repackaged for Arch)");
            ui.switch(&mut d.claude_web, "claude.ai in its own Brave window");
            ui.switch(&mut d.yakuake, "Yakuake, the terminal that drops down with F12");
            ui.switch(&mut d.koroui, "KoroUITalgias: desktops from other times, starting with Mac OS X Mavericks");
        });
        ui.card().w_fill().children(|ui| {
            ui.heading("Already decided");
            for (a, b) in [
                ("Desktop", "KDE Plasma"),
                ("Secure Boot", "Stays on, with your own key"),
                ("Boot menu", "GRUB, Matrix theme"),
                ("Browser and terminal", "Brave, Alacritty"),
                ("Encryption", "None"),
            ] {
                ui.row().w_fill().gap(12).children(|ui| {
                    ui.text(a).muted().w(170);
                    ui.text(b);
                });
            }
        });
    }

    fn page_account(&mut self, ui: &mut Ui<'_>) {
        ui.title("Account");
        ui.text("This is your user on Arch. Only a hash of the password is written to disk, never the password itself.").muted();
        let problem = self.account_problem();
        let d = &mut self.d;
        ui.card().w_fill().children(|ui| {
            ui.field("User name").children(|ui| {
                ui.text_input(&mut d.user);
            });
            ui.field("Computer name").children(|ui| {
                ui.text_input(&mut d.host);
            });
            ui.field("Password").children(|ui| {
                ui.text_input(&mut self.password).password();
            });
            ui.field("Password again").children(|ui| {
                ui.text_input(&mut self.password2).password();
            });
        });
        if self.wired {
            ui.alert("A network cable is connected, so no Wi-Fi details are needed.").success();
        } else {
            ui.card().w_fill().children(|ui| {
                ui.heading("Wi-Fi");
                ui.text("The installer downloads Arch after the restart, so it needs the internet. A cable is the safest option. The Wi-Fi password stays on the installer partition until Arch is installed.").muted();
                ui.field("Wi-Fi name").children(|ui| {
                    ui.text_input(&mut d.wifi_name);
                });
                ui.field("Wi-Fi password").children(|ui| {
                    ui.text_input(&mut self.wifi_password).password();
                });
            });
        }
        if let Some(p) = problem {
            ui.text(p).muted();
        }
    }

    fn page_intro(&mut self, ui: &mut Ui<'_>) {
        ui.title("Start-up intros");
        ui.text("Records the start-up animation of your consoles with its sound, improves it on this PC, and plays a different one each time Arch starts.").muted();
        self.error_box(ui, |j| matches!(j, Job::Intro(_)));
        if let Some(Job::Intro(_)) = self.job {
            ui.text(&self.step);
            ui.progress(f64::from(self.percent) / 100.0);
        }
        let mut go = Go::default();
        self.intro_clips(ui, &mut go);
        self.intro_console(ui, &mut go);
        self.intro_enhance(ui, &mut go);
        self.intro_export(ui, &mut go);
        if let Some((mode, args)) = go.start {
            self.launch(ui, Job::Intro(mode), &args);
        }
        if let Some(path) = go.open {
            engine::open(&path);
        }
        if let Some(path) = go.watch {
            self.error = players::play(&self.d.intro.player, &path).err().map(|e| (Job::Intro("Watch"), e));
        }
    }

    fn intro_clips(&mut self, ui: &mut Ui<'_>, go: &mut Go) {
        let idle = self.job.is_none();
        ui.card().w_fill().children(|ui| {
            ui.heading("Your intros");
            if self.intro.clips.is_empty() {
                ui.text("None yet. Record one below, or use any video you have.").muted();
            }
            for c in &self.intro.clips {
                ui.key(&c.id, |ui| {
                    ui.row().w_fill().gap(12).children(|ui| {
                        ui.column().w_fill().gap(2).children(|ui| {
                            ui.text(Console::ALL.iter().find(|x| x.id() == c.id).map_or(c.id.as_str(), |x| x.name()));
                            ui.text(&c.info).muted().text_sm();
                        });
                        let b = ui.button("Watch").icon(IconName::Play).outline();
                        if b.aria_label(format_args!("Watch {}", c.id)).clicked() {
                            go.watch = Some(c.path.clone());
                        }
                        let b = ui.button("Remove").ghost();
                        if b.aria_label(format_args!("Remove {}", c.id)).disabled(!idle).clicked() {
                            go.start = Some(("Forget", vec!["-Item".into(), c.id.clone()]));
                        }
                    });
                });
            }
            if ui.button("Add a video I already have").icon(IconName::File).disabled(!idle || !self.intro.ffmpeg).clicked() {
                ui.show_file_dialog("import", FileDialog::open_file().filter("Video", &["mp4", "mkv", "webm", "mov", "avi"]));
            }
            if !self.intro.ffmpeg {
                ui.text("The video tool below is needed first.").muted().text_sm();
            }
            ui.separator();
            ui.field("Watch videos with").children(|ui| {
                ui.row().w_fill().gap(8).children(|ui| {
                    ui.select(&mut self.d.intro.player, &self.players).w_fill();
                    if ui.button("Other program").icon(IconName::FolderOpen).outline().clicked() {
                        ui.show_file_dialog("player", FileDialog::open_file().filter("Program", &["exe"]));
                    }
                });
            });
        });
        if let Some(path) = ui.file_dialog_result("player").and_then(|p| p.first()) {
            self.d.intro.player = path.display().to_string();
            self.players = players::list(&self.d.intro.player);
            // A player that was already listed may be written differently there.
            if let Some((p, _)) = self.players.iter().find(|(p, _)| p.eq_ignore_ascii_case(&self.d.intro.player)) {
                self.d.intro.player.clone_from(p);
            }
        }
        if let Some(path) = ui.file_dialog_result("import").and_then(|p| p.first()) {
            go.start = Some(("Import", vec!["-File".into(), path.display().to_string()]));
        }
    }

    fn intro_console(&mut self, ui: &mut Ui<'_>, go: &mut Go) {
        let idle = self.job.is_none();
        ui.tabs(&mut self.console, &Console::ALL.map(|c| (c, c.name())));
        let c = self.console;
        let id = c.id();
        let f = &mut self.intro.consoles[c as usize];
        let (rom, disk, ffmpeg, rife) = (self.intro.rom, self.intro.disk, self.intro.ffmpeg, self.intro.rife);
        ui.key(id, |ui| {
            ui.card().w_fill().children(|ui| {
                let (title, detail, web) = [
                    ("xemu emulator", "Official release from GitHub", "https://xemu.app/docs/download/"),
                    ("DuckStation emulator", "Official release from GitHub", "https://github.com/stenzek/duckstation/releases/tag/latest"),
                    ("PCSX2 emulator", "Official release from GitHub", "https://pcsx2.net/downloads/"),
                ][c as usize];
                let emu_id = if c == Console::Xbox { "xemu" } else { id };
                download_row(ui, go, idle, emu_id, title, detail, web, f.emu);
                if c == Console::Xbox {
                    download_row(ui, go, idle, "disk", "Hard disk image", "The xemu project's own image, free of Microsoft files", "https://github.com/xemu-project/xemu-dashboard/releases/latest", disk);
                    own_row(ui, go, idle, "rom", ("SetRom", id), "Boot ROM from your Xbox", "MCPX 1.0, 512 bytes. The file is checked.", rom);
                }
                let bios = ["A flash image that xemu supports, 256 KB to 1 MB", "512 KB, from your own console. Any region works.", "Usually 4 MB, from your own console"][c as usize];
                own_row(ui, go, idle, &format!("bios-{id}"), ("SetBios", id), &format!("BIOS from your {}", c.name()), bios, f.bios);
                if c != Console::Xbox {
                    let key = ["", "disc-ps1", "disc-ps2"][c as usize];
                    ui.row().w_fill().gap(12).children(|ui| {
                        ui.column().w_fill().gap(2).children(|ui| {
                            ui.text(["", "Game disc image, for the black PS logo", "Game disc image, for the PlayStation 2 logo"][c as usize]);
                            ui.text(if f.disc.is_empty() { "Optional. The console shows its logo only when it finds a game. Use one from the same region as the BIOS." } else { &f.disc }).muted().text_sm();
                        });
                        if !f.disc.is_empty() && ui.button("No disc").ghost().disabled(!idle).clicked() {
                            go.start = Some(("NoDisc", vec!["-Item".into(), id.into()]));
                        }
                        if ui.button("Choose disc").icon(IconName::FolderOpen).disabled(!idle).clicked() {
                            ui.show_file_dialog(key, FileDialog::open_file().filter("Disc image", if c == Console::Ps2 { &["iso", "chd", "cso", "zso", "gz", "bin", "img", "mdf"] } else { &["cue", "chd", "bin", "iso", "pbp"] }));
                        }
                    });
                    if let Some(p) = ui.file_dialog_result(key).and_then(|p| p.first()) {
                        go.start = Some(("SetDisc", vec!["-Item".into(), id.into(), "-File".into(), p.display().to_string()]));
                    }
                }
                ui.text("Koroarch cannot download a console's own files, because they belong to Sony and Microsoft. Dump them from your console.").muted().text_sm();
                ui.separator();
                ui.field("Picture shape").children(|ui| {
                    ui.select(&mut self.d.intro.shape[c as usize], &SHAPES).w_fill();
                });
                let complete = f.emu && f.bios && ffmpeg && (c != Console::Xbox || (rom && disk));
                let smooth_ok = rife || !self.d.intro.smooth;
                let rec = ui.button(format_args!("Record the {} intro", c.name())).icon(IconName::Video).primary();
                if rec.disabled(!complete || !smooth_ok || !idle).loading(self.job == Some(Job::Intro("Record"))).clicked() {
                    go.start = Some(("Record", vec!["-Item".into(), id.into()]));
                }
                ui.text(if complete && smooth_ok {
                    "Fills the screen twice, for about a minute in all. Leave the PC alone meanwhile. The sound is taken directly from the emulator, so you will not hear it, and your speaker can be off."
                } else {
                    "To record, the files above and the tools under Improvements must be ready."
                })
                .muted()
                .text_sm();
                if f.raw {
                    ui.separator();
                    if !f.no_logo.is_empty() {
                        ui.alert(&f.no_logo).title("Check this recording").warning();
                    }
                    ui.text(if f.sure { "Start and end were found in the recording. Change them here if needed." } else { "Check the end: it could not be found with certainty." }).muted();
                    ui.row().w_fill().gap(12).children(|ui| {
                        ui.field("Start, in seconds").children(|ui| {
                            ui.number_input(&mut f.start, 0.0..=60.0).step(0.05);
                        });
                        ui.field("Length, in seconds").children(|ui| {
                            ui.number_input(&mut f.length, 0.5..=30.0).step(0.05);
                        });
                    });
                    ui.row().gap(8).children(|ui| {
                        if ui.button("Make the clip again").disabled(!idle || !smooth_ok).clicked() {
                            go.start = Some(("Make", vec!["-Item".into(), id.into(), "-Start".into(), format!("{:.3}", f.start), "-Length".into(), format!("{:.3}", f.length)]));
                        }
                        if ui.button("Watch the full recording").ghost().clicked() {
                            go.watch = Some(f.raw_path.clone());
                        }
                    });
                }
            });
        });
    }

    fn intro_enhance(&mut self, ui: &mut Ui<'_>, go: &mut Go) {
        let idle = self.job.is_none();
        let (ffmpeg, rife) = (self.intro.ffmpeg, self.intro.rife);
        let o = &mut self.d.intro;
        ui.card().w_fill().children(|ui| {
            ui.heading("Improvements");
            ui.text("All of this runs on your own graphics card. Nothing is uploaded.").muted();
            download_row(ui, go, idle, "ffmpeg", "Video tool (FFmpeg)", "Records and encodes. From BtbN on GitHub, about 200 MB", "https://github.com/BtbN/FFmpeg-Builds/releases/tag/latest", ffmpeg);
            download_row(ui, go, idle, "rife", "Frame creator (RIFE)", "Creates in-between pictures. From GitHub, about 430 MB", "https://github.com/nihui/rife-ncnn-vulkan/releases/tag/20221029", rife);
            ui.switch(&mut o.smooth, "Smooth motion: create in-between pictures and repair stutters");
            ui.field("Pictures per second").description("The length never changes, only the number of pictures.").children(|ui| {
                ui.select(&mut o.fps, &RATES).w_fill();
            });
            ui.field("Smooth edges").description("The emulator draws the picture several times larger, which removes the jagged edges.").children(|ui| {
                ui.select(&mut o.edges, &EDGES).w_fill();
            });
            ui.switch(&mut o.gpu, "Encode the video on the graphics card too");
        });
    }

    fn intro_export(&mut self, ui: &mut Ui<'_>, go: &mut Go) {
        let idle = self.job.is_none();
        let some = !self.intro.clips.is_empty();
        ui.card().w_fill().children(|ui| {
            ui.heading("Use them in Arch");
            ui.switch(&mut self.d.intro.sound, "Play the sound on every wired speaker: 3.5 mm and USB");
            ui.field("Volume of the intros, 0 to 100").children(|ui| {
                ui.number_input(&mut self.d.intro.volume, 0..=100).step(5);
            });
            if ui.button("Export for Arch").icon(IconName::Download).primary().disabled(!some || !idle).clicked() {
                ui.show_file_dialog("export", FileDialog::open_folder());
            }
            if let Some(path) = &self.exported {
                ui.alert(path).title("Exported").success();
                ui.text("In Arch, open a terminal in that folder and run these two lines:");
                ui.column().w_fill().p(12).gap(4).bordered().rounded_md().children(|ui| {
                    ui.text("tar xf koroarch-intros.tar.gz").mono();
                    ui.text("sudo bash koroarch-intros/install.sh").mono();
                });
            } else {
                ui.text("Makes one file with your intros, the player and an install script. It does not change the boot menu.").muted().text_sm();
            }
        });
        if let Some(path) = ui.file_dialog_result("export").and_then(|p| p.first()) {
            go.start = Some(("Export", vec!["-File".into(), path.display().to_string()]));
        }
    }

    fn page_install(&mut self, ui: &mut Ui<'_>) {
        ui.title("Install");
        if self.ready {
            self.after_install(ui);
            return;
        }
        if self.upgraded.is_some() {
            self.after_upgrade(ui);
            return;
        }
        self.error_box(ui, |j| matches!(j, Job::Install | Job::Upgrade));
        if self.busy(Job::Install) || self.busy(Job::Upgrade) {
            ui.heading(&self.step);
            ui.progress(f64::from(self.percent) / 100.0);
            ui.text("Do not turn off the PC.").muted();
            self.log_view(ui);
            return;
        }
        if matches!(self.existing.as_str(), "unfinished" | "stopped" | "installed") {
            self.upgrade_card(ui);
            return;
        }
        if self.error.as_ref().is_some_and(|(j, _)| *j == Job::Install) {
            ui.text("Windows is still intact. If the disk was already changed, \"Remove Arch\" gives the space back.").muted();
            self.log_view(ui);
        }
        ui.card().w_fill().children(|ui| {
            ui.heading("What will happen");
            let plan = [
                format!("Drive C: gives up {} GB. Your files stay where they are.", self.d.size_gb),
                "Hibernation and Fast Startup are turned off, so both systems can share the PC safely.".into(),
                "Two partitions are created for Arch, and a boot menu is added next to the Windows one.".into(),
                format!("After the restart you approve your key once, then Arch installs by itself. Kernel: {}.", if self.d.kernel == "zen3" { "compiled on this PC afterwards" } else { "standard Arch" }),
                format!("Then the Matrix menu appears. Default: {}.", label(&BOOTS, self.d.grub_default).to_lowercase()),
                match self.intro.clips.len() {
                    0 => "No start-up intros yet: a plain spinner is used. You can add them later.".to_owned(),
                    n => format!("Your {n} start-up intros are included, a different one at each start."),
                },
            ];
            for (i, line) in plan.iter().enumerate() {
                ui.row().w_fill().gap(10).items_start().children(|ui| {
                    ui.text(i + 1).muted().w(16);
                    ui.text(line);
                });
            }
        });
        let problem = if !self.checked {
            Some("Run the check first (step 1).")
        } else if self.failed > 0 {
            Some("Step 1 still shows something to fix.")
        } else {
            self.account_problem()
        };
        if let Some(p) = problem {
            ui.alert(p).title("Not ready yet").warning();
        }
        ui.card().w_fill().children(|ui| {
            ui.heading("Your confirmation");
            ui.checkbox(&mut self.backup, "I have a backup of my important files on another drive");
            ui.field("Type INSTALL to confirm").children(|ui| {
                ui.text_input(&mut self.typed);
            });
        });
        let ok = problem.is_none() && self.backup && self.typed.trim() == "INSTALL" && self.job.is_none();
        if ui.button("Prepare this PC").icon(IconName::Download).primary().large().disabled(!ok).clicked() {
            self.typed.clear();
            self.launch(ui, Job::Install, &[]);
        }
    }

    fn upgrade_card(&mut self, ui: &mut Ui<'_>) {
        let from = if self.existing_version.is_empty() { "an earlier version".to_owned() } else { format!("version {}", self.existing_version) };
        let (title, text, points): (&str, String, &[&str]) = match self.existing.as_str() {
            "installed" => (
                "Arch is already installed",
                format!("Koroarch can upgrade its own part of it to version {}.", self.new_version),
                &[
                    "Your files, apps, passwords and desktop stay as they are.",
                    "Scripts, services and the Matrix menu are renewed, and missing apps are installed.",
                    "Slow downloads in Arch wait and continue instead of giving up.",
                    "The upgrade is copied here, and one command in Arch applies it.",
                ],
            ),
            state => (
                if state == "stopped" { "An unfinished Arch installation was found" } else { "This PC is already prepared" },
                format!("It was made with {from}. Upgrading it to {} keeps your decisions, and what is already downloaded.", self.new_version),
                &[
                    "Downloads continue where they stopped, even in the middle of a file.",
                    "If the internet is too slow, the installer says so and asks whether to continue.",
                    "The disk is not divided again, and Arch's installer image is not downloaded again.",
                ],
            ),
        };
        ui.card().w_fill().children(|ui| {
            ui.heading(title);
            ui.text(&text);
            for (i, line) in points.iter().enumerate() {
                ui.row().w_fill().gap(10).items_start().children(|ui| {
                    ui.text(i + 1).muted().w(16);
                    ui.text(line);
                });
            }
        });
        if !self.wired && self.existing != "installed" {
            ui.text("To use another Wi-Fi network, enter it on the Account page first. Otherwise the earlier one is kept.").muted();
        }
        if ui.button("Upgrade").icon(IconName::Download).primary().large().disabled(self.job.is_some()).clicked() {
            self.launch(ui, Job::Upgrade, &[]);
        }
        ui.text("To start over with another size, use Remove Arch first.").muted().text_sm();
    }

    fn after_upgrade(&mut self, ui: &mut Ui<'_>) {
        if self.upgraded.as_deref() == Some("installed") {
            ui.alert("Start Arch, open a terminal and run the command below. It asks for your Arch password.").title("The upgrade is ready").success();
            ui.card().w_fill().children(|ui| {
                ui.text("sudo bash /efi/EFI/ArchLinux/upgrade/upgrade.sh").mono();
            });
            ui.text("If something is still missing afterwards, run: sudo koroarch-upgrade").muted();
        } else {
            ui.alert("Your decisions were kept.").title("The installer is upgraded").success();
            ui.card().w_fill().children(|ui| {
                ui.heading("After the restart");
                for (i, line) in [
                    "Choose \"Continue installing Arch Linux\". If you choose nothing, Windows starts.",
                    "The installer finds the unfinished installation and continues it.",
                    "If the internet is too slow, it stops and asks. Press C to continue, W for another Wi-Fi, or S to stop for today.",
                ]
                .iter()
                .enumerate()
                {
                    ui.row().w_fill().gap(10).items_start().children(|ui| {
                        ui.text(i + 1).muted().w(16);
                        ui.text(line);
                    });
                }
            });
        }
        if ui.button("Restart now").icon(IconName::Power).primary().large().clicked() {
            engine::restart();
        }
    }

    fn after_install(&mut self, ui: &mut Ui<'_>) {
        ui.alert("Windows is unchanged apart from the smaller drive C:. Restart when you are ready.").title("This PC is prepared").success();
        ui.card().w_fill().children(|ui| {
            ui.heading("After the restart");
            ui.text("Take a photo of this list with your phone.").muted();
            for (i, line) in [
                "A text screen explains the key approval. Press Esc.",
                "A blue screen appears. Press any key within 10 seconds.",
                "Enroll key from disk, ARCHSTAGE, ENROLL_THIS_KEY.cer",
                "Continue, Yes, Reboot",
                "Arch installs by itself. If the internet is too slow, it stops and asks; nothing is lost.",
                "The Matrix menu appears. Choose Arch or Windows.",
            ]
            .iter()
            .enumerate()
            {
                ui.row().w_fill().gap(10).items_start().children(|ui| {
                    ui.text(i + 1).muted().w(16);
                    ui.text(line);
                });
            }
        });
        ui.text("With Secure Boot off, steps 1 to 4 do not appear.").muted();
        if ui.button("Restart now").icon(IconName::Power).primary().large().clicked() {
            engine::restart();
        }
    }

    fn page_remove(&mut self, ui: &mut Ui<'_>) {
        ui.title("Remove Arch");
        ui.text("Deletes Arch and its boot menu, and gives the space back to drive C:. Everything stored in Arch is lost.").muted();
        self.error_box(ui, |j| j == Job::Undo);
        if self.removed {
            ui.alert("Windows starts directly again and has its space back.").title("Arch was removed").success();
            return;
        }
        if self.busy(Job::Undo) {
            ui.heading(&self.step);
            ui.progress(f64::from(self.percent) / 100.0);
            return;
        }
        if !self.installed {
            ui.alert("Koroarch has not prepared this PC, so there is nothing to remove.");
            return;
        }
        ui.card().w_fill().children(|ui| {
            ui.field("Type REMOVE to confirm").children(|ui| {
                ui.text_input(&mut self.typed_remove);
            });
            let ok = self.typed_remove.trim() == "REMOVE" && self.job.is_none();
            if ui.button("Remove Arch from this PC").icon(IconName::Trash).danger().disabled(!ok).clicked() {
                self.typed_remove.clear();
                self.launch(ui, Job::Undo, &[]);
            }
        });
    }

    fn log_view(&self, ui: &mut Ui<'_>) {
        ui.column().w_fill().p(12).gap(4).bg_surface().bordered().rounded_md().children(|ui| {
            for line in &self.log {
                ui.text(line).mono().muted();
            }
        });
    }
}

impl Default for Koroarch {
    fn default() -> Self {
        Self::new()
    }
}

/// What a click on the intro page asks for.
#[derive(Default)]
struct Go {
    start: Option<(&'static str, Vec<String>)>,
    /// A web page.
    open: Option<String>,
    /// A video.
    watch: Option<String>,
}

#[allow(clippy::too_many_arguments)]
fn download_row(ui: &mut Ui<'_>, go: &mut Go, idle: bool, item: &str, title: &str, detail: &str, web: &str, have: bool) {
    file_row(ui, title, detail, have, |ui| {
        if ui.button("Web page").ghost().aria_label(format_args!("Web page of {title}")).clicked() {
            go.open = Some(web.into());
        }
        if ui.button("Choose file").outline().aria_label(format_args!("Choose {title}")).disabled(!idle).clicked() {
            ui.show_file_dialog(item, FileDialog::open_file());
        }
        if ui.button(if have { "Again" } else { "Download" }).icon(IconName::Download).aria_label(format_args!("Download {title}")).disabled(!idle).clicked() {
            go.start = Some(("Get", vec!["-Item".into(), item.into()]));
        }
    });
    if let Some(p) = ui.file_dialog_result(item).and_then(|p| p.first()) {
        go.start = Some(("Put", vec!["-Item".into(), item.into(), "-File".into(), p.display().to_string()]));
    }
}

/// A file that must come from the person's own console.
#[allow(clippy::too_many_arguments)]
fn own_row(ui: &mut Ui<'_>, go: &mut Go, idle: bool, key: &str, (mode, item): (&'static str, &str), title: &str, detail: &str, have: bool) {
    file_row(ui, title, detail, have, |ui| {
        if ui.button("Choose file").icon(IconName::FolderOpen).aria_label(format_args!("Choose {title}")).disabled(!idle).clicked() {
            ui.show_file_dialog(key, FileDialog::open_file());
        }
    });
    if let Some(p) = ui.file_dialog_result(key).and_then(|p| p.first()) {
        go.start = Some((mode, vec!["-Item".into(), item.into(), "-File".into(), p.display().to_string()]));
    }
}

fn file_row(ui: &mut Ui<'_>, title: &str, detail: &str, have: bool, action: impl FnOnce(&mut Ui<'_>)) {
    ui.key(title, |ui| {
        ui.row().w_fill().gap(12).children(|ui| {
            ui.column().w_fill().gap(2).children(|ui| {
                ui.text(title);
                ui.text(detail).muted().text_sm();
            });
            if have {
                ui.badge("Ready").success();
            } else {
                ui.badge("Missing");
            }
            action(ui);
        });
    });
}

impl App for Koroarch {
    fn ui(&mut self, ui: &mut Ui<'_>) {
        while let Ok(v) = self.rx.try_recv() {
            let finished_check = v["type"] == "closed" && self.job == Some(Job::Check);
            self.handle(&v);
            if finished_check && self.first {
                self.first = false;
                if self.error.is_none() {
                    self.launch(ui, Job::Intro("Status"), &[]);
                }
            }
        }
        if self.first && self.job.is_none() && !self.checked && self.error.is_none() {
            self.launch(ui, Job::Check, &[]);
        }
        ui.row().fill().items_stretch().children(|ui| {
            self.sidebar(ui);
            let page = self.page;
            ui.key(page as u8, |ui| {
                ui.scroll().fill().p(26).children(|ui| {
                    ui.column().w_fill().max_w(760).gap(14).children(|ui| match page {
                        Page::Check => self.page_check(ui),
                        Page::Decisions => self.page_decisions(ui),
                        Page::Account => self.page_account(ui),
                        Page::Intro => self.page_intro(ui),
                        Page::Install => self.page_install(ui),
                        Page::Remove => self.page_remove(ui),
                    });
                });
            });
        });
        self.save();
    }
}
