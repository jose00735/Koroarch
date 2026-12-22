#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]

use cpui::{Bitmap, Options};

fn main() -> Result<(), cpui::Error> {
    let mut args = std::env::args().skip(1);
    if args.next().as_deref() == Some("--studio") {
        std::process::exit(koroarch::studio::main(args));
    }
    let theme = koroarch::matrix_theme();
    let mut options = Options::new("Koroarch").size(1080, 740).min_size(900, 620).centered().theme(theme);
    if let Ok(icon) = Bitmap::from_png(include_bytes!("../icon.png")) {
        options = options.icon(icon);
    }
    cpui::run(options, koroarch::Koroarch::start())
}
