//! 工具调用的风险判定（docs/spec.md 5.3、15）。服务器用它决定是否确认；worker 用它做最后一道闸。

use serde_json::Value;

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Risk {
    /// 只读
    Read,
    /// 会改东西（确认档下要确认）
    Danger(String),
    /// 高危：即使完全信任也要确认
    High(String),
    /// 绝对禁止
    Forbidden(String),
}

impl Risk {
    pub fn reason(&self) -> &str {
        match self {
            Risk::Read => "",
            Risk::Danger(r) | Risk::High(r) | Risk::Forbidden(r) => r,
        }
    }
}

fn s<'a>(args: &'a Value, k: &str) -> &'a str {
    args.get(k).and_then(|x| x.as_str()).unwrap_or("")
}

/// 规范化路径用于比较：小写、反斜杠转正斜杠、去掉末尾斜杠。
fn norm_path(p: &str) -> String {
    let mut x = p.trim().trim_matches('"').replace('\\', "/").to_lowercase();
    while x.len() > 1 && x.ends_with('/') {
        x.pop();
    }
    x
}

const SYSTEM_DIRS: &[&str] = &[
    "/", "/system", "/bin", "/sbin", "/usr", "/usr/bin", "/usr/lib", "/usr/local", "/etc", "/boot", "/lib", "/lib64", "/var", "/opt", "/library", "/applications", "/users", "/home", "/root", "/private", "/dev",
    "c:", "c:/", "c:/windows", "c:/windows/system32", "c:/program files", "c:/program files (x86)", "c:/programdata", "c:/users",
];

/// 把路径按 worker 的规则解析成绝对路径再规范化：`~` 与相对路径都相对用户主目录，去掉 `.` 与 `..`。
/// `home` 为空（服务器端）时只做规范化。
fn resolve_path(path: &str, home: &str) -> String {
    let raw = path.trim().trim_matches('"').replace('\\', "/");
    if raw.is_empty() {
        return String::new();
    }
    let is_abs = raw.starts_with('/') || (raw.len() >= 2 && raw.as_bytes()[1] == b':');
    let full = if home.is_empty() {
        raw
    } else if raw == "~" || raw.starts_with("~/") {
        format!("{}{}", home.replace('\\', "/"), &raw[1..])
    } else if !is_abs {
        format!("{}/{}", home.replace('\\', "/"), raw)
    } else {
        raw
    };
    let (prefix, rest) = if full.len() >= 2 && full.as_bytes()[1] == b':' { (full[..2].to_string(), full[2..].to_string()) } else { (String::new(), full.clone()) };
    let abs = rest.starts_with('/');
    let mut parts: Vec<&str> = Vec::new();
    for seg in rest.split('/') {
        match seg {
            "" | "." => {}
            ".." if parts.last().is_some_and(|l| *l != "..") => {
                parts.pop();
            }
            ".." if abs => {}
            x => parts.push(x),
        }
    }
    let joined = parts.join("/");
    let out = if abs { format!("{prefix}/{joined}") } else if prefix.is_empty() { joined } else { format!("{prefix}{joined}") };
    norm_path(&out)
}

/// 路径是不是系统目录本身、用户主目录本身或 Limon 自己的数据目录。`home` 由 worker 传入（服务器端为空）。
pub fn forbidden_path(path: &str, home: &str, limon_dirs: &[String]) -> Option<String> {
    if path.trim().is_empty() {
        return None;
    }
    let p = resolve_path(path, home);
    if p.is_empty() {
        return None;
    }
    if SYSTEM_DIRS.contains(&p.as_str()) || p == "~" || p == "$home" || p == "%userprofile%" {
        return Some(format!("{path} 是系统目录或用户主目录"));
    }
    if !home.is_empty() && p == norm_path(home) {
        return Some(format!("{path} 是用户主目录"));
    }
    for d in limon_dirs {
        let d = norm_path(d);
        if !d.is_empty() && (p == d || p.starts_with(&format!("{d}/"))) {
            return Some("不能操作 Limon 自己的数据目录".into());
        }
    }
    None
}

/// 判定一条命令（`limon_dirs` 为 worker 自己的数据目录，服务器端传空）。
pub fn classify_command_in(cmd: &str, limon_dirs: &[String]) -> Risk {
    let c = cmd.to_lowercase().replace('\\', "/");
    let stops = ["kill", "pkill", "killall", "taskkill", "stop-process", "launchctl unload", "launchctl bootout", "systemctl stop", "systemctl disable", "schtasks /end", "schtasks /delete", "uninstall-service", "leave"];
    if c.contains("limon-worker") && stops.iter().any(|k| c.contains(k)) {
        return Risk::Forbidden("不能关闭或卸载 Limon Worker 自己".into());
    }
    if c.contains("worker.json") || limon_dirs.iter().map(|d| norm_path(d)).any(|d| !d.is_empty() && c.contains(&d)) {
        return Risk::Forbidden("不能操作 Limon 自己的数据目录".into());
    }
    classify_command(cmd)
}

/// 判定一条命令。
pub fn classify_command(cmd: &str) -> Risk {
    let c = cmd.to_lowercase();
    let c = c.split_whitespace().collect::<Vec<_>>().join(" ");
    let has = |pats: &[&str]| pats.iter().any(|p| c.contains(p));
    // 绝对禁止：抹盘、格式化、改分区、删根目录
    if has(&[
        "mkfs", "wipefs", "fdisk", "sfdisk", "parted ", "sgdisk", "gdisk ", "diskutil erase", "diskutil partitiondisk", "diskutil zerodisk", "diskutil secureerase", "diskutil apfs deletecontainer",
        "diskpart", "format-volume", "clear-disk", "initialize-disk", "remove-partition", "cipher /w", "of=/dev/sd", "of=/dev/nvme", "of=/dev/disk", "of=/dev/hd", "of=/dev/vd", "of=/dev/mmcblk",
        "> /dev/sd", ">/dev/sd", "> /dev/nvme", ":(){", "rm -rf --no-preserve-root", "shred /dev/",
    ]) || is_format_drive(&c)
        || deletes_root(&c)
    {
        return Risk::Forbidden("格式化磁盘、改分区或删除系统 / 用户主目录的操作不允许执行".into());
    }
    // 高危：即使完全信任也要确认
    let high: &[(&[&str], &str)] = &[
        (&["shutdown", "reboot", "poweroff", "halt", "init 0", "init 6", "restart-computer", "stop-computer", "logoff", "systemctl poweroff", "systemctl reboot", "osascript -e 'tell app \"system events\" to shut down"], "关机、重启或注销"),
        (&["rm -r", "rm -fr", "rm -rf", "rmdir /s", "rd /s", "remove-item -recurse", "remove-item -r ", "del /s", "find . -delete", "-delete", "xargs rm"], "可能一次删除大量文件"),
        (&["reg add", "reg delete", "reg import", "set-itemproperty", "new-itemproperty", "remove-itemproperty", "hklm:", "hkey_local_machine", "defaults write /library", "sysctl -w", "bcdedit", "csrutil", "spctl", "nvram", "pmset", "scutil --set", "systemsetup", "gsettings set"], "修改系统设置或注册表"),
        (&["passwd", "chpasswd", "net user", "usermod", "userdel", "useradd", "adduser", "deluser", "dscl", "sysadminctl", "new-localuser", "remove-localuser", "set-localuser", "visudo", "/etc/sudoers"], "修改系统账号或密码"),
        (&["iptables", "ip6tables", "nft ", "ufw ", "firewall-cmd", "netsh", "networksetup", "set-netfirewall", "new-netfirewall", "pfctl", "route add", "route delete", "ip route", "ifconfig ", "ip link set", "nmcli"], "修改防火墙或网络配置"),
        (&["apt install", "apt-get install", "apt remove", "apt-get remove", "apt purge", "dpkg -i", "dpkg -r", "yum install", "yum remove", "dnf install", "dnf remove", "pacman -s", "pacman -r", "zypper ", "rpm -i", "rpm -e", "brew uninstall", "choco install", "choco uninstall", "winget install", "winget uninstall", "msiexec", "snap install", "snap remove"], "安装或卸载系统软件"),
        (&["systemctl stop", "systemctl disable", "systemctl mask", "service stop", "launchctl unload", "launchctl bootout", "launchctl remove", "sc stop", "sc delete", "sc config", "stop-service", "set-service", "kill -9 1", "killall", "pkill", "taskkill"], "停止服务或结束系统进程"),
        (&["chmod -r", "chown -r", "chmod 777 /", "takeown", "icacls"], "批量修改权限"),
        (&["crontab -r", "schtasks /delete"], "删除计划任务"),
    ];
    for (pats, why) in high {
        if has(pats) {
            return Risk::High(format!("{why}，需要你确认"));
        }
    }
    if is_readonly_command(&c) {
        return Risk::Read;
    }
    Risk::Danger("会修改系统或文件的命令".into())
}

fn is_format_drive(c: &str) -> bool {
    // Windows: format c: / format d: /q
    c.split(['&', ';', '|']).any(|part| {
        let p = part.trim();
        p.starts_with("format ") && p.len() >= 9 && p.as_bytes().get(8) == Some(&b':')
    })
}

fn deletes_root(c: &str) -> bool {
    for part in c.split(['&', ';', '|']) {
        let p = part.trim();
        let is_rm = p.starts_with("rm ") || p.starts_with("sudo rm ") || p.starts_with("remove-item ") || p.starts_with("del ") || p.starts_with("rd ") || p.starts_with("rmdir ");
        if !is_rm {
            continue;
        }
        for tok in p.split_whitespace().skip(1) {
            if tok.starts_with('-') || tok.starts_with('/') && tok.len() == 2 && !tok.starts_with("//") {
                continue;
            }
            let t = norm_path(tok.trim_end_matches('*').trim_end_matches('/'));
            let t = if t.is_empty() { "/".to_string() } else { t };
            if SYSTEM_DIRS.contains(&t.as_str()) || t == "~" || t == "$home" || t == "%userprofile%" || t == "/*" || t == "c:/*" {
                return true;
            }
        }
    }
    false
}

/// 只读命令白名单（整条命令的每一段都要在名单里，且没有重定向写文件）。
fn is_readonly_command(c: &str) -> bool {
    if c.contains(" > ") || c.contains(">>") || c.contains("tee ") || c.contains("$(") || c.contains('`') {
        return false;
    }
    const RO: &[&str] = &[
        "ls", "dir", "pwd", "cd", "whoami", "id", "hostname", "uname", "date", "uptime", "df", "du", "free", "ps", "top -l 1", "top -bn1", "cat", "head", "tail", "less", "more", "wc", "grep", "rg", "egrep", "find", "which", "where", "whereis", "type", "file", "stat",
        "echo", "printf", "env", "printenv", "sort", "uniq", "cut", "awk", "sed -n", "jq", "tree", "lsblk", "lscpu", "lsusb", "lspci", "ip addr", "ip a", "ip route show", "ifconfig", "ipconfig", "netstat", "ss", "lsof", "nslookup", "dig", "ping", "traceroute", "curl -s", "curl -i", "curl -I",
        "git status", "git log", "git diff", "git show", "git branch", "git remote", "sw_vers", "system_profiler", "diskutil list", "diskutil info", "mdls", "mdfind", "defaults read", "systeminfo", "ver", "tasklist", "wmic", "get-childitem", "get-content", "get-process", "get-service", "get-item",
        "get-computerinfo", "get-volume", "get-disk", "get-netipaddress", "get-date", "test-path", "select-string", "measure-object", "format-table", "format-list", "select-object", "where-object", "sort-object", "python --version", "python3 --version", "node -v", "node --version", "java -version", "go version",
        "cargo --version", "npm -v", "npm ls", "pip list", "pip show", "brew list", "brew info", "apt list", "dpkg -l", "rpm -qa", "systemctl status", "systemctl list-units", "journalctl", "launchctl list", "sc query", "nproc", "vm_stat", "sysctl -n", "getconf", "locale", "timedatectl", "hostnamectl",
    ];
    let segs: Vec<&str> = c.split(['|', ';', '&']).map(|x| x.trim()).filter(|x| !x.is_empty()).collect();
    !segs.is_empty()
        && segs.iter().all(|seg| {
            let seg = seg.strip_prefix("sudo ").unwrap_or(seg);
            if seg.starts_with("find ") && (seg.contains("-delete") || seg.contains("-exec") || seg.contains("-ok")) {
                return false;
            }
            if seg.starts_with("sed ") && !seg.starts_with("sed -n") {
                return false;
            }
            RO.iter().any(|r| seg == *r || seg.starts_with(&format!("{r} ")))
        })
}

/// 判定 worker 内置工具。`home` / `limon_dirs` 由 worker 传入（服务器端传空）。
pub fn classify_tool(tool: &str, args: &Value, home: &str, limon_dirs: &[String]) -> Risk {
    let path_check = |key: &str| forbidden_path(s(args, key), home, limon_dirs);
    match tool {
        "read_file" | "list_dir" | "search_files" | "fs_list" => {
            // Limon 自己的数据目录不可读（里面有密钥）
            let p = resolve_path(s(args, "path"), home);
            for d in limon_dirs {
                let d = norm_path(d);
                if !d.is_empty() && (p == d || p.starts_with(&format!("{d}/"))) {
                    return Risk::Forbidden("不能读取 Limon 自己的数据目录".into());
                }
            }
            Risk::Read
        }
        "download_file" => {
            let p = s(args, "path");
            match forbidden_path(p, home, limon_dirs) {
                Some(r) if !p.is_empty() => Risk::Forbidden(r),
                _ => Risk::Danger(format!("保存文件 {}", if p.is_empty() { s(args, "name") } else { p })),
            }
        }
        "list_displays" | "screenshot" | "system_info" | "list_processes" | "clipboard_read" | "wait" => Risk::Read,
        "run_command" => classify_command_in(s(args, "command"), limon_dirs),
        "write_file" | "edit_file" => match path_check("path") {
            Some(r) => Risk::Forbidden(r),
            None => Risk::Danger(format!("修改文件 {}", s(args, "path"))),
        },
        "move_path" => match path_check("from").or_else(|| path_check("to")) {
            Some(r) => Risk::Forbidden(r),
            None => Risk::Danger(format!("移动 {} 到 {}", s(args, "from"), s(args, "to"))),
        },
        "delete_path" => {
            if let Some(r) = path_check("path") {
                return Risk::Forbidden(r);
            }
            let p = s(args, "path").trim_end_matches(['/', '\\']);
            let name = p.rsplit(['/', '\\']).next().unwrap_or("");
            if name.contains('*') || !name.contains('.') || args.get("is_dir").and_then(|x| x.as_bool()).unwrap_or(false) {
                Risk::High(format!("删除 {}（可能是整个目录），需要你确认", s(args, "path")))
            } else {
                Risk::Danger(format!("删除 {}", s(args, "path")))
            }
        }
        "kill_process" => Risk::High(format!("结束进程 {}，需要你确认", args.get("pid").map(|p| p.to_string()).unwrap_or_default())),
        "mouse" | "keyboard" => Risk::Danger("操作鼠标键盘".into()),
        "open" => Risk::Danger(format!("打开 {}", s(args, "target"))),
        "clipboard_write" => Risk::Danger("写剪贴板".into()),
        _ => Risk::Danger("未知操作".into()),
    }
}

/// 按档位决定：Ok(true) 直接执行，Ok(false) 要确认，Err 拒绝。
pub fn decide(risk: &Risk, permission: crate::api::Permission) -> Result<bool, String> {
    use crate::api::Permission::*;
    match (risk, permission) {
        (Risk::Forbidden(r), _) => Err(r.clone()),
        (Risk::Read, _) => Ok(true),
        (_, Readonly) => Err("当前是只读档位，不能执行会修改东西的操作".into()),
        (Risk::High(_), _) => Ok(false),
        (Risk::Danger(_), Confirm) => Ok(false),
        (Risk::Danger(_), Full) => Ok(true),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn commands() {
        assert!(matches!(classify_command("ls -la ~/Downloads"), Risk::Read));
        assert!(matches!(classify_command("df -h | sort"), Risk::Read));
        assert!(matches!(classify_command("sudo mkfs.ext4 /dev/sdb1"), Risk::Forbidden(_)));
        assert!(matches!(classify_command("rm -rf /"), Risk::Forbidden(_)));
        assert!(matches!(classify_command("rm -rf ~"), Risk::Forbidden(_)));
        assert!(matches!(classify_command("format d: /q"), Risk::Forbidden(_)));
        assert!(matches!(classify_command("diskutil eraseDisk APFS X disk2"), Risk::Forbidden(_)));
        assert!(matches!(classify_command("sudo shutdown -h now"), Risk::High(_)));
        assert!(matches!(classify_command("rm -rf ./build"), Risk::High(_)));
        assert!(matches!(classify_command("rm a.txt"), Risk::Danger(_)));
        assert!(matches!(classify_command("find . -name x -delete"), Risk::High(_)));
        assert!(matches!(classify_command("echo hi > a.txt"), Risk::Danger(_)));
        assert!(matches!(classify_command("Get-ChildItem C:\\Users"), Risk::Read));
        assert!(matches!(classify_command_in("pkill -f limon-worker", &[]), Risk::Forbidden(_)));
        assert!(matches!(classify_command_in("cat ~/.local/share/limon-worker/worker.json", &[]), Risk::Forbidden(_)));
        assert!(matches!(classify_command_in("ls /var/lib/limon-worker", &["/var/lib/limon-worker".into()]), Risk::Forbidden(_)));
    }

    #[test]
    fn tools() {
        assert!(matches!(classify_tool("delete_path", &json!({"path": "/Users/a/Downloads"}), "", &[]), Risk::High(_)));
        assert!(matches!(classify_tool("delete_path", &json!({"path": "/Users/a/x.txt"}), "", &[]), Risk::Danger(_)));
        assert!(matches!(classify_tool("delete_path", &json!({"path": "/Users/a"}), "/Users/a", &[]), Risk::Forbidden(_)));
        assert!(matches!(classify_tool("write_file", &json!({"path": "C:\\Windows"}), "", &[]), Risk::Forbidden(_)));
        assert!(matches!(classify_tool("read_file", &json!({"path": "/var/lib/limon-worker/worker.json"}), "", &["/var/lib/limon-worker".into()]), Risk::Forbidden(_)));
        assert_eq!(decide(&Risk::High("x".into()), crate::api::Permission::Full), Ok(false));
        assert!(decide(&Risk::Danger("x".into()), crate::api::Permission::Readonly).is_err());
    }

    #[test]
    fn relative_paths() {
        let home = "/Users/a";
        let dirs = vec!["/Users/a/.limon".to_string()];
        assert!(matches!(classify_tool("delete_path", &json!({"path": "."}), home, &dirs), Risk::Forbidden(_)));
        assert!(matches!(classify_tool("delete_path", &json!({"path": "docs/.."}), home, &dirs), Risk::Forbidden(_)));
        assert!(matches!(classify_tool("delete_path", &json!({"path": ".."}), home, &dirs), Risk::Forbidden(_)));
        assert!(matches!(classify_tool("delete_path", &json!({"path": "~/"}), home, &dirs), Risk::Forbidden(_)));
        assert!(matches!(classify_tool("read_file", &json!({"path": ".limon/worker.json"}), home, &dirs), Risk::Forbidden(_)));
        assert!(matches!(classify_tool("list_dir", &json!({"path": "docs/../.limon"}), home, &dirs), Risk::Forbidden(_)));
        assert!(matches!(classify_tool("read_file", &json!({"path": "docs/a.txt"}), home, &dirs), Risk::Read));
        assert!(matches!(classify_tool("write_file", &json!({"path": "C:\\Users\\b\\..\\..\\Windows"}), "C:\\Users\\b", &[]), Risk::Forbidden(_)));
        assert_eq!(resolve_path("docs/./x/../a.txt", home), "/users/a/docs/a.txt");
    }
}
