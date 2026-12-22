use koroarch::studio::{ready_memory, Pick, Study, find_cut, group, plan, shape_filter};

/// A bright block that moves `step` points per new picture; `hold(i)` says which source picture frame i shows.
fn study(n: usize, hold: impl Fn(usize) -> usize) -> Study {
    let frames = (0..n)
        .map(|i| {
            let x = hold(i) * 2 % 140;
            let mut f = vec![16u8; 160 * 120];
            for y in 40..60 {
                f[y * 160 + x..y * 160 + x + 10].fill(200);
            }
            f
        })
        .collect();
    Study { frames }
}

#[test]
fn thirty_a_second_becomes_sixty_with_one_new_picture_in_each_gap() {
    let p = plan(&study(120, |i| i / 2), 2.0, 60.0, true);
    assert_eq!(p.picks.len(), 120);
    assert!((p.native - 30.0).abs() < 0.1);
    assert_eq!(p.picks[0], Pick::Real(0));
    assert_eq!(p.picks[1], Pick::Between(0, 2, 0.5));
    let (runs, odd) = group(&p);
    assert_eq!((runs.len(), odd.len()), (1, 0));
    assert_eq!(runs[0].len(), 60);
}

#[test]
fn a_stutter_is_repaired_and_a_pause_is_kept() {
    // 60 a second, but pictures 10..13 repeat (a stutter) and 40..80 stand still (a pause).
    let p = plan(&study(120, |i| if (10..14).contains(&i) { 10 } else if (40..80).contains(&i) { 40 } else { i }), 2.0, 60.0, true);
    assert_eq!(p.hiccups, 1);
    assert_eq!(p.picks[11], Pick::Between(10, 14, 0.25));
    assert!((41..79).all(|j| p.picks[j] == Pick::Real(40)));
    assert_eq!(p.picks[90], Pick::Real(90));
}

#[test]
fn smooth_off_changes_nothing_and_120_doubles() {
    let s = study(60, |i| i);
    assert!(plan(&s, 1.0, 60.0, false).picks.iter().enumerate().all(|(i, p)| *p == Pick::Real(i)));
    let p = plan(&s, 1.0, 120.0, true);
    assert_eq!(p.picks.len(), 120);
    assert_eq!(p.picks[1], Pick::Between(0, 1, 0.5));
}

#[test]
fn the_cut_starts_with_the_first_light_or_sound_and_ends_in_the_dark() {
    let bright = |v: u8| vec![v; 160 * 120];
    // 1 s desktop, 1 s black window, 5 s intro, 1 s black, 2 s menu
    let frames: Vec<_> = (0..600).map(|i| bright(match i { 0..60 => 120, 60..120 => 16, 120..420 => 90, 420..480 => 16, _ => 150 })).collect();
    let s = Study { frames };
    let c = find_cut(&s, &[], 0.5, 3.0, 20.0, 1);
    let (a, l, sure) = (c.start, c.length, c.sure);
    assert!((a - 119.0 / 60.0).abs() < 0.02 && (l - 5.1).abs() < 0.06 && sure, "{a} {l}");
    let mut sound = vec![0.0f32; 1000];
    sound[150..690].fill(0.2);
    let a = find_cut(&s, &sound, 0.5, 3.0, 20.0, 1).start;
    assert!((a - 1.48).abs() < 0.02, "{a}");
}

#[test]
fn shapes_fill_the_screen() {
    assert!(shape_filter("fill", 3840, 2160, 2880, 2160).contains("scale=2880:2160"));
    assert!(shape_filter("fill", 3840, 2160, 2880, 2160).contains("left=480:right=480"));
    assert!(!shape_filter("fill", 1920, 1080, 1920, 1080).contains("smear"));
    assert!(shape_filter("original", 1920, 1080, 1440, 1080).contains("decrease"));
}

#[test]
fn with_a_disc_the_cut_goes_on_until_after_the_logo() {
    // Black, 8 s first screen, 1 s black with a flicker, 4 s logo on black, 1 s black, game.
    let film = |logo: bool| Study {
        frames: (0..1500)
            .map(|i| {
                let mut f = vec![16u8; 160 * 120];
                match i {
                    60..540 => f.fill(90),
                    560..566 => f.fill(90),
                    600..840 if logo => f[60 * 160..64 * 160].fill(200), // a few bright letters
                    900.. if logo => f.fill(120),
                    _ => {}
                }
                f
            })
            .collect(),
    };
    let c = find_cut(&film(true), &[], 0.0, 5.0, 28.0, 2);
    assert!(c.sure && c.screens == 2 && (c.start + c.length - 14.1).abs() < 0.05, "{c:?}");
    // Without a disc the first black is the end.
    let c = find_cut(&film(true), &[], 0.0, 5.0, 18.0, 1);
    assert!((c.start + c.length - 9.1).abs() < 0.05, "{c:?}");
    // The logo never came: the first screen is kept and the person is told.
    let c = find_cut(&film(false), &[], 0.0, 5.0, 28.0, 2);
    assert!(!c.sure && c.screens == 1 && c.start + c.length < 10.0, "{c:?}");
}

#[test]
fn ps2_memory_is_marked_as_set_up() {
    // A small BIOS: two files, then ROMVER, listed from RESET on.
    let bios = |ver: &[u8; 14]| {
        let mut b = vec![0u8; 4096];
        for (i, (name, size)) in [("RESET", 0x400u32), ("ROMDIR", 0x55), ("ROMVER", 16), ("LAST", 16)].iter().enumerate() {
            let at = 0x400 + i * 16;
            b[at..at + name.len()].copy_from_slice(name.as_bytes());
            b[at + 12..at + 16].copy_from_slice(&size.to_le_bytes());
        }
        b[0x460..0x46E].copy_from_slice(ver);
        b
    };
    // The checksums are the ones in PCSX2's own table.
    let us = ready_memory(&bios(b"0230AC20080220")).unwrap();
    assert_eq!(&us[0x2C0..0x2C6], &[0x30, 0x21, 0x80, 0, 0, 0x70]);
    assert_eq!((us[0x2CF], &us[0x180..0x187]), (0x41, b"AAengAU".as_slice()));
    let jp = ready_memory(&bios(b"0100JC20000117")).unwrap();
    assert_eq!((jp[0x312], jp[0x31F]), (0x80, 0x30));
    assert_eq!(ready_memory(&bios(b"0160EC20020319")).unwrap()[0x31F], 0x41);
    assert!(ready_memory(&[0; 4096]).is_err());
}

#[test]
fn an_intro_that_starts_without_black_is_not_cut() {
    // The window opens at 1 s with the first screen already on; then black, the logo, and black.
    let frames = (0..1300)
        .map(|i| {
            let mut f = vec![16u8; 160 * 120];
            match i {
                0..60 => f.fill(130),
                60..600 => f.fill(70),
                660..900 => f[60 * 160..64 * 160].fill(200),
                _ => {}
            }
            f
        })
        .collect();
    let c = find_cut(&Study { frames }, &[], 1.0, 5.0, 28.0, 2);
    assert!(c.start < 1.1 && c.screens == 2 && c.sure && (c.start + c.length - 15.1).abs() < 0.05, "{c:?}");
}
