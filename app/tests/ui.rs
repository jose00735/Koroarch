use cpui_test::{Harness, Role, Setup};
use koroarch::{Console, Job, Koroarch, Page, matrix_theme};
use serde_json::json;

fn harness(app: Koroarch, h: i32) -> Harness<Koroarch> {
    Harness::with(Setup::new().size(1080, h).theme(matrix_theme()), app)
}
fn checked() -> Koroarch {
    let mut a = Koroarch::new();
    for (id, title, status, detail) in [
        ("admin", "Administrator rights", "ok", "Granted"),
        ("uefi", "UEFI start-up", "ok", "This PC starts in UEFI mode."),
        ("sb", "Secure Boot", "ok", "On, and it accepts Linux loaders signed by Microsoft. It stays on."),
        ("free", "Free space", "ok", "412 GB free on C:"),
        ("net", "Internet for the installer", "warn", "No cable found. Enter your Wi-Fi name and password on the Account page, or plug in a cable."),
    ] {
        a.handle(&json!({"type":"check","id":id,"title":title,"status":status,"detail":detail}));
    }
    a.handle(&json!({"type":"facts","wired":false,"ssid":"Casa","installed":false}));
    a.handle(&json!({"type":"done","mode":"check","failed":0}));
    a
}
fn shot(h: &mut Harness<Koroarch>, name: &str) {
    h.frame();
    h.assert_snapshot(name);
}

#[test]
fn screens() {
    let mut h = harness(checked(), 900);
    shot(&mut h, "check");
    for (page, name) in [(Page::Decisions, "decisions"), (Page::Account, "account"), (Page::Install, "install"), (Page::Remove, "remove")] {
        h.app.page = page;
        shot(&mut h, name);
    }
    h.app.page = Page::Install;
    h.app.job = Some(Job::Install);
    for (t, p) in [("Checking this PC again", 2), ("Downloading Arch Linux: 100 of 1500 MB", 7), ("Downloading Arch Linux: 900 of 1500 MB", 25)] {
        h.app.handle(&json!({"type":"step","text":t,"percent":p}));
    }
    assert_eq!(h.app.log.len(), 2);
    shot(&mut h, "installing");
    h.app.handle(&json!({"type":"done","mode":"install"}));
    h.app.handle(&json!({"type":"closed"}));
    shot(&mut h, "ready");
}

#[test]
fn install_stays_locked_until_everything_is_confirmed() {
    let mut a = checked();
    a.page = Page::Install;
    a.password = "secret1".into();
    a.password2 = "secret1".into();
    let mut h = harness(a, 1000);
    let locked = |h: &mut Harness<Koroarch>| h.get(Role::Button, "Prepare this PC").node.is_disabled();
    assert!(locked(&mut h));
    h.app.backup = true;
    h.frame();
    assert!(locked(&mut h));
    h.app.typed = "INSTALL".into();
    h.frame();
    assert!(!locked(&mut h));
    h.app.failed = 1;
    h.frame();
    assert!(locked(&mut h));
}

#[test]
fn account_rules() {
    let mut a = checked();
    assert!(a.account_problem().is_some());
    a.password = "secret1".into();
    a.password2 = "secret2".into();
    assert!(a.account_problem().is_some());
    a.password2 = "secret1".into();
    assert!(a.account_problem().is_none());
    a.d.user = "Jose".into();
    assert!(a.account_problem().is_some());
    a.d.user = "root".into();
    assert!(a.account_problem().is_some());
}

#[test]
fn upgrades_are_offered_instead_of_a_second_installation() {
    for (state, version) in [("stopped", ""), ("unfinished", "0.2.0"), ("installed", "")] {
        let mut a = checked();
        a.handle(&json!({"type":"facts","wired":true,"installed":true,"existing":state,"existingVersion":version,"newVersion":"0.2.0"}));
        a.page = Page::Install;
        let mut h = harness(a, 800);
        shot(&mut h, &format!("upgrade-{state}"));
        assert!(h.find(Role::Button, "Prepare this PC").is_none());
        h.app.handle(&json!({"type":"done","mode":"upgrade","existing":state}));
        shot(&mut h, &format!("upgraded-{state}"));
    }
}

fn intro_state(full: bool) -> serde_json::Value {
    let c = |emu: bool, raw: bool| json!({"emu":emu,"bios":emu,"raw":raw,"rawPath":"C:\\raw.mkv","disc":""});
    json!({"type":"intro","ffmpeg":full,"rife":full,"rom":full,"disk":full,
        "consoles":{"xbox":c(full,full),"ps1":c(full,false),"ps2":c(false,false)},
        "clips": if full { json!([{"id":"ps1","path":"C:\\ps1.mp4","info":"3840x2160, 60 fps, 11.2 seconds, with sound, 336 in-between pictures created"},{"id":"xbox","path":"C:\\xbox.mp4","info":"3840x2160, 60 fps, 9.4 seconds, with sound, 12 stutters repaired"}]) } else { json!([]) }})
}

#[test]
fn intros() {
    for (name, full, console) in [("intro-empty", false, Console::Xbox), ("intro-xbox", true, Console::Xbox), ("intro-ps1", true, Console::Ps1), ("intro-ps2", true, Console::Ps2)] {
        let mut a = checked();
        a.page = Page::Intro;
        a.console = console;
        a.handle(&intro_state(full));
        a.handle(&json!({"type":"trim","console":"xbox","start":3.417,"length":9.383,"sure":true}));
        if full {
            a.players.push(("C:\\Program Files\\VideoLAN\\VLC\\vlc.exe".into(), "VLC".into()));
            a.d.intro.player = a.players[1].0.clone();
            a.handle(&json!({"type":"exported","path":"C:\\Users\\Jose\\Downloads\\koroarch-intros.tar.gz"}));
        }
        let mut h = harness(a, 1900);
        shot(&mut h, name);
        let can = !h.get(Role::Button, &format!("Record the {} intro", ["Xbox", "PlayStation", "PlayStation 2"][console as usize])).node.is_disabled();
        assert_eq!(can, full && console != Console::Ps2, "{name}");
        assert_eq!(h.get(Role::Button, "Export for Arch").node.is_disabled(), !full);
    }
}

#[test]
fn players_are_found_kept_and_dropped() {
    let dir = std::env::temp_dir().join("koroarch-player-test");
    std::fs::create_dir_all(&dir).unwrap();
    let exe = dir.join("My Player.exe");
    std::fs::write(&exe, "x").unwrap();
    let chosen = exe.display().to_string();
    let l = koroarch::players::list(&chosen);
    assert_eq!(l[0], (String::new(), "Windows default".into()));
    assert!(l.contains(&(chosen, "My Player".into())));
    assert!(!koroarch::players::list("/gone/player.exe").iter().any(|(p, _)| p.contains("gone")));
    assert!(koroarch::players::play("", "/gone/video.mp4").is_err());
}
