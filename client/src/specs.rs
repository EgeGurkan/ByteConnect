//! What this device is made of: system, processor, graphics, memory and the version of the app. It is looked
//! up once after the start. The engine keeps it and tells it to devices that this one knows, when their user
//! opens "Info" (see `link`).
use serde_json::{json, Value};
use std::sync::Mutex;

static SPECS: Mutex<Value> = Mutex::new(Value::Null);

/// Null until the device was looked at.
pub fn get() -> Value {
    #[allow(unused_mut)]
    let mut v = SPECS.lock().unwrap().clone();
    #[cfg(not(target_os = "android"))]
    if v.is_object() {
        if let Some(p) = power() {
            v["power"] = p;
        }
    }
    v
}

fn keep(mut v: Value) {
    if !v.is_object() {
        return;
    }
    v["version"] = json!(crate::VERSION);
    *SPECS.lock().unwrap() = v;
}

/// Looks once, beside everything else: some of it takes a moment.
#[cfg(not(target_os = "android"))]
pub fn look() {
    std::thread::spawn(|| keep(scan()));
}

/// On Android only the app itself can ask the system (`DeviceSpecs.kt`).
#[cfg(target_os = "android")]
pub fn told(text: &str) {
    keep(serde_json::from_str(text).unwrap_or_default());
}

#[cfg(not(target_os = "android"))]
fn scan() -> Value {
    use hbb_common::sysinfo::System;
    let mut system = System::new();
    system.refresh_memory();
    system.refresh_cpu();
    let first = system.cpus().first();
    #[allow(unused_mut)]
    let mut v = json!({
        "os": system.long_os_version().unwrap_or_default(),
        "build": system.kernel_version().unwrap_or_default(),
        "cpu": {
            "name": cpu_name(first.map(|c| c.brand()).unwrap_or_default()),
            "cores": num_cpus::get_physical(),
            "threads": num_cpus::get(),
            "mhz": first.map(|c| c.frequency()).unwrap_or_default(),
        },
        "gpus": [],
        "ram": { "bytes": system.total_memory() },
    });
    #[cfg(windows)]
    {
        if let Some((os, build)) = win::system() {
            (v["os"], v["build"]) = (json!(os), json!(build));
        }
        if let Some(mhz) = win::base_mhz() {
            v["cpu"]["mhz"] = json!(mhz);
        }
        v["gpus"] = without_onboard(win::graphics()).into_iter().map(|(name, vram, shared)| json!({ "name": name, "vram": vram, "shared": shared })).collect();
        let ram = memory(&win::firmware_tables());
        if ram["bytes"].as_u64().unwrap_or(0) > 0 {
            v["ram"] = ram;
        }
    }
    if let Some(p) = power() {
        v["power"] = p;
    }
    v
}

#[cfg(not(target_os = "android"))]
fn power() -> Option<Value> {
    #[cfg(windows)]
    {
        return win::power();
    }
    #[cfg(target_os = "linux")]
    {
        return linux_power();
    }
    #[cfg(not(any(windows, target_os = "linux")))]
    {
        None
    }
}

/// Windows tells whether a battery is present (`BatteryFlag & 128 == 0`) and its percentage (0..=100).
/// Desktop PCs report no system battery (128) or unknown percentage (255).
#[cfg_attr(not(windows), allow(dead_code))]
fn windows_power(flag: u8, percent: u8) -> Value {
    if flag == 255 || (flag & 128) != 0 || percent > 100 {
        json!({ "battery": false })
    } else {
        json!({ "battery": true, "percent": percent, "charging": (flag & 8) != 0 })
    }
}

#[cfg(target_os = "linux")]
fn linux_power() -> Option<Value> {
    let dir = std::fs::read_dir("/sys/class/power_supply").ok()?;
    for entry in dir.flatten() {
        let path = entry.path();
        let kind = std::fs::read_to_string(path.join("type")).unwrap_or_default();
        if kind.trim().eq_ignore_ascii_case("Battery") {
            if let Ok(cap) = std::fs::read_to_string(path.join("capacity")) {
                if let Ok(percent) = cap.trim().parse::<u8>() {
                    if percent <= 100 {
                        let status = std::fs::read_to_string(path.join("status")).unwrap_or_default();
                        let charging = status.trim().eq_ignore_ascii_case("Charging");
                        return Some(json!({ "battery": true, "percent": percent, "charging": charging }));
                    }
                }
            }
        }
    }
    Some(json!({ "battery": false }))
}

/// "AMD Ryzen 9 9950X3D 16-Core Processor" says the cores a second time, and others their speed.
#[cfg_attr(target_os = "android", allow(dead_code))]
fn cpu_name(brand: &str) -> String {
    let s = brand.replace("(R)", "").replace("(TM)", "").replace("(tm)", "");
    let s = s.split(" @ ").next().unwrap_or_default();
    let words = s.split_whitespace().filter(|w| !w.ends_with("-Core") && !matches!(*w, "CPU" | "Processor"));
    words.collect::<Vec<_>>().join(" ")
}

/// Windows 11 still calls itself "Windows 10" in the registry. Only the number of the build tells the two apart.
#[cfg_attr(not(windows), allow(dead_code))]
fn windows_name(product: &str, build: u32, release: &str) -> String {
    let name = if build >= 22000 { product.replacen("Windows 10", "Windows 11", 1) } else { product.to_owned() };
    format!("{name} {release}").trim().to_owned()
}

/// The graphics inside of the processor (name, memory, whether it shares the RAM) counts only without a card.
#[cfg_attr(not(windows), allow(dead_code))]
fn without_onboard(mut all: Vec<(String, u64, bool)>) -> Vec<(String, u64, bool)> {
    if all.iter().any(|g| !g.2) {
        all.retain(|g| !g.2);
    }
    all
}

/// The memory modules in the tables of the firmware (SMBIOS, structures of type 17).
#[cfg_attr(not(windows), allow(dead_code))]
fn memory(tables: &[u8]) -> Value {
    let (mut at, mut sizes, mut kind, mut speeds, mut parts) = (0, Vec::<u64>::new(), "", Vec::<u64>::new(), Vec::new());
    while at + 4 <= tables.len() {
        let (typ, len) = (tables[at], tables[at + 1] as usize);
        if len < 4 || at + len > tables.len() {
            break;
        }
        let s = &tables[at..at + len];
        // The texts of a structure follow it, and an empty one ends them.
        let mut end = at + len;
        while end + 1 < tables.len() && (tables[end], tables[end + 1]) != (0, 0) {
            end += 1;
        }
        let texts: Vec<&[u8]> = tables[at + len..end.min(tables.len())].split(|b| *b == 0).collect();
        at = end + 2;
        if typ == 127 {
            break;
        }
        if typ != 17 {
            continue;
        }
        let word = |i: usize| s.get(i..i + 2).map_or(0, |b| u16::from_le_bytes([b[0], b[1]]) as u64);
        let long = |i: usize| s.get(i..i + 4).map_or(0, |b| u32::from_le_bytes([b[0], b[1], b[2], b[3]]) as u64);
        let bytes = match word(0x0c) {
            // An empty slot, or one that nobody knows.
            0 | 0xffff => continue,
            0x7fff => (long(0x1c) & 0x7fff_ffff) << 20,
            n if n & 0x8000 != 0 => (n & 0x7fff) << 10,
            n => n << 20,
        };
        sizes.push(bytes);
        kind = match s.get(0x12) {
            Some(0x18) => "DDR3",
            Some(0x1a) => "DDR4",
            Some(0x1b) => "LPDDR",
            Some(0x1c) => "LPDDR2",
            Some(0x1d) => "LPDDR3",
            Some(0x1e) => "LPDDR4",
            Some(0x22) => "DDR5",
            Some(0x23) => "LPDDR5",
            _ => "",
        };
        // How fast it runs now, or else how fast it could.
        let (now, most) = (word(0x20), word(0x15));
        speeds.push(if matches!(now, 0 | 0xffff) { most } else { now });
        let nr = s.get(0x1a).copied().unwrap_or(0) as usize;
        let part = nr.checked_sub(1).and_then(|i| texts.get(i)).copied().unwrap_or_default();
        parts.push(String::from_utf8_lossy(part).trim().to_owned());
    }
    // All modules run as fast as the slowest one.
    let mhz = speeds.iter().copied().filter(|s| !matches!(s, 0 | 0xffff)).min();
    let cl = parts.first().and_then(|p| latency(p, mhz?)).filter(|_| parts.iter().all(|p| *p == parts[0]));
    let same = sizes.iter().all(|s| *s == sizes[0]);
    json!({
        "bytes": sizes.iter().sum::<u64>(), "modules": sizes.len(), "each": if same { sizes.first().copied() } else { None },
        "kind": kind, "mhz": mhz, "cl": cl,
    })
}

/// Windows does not tell the CAS latency, and reading it from the module needs a driver. Most makers write it
/// into the name of the module, for the speed that is sold. A module that runs slower than that has another one.
#[cfg_attr(not(windows), allow(dead_code))]
fn latency(part: &str, mhz: u64) -> Option<u64> {
    use hbb_common::regex::Regex;
    let shapes = [
        // G.Skill F5-6000J3040G32G and F4-3200C16D-32GVK, Corsair CMK32GX5M2B5600C36, Kingston KHX3200C16D4/16GX
        (r"^F[345]-(\d{4,5})[CJ](\d{2})", 1),
        (r"^CM.*[A-Z](\d{4})[CZ](\d{2})", 1),
        (r"^KHX(\d{4})C(\d{2})", 1),
        // Kingston KF560C36BBE-32, Crucial BL16G32C16U4B
        (r"^KF[345](\d{2})[CS](\d{2})", 100),
        (r"^BL.*G(\d{2})C(\d{2})", 100),
    ];
    let (sold, cl) = shapes.iter().find_map(|(shape, times)| {
        let found = Regex::new(shape).ok()?.captures(part)?;
        Some((found[1].parse::<u64>().ok()? * times, found[2].parse::<u64>().ok()?))
    })?;
    // 3733 is sold as 37.
    (sold <= mhz + 100 && (5..=70).contains(&cl)).then_some(cl)
}

#[cfg(windows)]
mod win {
    use winapi::{
        shared::{
            dxgi::{CreateDXGIFactory1, IDXGIAdapter1, IDXGIFactory1, IID_IDXGIFactory1, DXGI_ADAPTER_DESC1, DXGI_ADAPTER_FLAG_SOFTWARE},
            winerror::SUCCEEDED,
        },
        um::{
            d3d11::{D3D11CreateDevice, ID3D11Device, D3D11_FEATURE_D3D11_OPTIONS2, D3D11_FEATURE_DATA_D3D11_OPTIONS2, D3D11_SDK_VERSION},
            d3dcommon::D3D_DRIVER_TYPE_UNKNOWN,
            unknwnbase::IUnknown,
        },
    };
    use winreg::{enums::HKEY_LOCAL_MACHINE, RegKey};

    pub fn system() -> Option<(String, String)> {
        let k = RegKey::predef(HKEY_LOCAL_MACHINE).open_subkey(r"SOFTWARE\Microsoft\Windows NT\CurrentVersion").ok()?;
        let text = |n: &str| k.get_value::<String, _>(n).unwrap_or_default();
        let build = text("CurrentBuild");
        let name = super::windows_name(&text("ProductName"), build.parse().ok()?, &text("DisplayVersion"));
        let full = match k.get_value::<u32, _>("UBR") {
            Ok(n) => format!("{build}.{n}"),
            _ => build,
        };
        Some((name, full))
    }

    pub fn base_mhz() -> Option<u32> {
        let k = RegKey::predef(HKEY_LOCAL_MACHINE).open_subkey(r"HARDWARE\DESCRIPTION\System\CentralProcessor\0").ok()?;
        k.get_value("~MHz").ok()
    }

    /// The real graphics cards with their own memory, the largest first. The registry would also name cards that
    /// are not in the computer any more, and the usual question (WMI) ends at 4 GB.
    pub fn graphics() -> Vec<(String, u64, bool)> {
        let (mut all, mut seen) = (Vec::new(), Vec::new());
        unsafe {
            let mut factory = std::ptr::null_mut();
            if !SUCCEEDED(CreateDXGIFactory1(&IID_IDXGIFactory1, &mut factory)) || factory.is_null() {
                return all;
            }
            let factory = factory as *mut IDXGIFactory1;
            for i in 0..32 {
                let mut adapter: *mut IDXGIAdapter1 = std::ptr::null_mut();
                if !SUCCEEDED((*factory).EnumAdapters1(i, &mut adapter)) || adapter.is_null() {
                    break;
                }
                let mut d: DXGI_ADAPTER_DESC1 = std::mem::zeroed();
                let known = SUCCEEDED((*adapter).GetDesc1(&mut d));
                let shared = known && d.Flags & DXGI_ADAPTER_FLAG_SOFTWARE == 0 && shares_the_ram(adapter);
                (*(adapter as *mut IUnknown)).Release();
                // A virtual display brings the card that draws for it a second time, under another number.
                let card = (d.VendorId, d.DeviceId, d.SubSysId, d.Revision);
                if !known || d.Flags & DXGI_ADAPTER_FLAG_SOFTWARE != 0 || seen.contains(&card) {
                    continue;
                }
                seen.push(card);
                let end = d.Description.iter().position(|c| *c == 0).unwrap_or(d.Description.len());
                let name = String::from_utf16_lossy(&d.Description[..end]).replace("(TM)", "").replace("(R)", "");
                let name = name.split_whitespace().collect::<Vec<_>>().join(" ");
                if !name.is_empty() {
                    all.push((name, d.DedicatedVideoMemory as u64, shared));
                }
            }
            (*(factory as *mut IUnknown)).Release();
        }
        all.sort_by(|a, b| b.1.cmp(&a.1));
        all
    }

    /// Whether it is a part of the processor. The name does not say it: "AMD Radeon Graphics" can be both.
    unsafe fn shares_the_ram(adapter: *mut IDXGIAdapter1) -> bool {
        let mut device: *mut ID3D11Device = std::ptr::null_mut();
        let made = D3D11CreateDevice(
            adapter as _, D3D_DRIVER_TYPE_UNKNOWN, std::ptr::null_mut(), 0, std::ptr::null(), 0, D3D11_SDK_VERSION,
            &mut device, std::ptr::null_mut(), std::ptr::null_mut(),
        );
        if !SUCCEEDED(made) || device.is_null() {
            return false;
        }
        let mut o: D3D11_FEATURE_DATA_D3D11_OPTIONS2 = std::mem::zeroed();
        let size = std::mem::size_of_val(&o) as u32;
        let told = (*device).CheckFeatureSupport(D3D11_FEATURE_D3D11_OPTIONS2, &mut o as *mut _ as _, size);
        (*(device as *mut IUnknown)).Release();
        SUCCEEDED(told) && o.UnifiedMemoryArchitecture != 0
    }

    /// Without the header of 8 bytes that Windows puts in front.
    pub fn firmware_tables() -> Vec<u8> {
        use windows::Win32::System::SystemInformation::{GetSystemFirmwareTable, RSMB};
        unsafe {
            let size = GetSystemFirmwareTable(RSMB, 0, None) as usize;
            let mut b = vec![0; size];
            let got = GetSystemFirmwareTable(RSMB, 0, Some(&mut b)) as usize;
            if got < 8 || got > size {
                return Vec::new();
            }
            b[8..got].to_vec()
        }
    }

    pub fn power() -> Option<serde_json::Value> {
        use windows::Win32::System::Power::{GetSystemPowerStatus, SYSTEM_POWER_STATUS};
        let mut s = SYSTEM_POWER_STATUS::default();
        unsafe { GetSystemPowerStatus(&mut s) }.ok()?;
        Some(super::windows_power(s.BatteryFlag, s.BatteryLifePercent))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn windows_11_is_not_called_10() {
        assert_eq!(windows_name("Windows 10 Home", 26300, "26H2"), "Windows 11 Home 26H2");
        assert_eq!(windows_name("Windows 10 Pro", 22000, "21H2"), "Windows 11 Pro 21H2");
        assert_eq!(windows_name("Windows 10 Pro", 19045, "22H2"), "Windows 10 Pro 22H2");
        assert_eq!(windows_name("Windows Server 2025 Standard", 26100, "24H2"), "Windows Server 2025 Standard 24H2");
        assert_eq!(windows_name("Windows 8.1 Pro", 9600, ""), "Windows 8.1 Pro");
    }

    #[test]
    fn a_processor_has_a_short_name() {
        assert_eq!(cpu_name("AMD Ryzen 9 9950X3D 16-Core Processor          "), "AMD Ryzen 9 9950X3D");
        assert_eq!(cpu_name("Intel(R) Core(TM) i7-8700K CPU @ 3.70GHz"), "Intel Core i7-8700K");
    }

    #[test]
    fn the_latency_comes_from_the_name_of_the_module() {
        assert_eq!(latency("F5-6000J3040G32G", 6000), Some(30));
        assert_eq!(latency("F4-3200C16D-32GVK", 3200), Some(16));
        assert_eq!(latency("CMK32GX5M2B5600C36", 5600), Some(36));
        assert_eq!(latency("KF560C36BBE-32", 6000), Some(36));
        assert_eq!(latency("KF437C19BBK2/16", 3733), Some(19));
        assert_eq!(latency("BL16G32C16U4B.16FE", 3200), Some(16));
        // Without XMP or EXPO it runs slower, with a latency that nobody wrote down.
        assert_eq!(latency("F5-6000J3040G32G", 4800), None);
        assert_eq!(latency("M378A1K43CB2-CTD", 2666), None);
        assert_eq!(latency("", 3200), None);
    }

    #[test]
    fn onboard_graphics_show_only_without_a_card() {
        let (card, onboard) = (("Radeon RX 7900 XTX".to_owned(), 24 << 30, false), ("Radeon Graphics".to_owned(), 2 << 30, true));
        assert_eq!(without_onboard(vec![card.clone(), onboard.clone()]), [card.clone()]);
        assert_eq!(without_onboard(vec![onboard.clone()]), [onboard]);
        assert_eq!(without_onboard(vec![card.clone(), card.clone()]).len(), 2);
        assert!(without_onboard(vec![]).is_empty());
    }

    fn module(size: u16, now: u16, part: &str) -> Vec<u8> {
        let mut s = vec![0u8; 0x28];
        (s[0], s[1], s[0x12], s[0x1a]) = (17, 0x28, 0x22, 2);
        s[0x0c..0x0e].copy_from_slice(&size.to_le_bytes());
        s[0x15..0x17].copy_from_slice(&4800u16.to_le_bytes());
        s[0x1c..0x20].copy_from_slice(&32768u32.to_le_bytes());
        s[0x20..0x22].copy_from_slice(&now.to_le_bytes());
        s.extend(format!("G Skill Intl\0{part}   \0\0").bytes());
        s
    }

    #[test]
    fn the_modules_are_read_from_the_firmware() {
        let part = "F5-6000J3040G32G";
        // Something without texts comes first, and one slot is empty.
        let t = [vec![1, 4, 0, 0, 0, 0], module(0x7fff, 6000, part), module(0, 0, ""), module(0x7fff, 6000, part)].concat();
        let v = memory(&t);
        assert_eq!((v["bytes"].as_u64(), v["modules"].as_u64(), v["each"].as_u64()), (Some(64 << 30), Some(2), Some(32 << 30)));
        assert_eq!((v["kind"].as_str(), v["mhz"].as_u64(), v["cl"].as_u64()), (Some("DDR5"), Some(6000), Some(30)));
        let v = memory(&[module(8192, 0, part), module(16384, 0, "other")].concat());
        assert_eq!((v["bytes"].as_u64(), v["mhz"].as_u64()), (Some(24 << 30), Some(4800)));
        assert!(v["each"].is_null() && v["cl"].is_null());
        // Whatever the firmware says, it is no reason to stop.
        assert_eq!(memory(&[])["bytes"], 0);
        for n in 0..t.len() {
            memory(&t[..n]);
        }
        memory(&[17, 200, 0]);
        memory(&[17, 5, 0, 0, 9]);
    }

    #[test]
    fn windows_power_separates_laptop_and_desktop() {
        assert_eq!(windows_power(128, 255), json!({ "battery": false }));
        assert_eq!(windows_power(255, 255), json!({ "battery": false }));
        assert_eq!(windows_power(0, 255), json!({ "battery": false }));
        assert_eq!(windows_power(1, 82), json!({ "battery": true, "percent": 82, "charging": false }));
        assert_eq!(windows_power(9, 45), json!({ "battery": true, "percent": 45, "charging": true }));
        assert_eq!(windows_power(8, 0), json!({ "battery": true, "percent": 0, "charging": true }));
    }

    /// `cargo test this_computer -- --nocapture` shows what others see of this one.
    #[cfg(windows)]
    #[test]
    fn this_computer_says_what_it_is() {
        let v = scan();
        println!("{v:#}");
        assert!(v["os"].as_str().unwrap().starts_with("Windows"));
        let mut cards: Vec<_> = v["gpus"].as_array().unwrap().iter().map(|g| g["name"].to_string()).collect();
        cards.dedup();
        assert_eq!(cards.len(), v["gpus"].as_array().unwrap().len());
        assert!(v["cpu"]["cores"].as_u64().unwrap() <= v["cpu"]["threads"].as_u64().unwrap());
        assert!(v["ram"]["bytes"].as_u64().unwrap() > 1 << 30);
    }
}
