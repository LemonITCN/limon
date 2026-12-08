//! 发布清单与安装包命名。

/// 组件：server / worker / control。
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Component {
    Server,
    Worker,
    Control,
}

impl Component {
    pub fn as_str(self) -> &'static str {
        match self {
            Component::Server => "server",
            Component::Worker => "worker",
            Component::Control => "control",
        }
    }
    pub fn parse(s: &str) -> Option<Self> {
        match s {
            "server" => Some(Component::Server),
            "worker" => Some(Component::Worker),
            "control" => Some(Component::Control),
            _ => None,
        }
    }
}

/// 发布文件名：`limon-<组件>-<版本>-<平台>-<架构>.<后缀>`，例如
/// `limon-worker-0.1.12-linux-x86_64.tar.gz`、`limon-control-0.1.12-macos-universal.zip`、
/// `limon-control-0.1.12-android.apk`。返回（组件, 版本, 平台, 架构, 后缀）。
pub fn parse_asset_name(name: &str) -> Option<(Component, String, String, String, String)> {
    let rest = name.strip_prefix("limon-")?;
    let (comp, rest) = rest.split_once('-')?;
    let comp = Component::parse(comp)?;
    let (version, rest) = rest.split_once('-')?;
    if !version.chars().next()?.is_ascii_digit() {
        return None;
    }
    let (stem, ext) = split_ext(rest)?;
    let (os, arch) = match stem.split_once('-') {
        Some((o, a)) => (o.to_string(), a.to_string()),
        None => (stem.to_string(), String::new()),
    };
    Some((comp, version.to_string(), os, arch, ext.to_string()))
}

/// 有头版安装包：`Limon-Worker-App-<版本>-<平台>[-<架构>].<后缀>`，例如
/// `Limon-Worker-App-0.1.8-macos.zip`、`Limon-Worker-App-0.1.8-windows-x86_64.zip`、`Limon-Worker-App-0.1.8-linux-x86_64.deb`。
/// 只认 worker 的（Server 有头版不经服务器镜像）。返回（版本, 平台, 架构, 后缀）。
pub fn parse_worker_app_name(name: &str) -> Option<(String, String, String, String)> {
    let rest = name.strip_prefix("Limon-Worker-App-")?;
    let (version, rest) = rest.split_once('-')?;
    if !version.chars().next()?.is_ascii_digit() {
        return None;
    }
    let (stem, ext) = split_ext(rest)?;
    let (os, arch) = match stem.split_once('-') {
        Some((o, a)) => (o.to_string(), a.to_string()),
        None => (stem.to_string(), String::new()),
    };
    Some((version.to_string(), os, arch, ext.to_string()))
}

/// 发布文件属于哪个组件（含 worker 有头版安装包）。
pub fn asset_component(name: &str) -> Option<Component> {
    parse_asset_name(name).map(|(c, ..)| c).or_else(|| parse_worker_app_name(name).map(|_| Component::Worker))
}

fn split_ext(s: &str) -> Option<(&str, &str)> {
    for ext in [".tar.gz", ".zip", ".apk", ".ipa", ".dmg", ".deb", ".rpm", ".exe", ".msi", ".AppImage"] {
        if let Some(stem) = s.strip_suffix(ext) {
            return Some((stem, &ext[1..]));
        }
    }
    None
}

/// 比较 `a.b.c` 版本号。
pub fn version_newer(a: &str, b: &str) -> bool {
    let p = |s: &str| -> Vec<u64> { s.trim_start_matches('v').split('.').map(|x| x.parse().unwrap_or(0)).collect() };
    p(a) > p(b)
}

pub fn current_os() -> &'static str {
    if cfg!(target_os = "macos") {
        "macos"
    } else if cfg!(target_os = "windows") {
        "windows"
    } else {
        "linux"
    }
}

pub fn current_arch() -> &'static str {
    if cfg!(target_arch = "aarch64") {
        "aarch64"
    } else {
        "x86_64"
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn parse_app() {
        let (v, o, a, e) = parse_worker_app_name("Limon-Worker-App-0.1.8-windows-x86_64.zip").unwrap();
        assert_eq!((v.as_str(), o.as_str(), a.as_str(), e.as_str()), ("0.1.8", "windows", "x86_64", "zip"));
        let (_, o, a, e) = parse_worker_app_name("Limon-Worker-App-0.1.8-macos.zip").unwrap();
        assert_eq!((o.as_str(), a.as_str(), e.as_str()), ("macos", "", "zip"));
        assert!(parse_worker_app_name("Limon-Server-App-0.1.8-macos.zip").is_none());
        assert_eq!(asset_component("Limon-Worker-App-0.1.8-linux-x86_64.deb"), Some(Component::Worker));
    }

    #[test]
    fn parse() {
        let (c, v, o, a, e) = parse_asset_name("limon-worker-0.1.12-linux-x86_64.tar.gz").unwrap();
        assert_eq!((c, v.as_str(), o.as_str(), a.as_str(), e.as_str()), (Component::Worker, "0.1.12", "linux", "x86_64", "tar.gz"));
        let (c, _, o, a, e) = parse_asset_name("limon-control-0.1.3-android.apk").unwrap();
        assert_eq!((c, o.as_str(), a.as_str(), e.as_str()), (Component::Control, "android", "", "apk"));
        assert!(version_newer("0.1.10", "0.1.9"));
        assert!(!version_newer("0.1.9", "0.1.9"));
    }
}
