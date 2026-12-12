// nits: control your monitor over DDC/CI. Talks DDC/CI (MCCS VCP codes) to every attached monitor.
//   nits                     list monitors + brightness/contrast/volume/input
//   nits get <feature>       e.g. nits get brightness
//   nits set <feature> <v>   e.g. nits set brightness 40 | nits set input usbc | nits set 0xd6 4
//   nits list                monitor indexes and names only
//   nits caps                raw capabilities string (what the monitor says it supports)
//   nits -d <n> ...          only monitor n (index from `nits`)
use ddc_hi::{Ddc, Display};

const FEATURES: &[(&str, u8)] = &[
    ("brightness", 0x10), ("contrast", 0x12), ("input", 0x60), ("sharpness", 0x87),
    ("red", 0x16), ("green", 0x18), ("blue", 0x1A), ("preset", 0x14), ("mode", 0xDC),
    ("autobright", 0x66), ("language", 0xCC), ("power", 0xD6), ("firmware", 0xC9), ("refresh", 0xAE),
    ("reset", 0x04), ("reset-picture", 0x05), ("reset-color", 0x08),
];
// ponytail: U2725QE input codes, from its capabilities string (`nits caps`, vcp 60).
const INPUTS: &[(&str, u16)] = &[("tb", 0x19), ("usbc", 0x19), ("dp", 0x0F), ("hdmi", 0x11)];

fn num(s: &str) -> Option<u16> {
    s.strip_prefix("0x").map_or_else(|| s.parse().ok(), |h| u16::from_str_radix(h, 16).ok())
}

fn feature(s: &str) -> Result<u8, String> {
    FEATURES.iter().find(|(n, _)| *n == s).map(|f| f.1)
        .or_else(|| num(s).and_then(|v| u8::try_from(v).ok()))
        .ok_or_else(|| format!("unknown feature '{s}' (try: brightness contrast volume input power, or a hex VCP code)"))
}

fn value(code: u8, s: &str) -> Result<u16, String> {
    let named = if code == 0x60 { INPUTS.iter().find(|(n, _)| *n == s).map(|i| i.1) } else { None };
    named.or_else(|| num(s)).ok_or_else(|| format!("bad value '{s}'"))
}

fn run(args: &[String]) -> Result<(), String> {
    let (only, args) = match args {
        [d, n, rest @ ..] if d == "-d" => (Some(n.parse::<usize>().map_err(|_| "bad -d index")?), rest),
        _ => (None, args),
    };
    let mut displays: Vec<_> = Display::enumerate().into_iter().enumerate()
        .filter(|(i, _)| only.map_or(true, |o| o == *i)).collect();
    if let (Some(o), true) = (only, displays.is_empty()) { return Err(format!("no monitor {o} (see `nits list`)")); }
    if displays.is_empty() { return Err("no DDC/CI monitors found (is DDC/CI enabled in the monitor's OSD menu?)".into()); }

    for (i, d) in &mut displays {
        let name = d.info.model_name.clone().unwrap_or_else(|| d.info.id.clone());
        let h = &mut d.handle;
        let r = match args {
            [] => {
                println!("[{i}] {name}");
                for (n, c) in FEATURES.iter().take(3) {
                    match h.get_vcp_feature(*c) {
                        // ponytail: Dell mirrors the input code in both bytes (0x1919), so show the low byte.
                        Ok(v) if *c == 0x60 => println!("    {n:<10} 0x{:02X}", v.value() & 0xFF),
                        Ok(v) => println!("    {n:<10} {} / {}", v.value(), v.maximum()),
                        Err(e) => println!("    {n:<10} error: {e}"),
                    }
                }
                Ok(())
            }
            [cmd] if cmd == "list" => { println!("[{i}] {name}"); Ok(()) }
            [cmd] if cmd == "caps" => h.capabilities_string()
                .map(|c| println!("[{i}] {name}\n{}", String::from_utf8_lossy(&c))),
            [cmd, f] if cmd == "get" => h.get_vcp_feature(feature(f)?)
                .map(|v| println!("[{i}] {name}: {} / {}", v.value(), v.maximum())),
            [cmd, f, v] if cmd == "set" => { let c = feature(f)?; h.set_vcp_feature(c, value(c, v)?) }
            _ => return Err("usage: nits [-d n] [get <feature> | set <feature> <value>]".into()),
        };
        r.map_err(|e| format!("[{i}] {name}: {e}"))?;
    }
    Ok(())
}

fn main() {
    let args: Vec<String> = std::env::args().skip(1).collect();
    if let Err(e) = run(&args) { eprintln!("nits: {e}"); std::process::exit(1); }
}

#[test]
fn parsing() {
    assert_eq!(feature("brightness"), Ok(0x10));
    assert_eq!(feature("0xd6"), Ok(0xD6));
    assert!(feature("nope").is_err() && feature("0x1ff").is_err());
    assert_eq!(value(0x60, "usbc"), Ok(0x19));
    assert_eq!(value(0x10, "40"), Ok(40));
    assert!(value(0x10, "usbc").is_err());
}
