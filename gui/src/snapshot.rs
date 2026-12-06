//! --smoke-test: proves a window opens and renders, and leaves a screenshot for CI to keep.

use std::fs::File;
use std::io::BufWriter;
use std::path::{Path, PathBuf};
use std::time::Duration;

use slint::ComponentHandle;

/// Long enough for the first frames and for quick network answers to show.
const DELAY: Duration = Duration::from_millis(2500);

/// After DELAY, saves the window as a PNG and calls `done`, which should end the event loop.
pub fn schedule<C: ComponentHandle + 'static>(
    component: &C,
    path: PathBuf,
    done: impl FnOnce() + 'static,
) {
    let weak = component.as_weak();
    slint::Timer::single_shot(DELAY, move || {
        if let Some(component) = weak.upgrade() {
            let window = component.window();
            eprintln!(
                "psychopy_linux_installer_gui: smoke test: window {}x{} at scale {}",
                window.size().width,
                window.size().height,
                window.scale_factor()
            );
            match component.window().take_snapshot() {
                Ok(buffer) => {
                    if let Err(e) =
                        save_png(&path, buffer.width(), buffer.height(), buffer.as_bytes())
                    {
                        eprintln!(
                            "psychopy_linux_installer_gui: cannot save '{}': {e}",
                            path.display()
                        );
                    }
                }
                Err(e) => eprintln!("psychopy_linux_installer_gui: cannot take a screenshot: {e}"),
            }
        }
        done();
    });
}

fn save_png(path: &Path, width: u32, height: u32, rgba: &[u8]) -> Result<(), String> {
    let file = File::create(path).map_err(|e| e.to_string())?;
    let mut encoder = png::Encoder::new(BufWriter::new(file), width, height);
    encoder.set_color(png::ColorType::Rgba);
    encoder.set_depth(png::BitDepth::Eight);
    let mut writer = encoder.write_header().map_err(|e| e.to_string())?;
    writer.write_image_data(rgba).map_err(|e| e.to_string())
}
