use std::error::Error;
use std::fs::File;
use std::io::{self, BufReader, BufWriter, Cursor, Read, Write};
use std::process::ExitCode;

use burl_polish::{decode, encode, polish, Params};

const USAGE: &str = "usage: burl-polish [--radius PX] [--sigma PX] [--opacity 0-1] [--offset X,Y] [INPUT|-] [OUTPUT|-]
Rounds a PNG's corners and drops a soft shadow behind it; stdin and stdout by default.";

fn number(flag: &str, value: Option<String>) -> Result<f32, Box<dyn Error>> {
    let value = value.ok_or_else(|| format!("{flag} needs a value"))?;
    let n: f32 = value
        .parse()
        .map_err(|_| format!("{flag}: not a number: {value}"))?;
    if !n.is_finite() || n < 0.0 && flag != "--offset" {
        return Err(format!("{flag}: out of range: {value}").into());
    }
    Ok(n)
}

fn run() -> Result<(), Box<dyn Error>> {
    let mut params = Params::default();
    let mut paths = Vec::new();
    let mut args = std::env::args().skip(1);
    while let Some(arg) = args.next() {
        match arg.as_str() {
            "-h" | "--help" => {
                println!("{USAGE}");
                return Ok(());
            }
            "--radius" => params.radius = number(&arg, args.next())?,
            "--sigma" => params.sigma = number(&arg, args.next())?,
            "--opacity" => params.opacity = number(&arg, args.next())?.min(1.0),
            "--offset" => {
                let value = args.next().ok_or("--offset needs X,Y")?;
                let (x, y) = value.split_once(',').ok_or("--offset needs X,Y")?;
                params.offset_x = number("--offset", Some(x.to_owned()))?;
                params.offset_y = number("--offset", Some(y.to_owned()))?;
            }
            _ if arg.starts_with("--") => {
                return Err(format!("unknown option {arg}\n{USAGE}").into())
            }
            _ => paths.push(arg),
        }
    }
    if paths.len() > 2 {
        return Err(USAGE.into());
    }

    let image = match paths.first().map(String::as_str) {
        None | Some("-") => {
            let mut bytes = Vec::new();
            io::stdin().lock().read_to_end(&mut bytes)?;
            decode(Cursor::new(bytes))?
        }
        Some(path) => decode(BufReader::new(File::open(path)?))?,
    };
    let polished = polish(&image, &params);
    match paths.get(1).map(String::as_str) {
        None | Some("-") => {
            let mut out = BufWriter::new(io::stdout().lock());
            encode(&polished, &mut out)?;
            out.flush()?;
        }
        Some(path) => {
            let mut out = BufWriter::new(File::create(path)?);
            encode(&polished, &mut out)?;
            out.flush()?;
        }
    }
    Ok(())
}

fn main() -> ExitCode {
    match run() {
        Ok(()) => ExitCode::SUCCESS,
        Err(e) => {
            eprintln!("burl-polish: {e}");
            ExitCode::FAILURE
        }
    }
}
