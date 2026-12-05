//! 系统信息与进程。

use crate::{arg_str, fail, ok, Ctx};
use limon_proto::worker::ToolResult;
use serde_json::Value;
use sysinfo::{Disks, Networks, Pid, ProcessesToUpdate, System};

pub async fn system_info(ctx: &Ctx) -> ToolResult {
    let home = ctx.home.clone();
    let r = tokio::task::spawn_blocking(move || {
        let mut s = System::new_all();
        std::thread::sleep(std::time::Duration::from_millis(300));
        s.refresh_cpu_usage();
        let mut out = String::new();
        out.push_str(&format!("系统：{} {}（{}）\n", System::name().unwrap_or_default(), System::os_version().unwrap_or_default(), std::env::consts::ARCH));
        out.push_str(&format!("主机名：{}\n", hostname::get().map(|h| h.to_string_lossy().to_string()).unwrap_or_default()));
        out.push_str(&format!("当前用户：{}，主目录 {}\n", std::env::var("USER").or_else(|_| std::env::var("USERNAME")).unwrap_or_default(), home));
        out.push_str(&format!("图形会话：{}\n", if crate::has_gui() { "有" } else { "没有" }));
        out.push_str(&format!("CPU：{} 核，占用 {:.0}%\n", s.cpus().len(), s.global_cpu_usage()));
        out.push_str(&format!("内存：已用 {:.1} / {:.1} GB\n", s.used_memory() as f64 / 1e9, s.total_memory() as f64 / 1e9));
        out.push_str(&format!("运行时间：{} 小时\n", System::uptime() / 3600));
        out.push_str("磁盘：\n");
        for d in Disks::new_with_refreshed_list().list() {
            out.push_str(&format!("  {} {}：可用 {:.1} / {:.1} GB\n", d.mount_point().display(), d.file_system().to_string_lossy(), d.available_space() as f64 / 1e9, d.total_space() as f64 / 1e9));
        }
        out.push_str("网络地址：\n");
        for (name, n) in Networks::new_with_refreshed_list().list() {
            let ips: Vec<String> = n.ip_networks().iter().map(|i| i.addr.to_string()).filter(|a| !a.starts_with("fe80") && a != "127.0.0.1" && a != "::1").collect();
            if !ips.is_empty() {
                out.push_str(&format!("  {name}：{}\n", ips.join("、")));
            }
        }
        out
    })
    .await;
    match r {
        Ok(s) => ok(s),
        Err(e) => fail(format!("读取失败：{e}")),
    }
}

pub async fn list_processes(args: &Value) -> ToolResult {
    let sort = arg_str(args, "sort").to_string();
    let filter = arg_str(args, "filter").to_lowercase();
    let limit = args.get("limit").and_then(|v| v.as_u64()).unwrap_or(40).clamp(1, 500) as usize;
    let r = tokio::task::spawn_blocking(move || {
        let mut s = System::new();
        s.refresh_processes(ProcessesToUpdate::All, true);
        std::thread::sleep(std::time::Duration::from_millis(300));
        s.refresh_processes(ProcessesToUpdate::All, true);
        let mut v: Vec<_> = s.processes().values().filter(|p| filter.is_empty() || p.name().to_string_lossy().to_lowercase().contains(&filter)).collect();
        if sort == "memory" {
            v.sort_by(|a, b| b.memory().cmp(&a.memory()));
        } else {
            v.sort_by(|a, b| b.cpu_usage().partial_cmp(&a.cpu_usage()).unwrap_or(std::cmp::Ordering::Equal));
        }
        let mut out = format!("{:>8}  {:>6}  {:>9}  名称\n", "PID", "CPU%", "内存MB");
        for p in v.into_iter().take(limit) {
            out.push_str(&format!("{:>8}  {:>6.1}  {:>9.1}  {}\n", p.pid(), p.cpu_usage(), p.memory() as f64 / 1e6, p.name().to_string_lossy()));
        }
        out
    })
    .await;
    match r {
        Ok(s) => ok(s),
        Err(e) => fail(format!("读取失败：{e}")),
    }
}

pub async fn kill_process(args: &Value) -> ToolResult {
    let Some(pid) = args.get("pid").and_then(|v| v.as_u64()) else { return fail("请给出 pid") };
    if pid <= 1 || pid as u32 == std::process::id() {
        return fail("不能结束这个进程");
    }
    let r = tokio::task::spawn_blocking(move || {
        let mut s = System::new();
        s.refresh_processes(ProcessesToUpdate::Some(&[Pid::from_u32(pid as u32)]), true);
        match s.process(Pid::from_u32(pid as u32)) {
            None => Err(format!("进程 {pid} 不存在")),
            Some(p) => {
                let name = p.name().to_string_lossy().to_string();
                if name.to_lowercase().contains("limon-worker") {
                    return Err("不能结束 Limon Worker 自己".into());
                }
                if p.kill() {
                    Ok(format!("已结束进程 {pid}（{name}）"))
                } else {
                    Err(format!("结束进程 {pid} 失败（可能没有权限）"))
                }
            }
        }
    })
    .await;
    match r {
        Ok(Ok(s)) => ok(s),
        Ok(Err(e)) => fail(e),
        Err(e) => fail(format!("{e}")),
    }
}
