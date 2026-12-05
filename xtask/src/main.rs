mod lab;

use std::{env, error::Error, fs, path::Path, process::Command};

fn run(program: &str, args: &[&str]) -> Result<(), Box<dyn Error>> {
    let status = Command::new(program).args(args).status()?;
    if !status.success() {
        return Err(format!("{program} {} exited with {status}", args.join(" ")).into());
    }
    Ok(())
}

fn main() -> Result<(), Box<dyn Error>> {
    env::set_current_dir(Path::new(env!("CARGO_MANIFEST_DIR")).parent().unwrap())?;
    match env::args().nth(1).as_deref() {
        Some("lab") => lab::run(env::args().nth(2).as_deref()),
        Some("lint") => {
            run("stagehand", &["std"])?;
            run("stagehand", &["lint"])?;
            run("stagehand", &["fmt", "--check"])
        }
        Some("test") => run("stagehand", &["unit", "--workers", "2"]),
        Some("package") => {
            run("stagehand", &["package"])?;
            let info = fs::read_to_string("Contents/mods/BetterChat/42/mod.info")?;
            let version = info
                .lines()
                .find_map(|l| l.strip_prefix("modversion="))
                .ok_or("missing modversion")?;
            let zip = format!("dist/BetterChat-{version}.zip");
            let out = Path::new("dist/Workshop/BetterChat");
            if out.exists() {
                fs::remove_dir_all(out)?;
            }
            fs::create_dir_all(out)?;
            run("unzip", &["-q", &zip, "-d", out.to_str().unwrap()])?;
            fs::copy("workshop/workshop.txt", out.join("workshop.txt"))?;
            // The game's uploader shows this image on the Workshop page.
            fs::copy("workshop/preview.png", out.join("preview.png"))?;
            Ok(())
        }
        _ => Err(
            "usage: cargo xtask <lint|test|package|lab [player|peer|scroll|words|tabs|look|focus]>"
                .into(),
        ),
    }
}
