//! The files the program unpacks must be complete, hidden folders included.
use include_dir::{Dir, include_dir};
static KIT: Dir<'_> = include_dir!("$CARGO_MANIFEST_DIR/../kit");
#[test]
fn kit_is_complete() {
    for f in ["Engine.ps1", "Existing.ps1", "payload/arch/VERSION", "payload/arch/upgrade.sh", "payload/arch/download.sh", "payload/arch/common.sh", "payload/arch/bin/koroarch-upgrade", "Intro.ps1", "tools/SDL3.dll", "tools/SDL3-LICENSE.txt", "lib.ps1", "payload/boot/shimx64.efi", "payload/boot/grubx64.efi", "payload/boot/mmx64.efi", "payload/boot/stage-grub.cfg",
        "payload/arch/install.sh", "payload/arch/intro/install.sh", "payload/arch/intro/koroarch-player", "payload/arch/intro/koroarch-intros", "payload/arch/intro/mkinitcpio-hook", "payload/arch/intro/settings", "payload/arch/intro/units/koroarch-intro.service", "payload/arch/skel/.config/autostart/koroarch-look.desktop", "payload/arch/skel/.config/alacritty/alacritty.toml",
        "payload/theme/matrix/theme.txt", "payload/theme/matrix/icons/arch.png"] {
        assert!(KIT.get_file(f).is_some(), "{f}");
    }
}

#[test]
fn versions_agree() {
    let v = KIT.get_file("payload/arch/VERSION").and_then(|f| f.contents_utf8()).unwrap_or_default().trim();
    assert_eq!(v, env!("CARGO_PKG_VERSION"));
}
