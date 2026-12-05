//! 检查更新（docs/client-dev.md）：问服务器镜像的最新 control 版本，有新版本时提示并下载 deb 到「下载」目录，
//! 下载后验发布签名（SHA256SUMS.txt.control.sig，公钥编进程序）与 SHA-256，再交给系统打开（软件中心安装）。

use crate::app::{self, app, spawn, toast};
use crate::util::{self, s};
use adw::prelude::*;
use gtk::{gio, glib};
use limon_proto::release::Component;
use serde_json::Value;
use sha2::{Digest, Sha256};

fn arch() -> &'static str {
    match std::env::consts::ARCH {
        "aarch64" => "aarch64",
        _ => "x86_64",
    }
}

/// `manual` 为 false 时是启动后自动检查：没有新版本或已跳过的版本不打扰。
pub fn check(manual: bool) {
    spawn(async move {
        let path = format!("/api/update/latest?component=control&os=linux&arch={}&format=deb", arch());
        let v = match app::req("GET", &path, None).await {
            Ok(v) => v,
            Err(e) => {
                if manual {
                    e.show();
                }
                return;
            }
        };
        let Some(ver) = v.get("version").and_then(|x| x.as_str()).map(String::from) else {
            if manual {
                toast("已是最新版本");
            }
            return;
        };
        if !limon_update::newer(&ver) {
            if manual {
                toast("已是最新版本");
            }
            return;
        }
        if !manual && app().cfg.borrow().skipped_update == ver {
            return;
        }
        let files = util::arr(&v, "files");
        let pick = |ext: &str| files.iter().find(|f| {
            let n = s(f, "name");
            n.contains("-linux-") && n.contains(arch()) && n.ends_with(ext)
        }).cloned();
        let file = pick(".deb").or_else(|| pick(".tar.gz"));
        prompt(&ver, &s(&v, "notes"), file, &v);
    });
}

fn prompt(ver: &str, notes: &str, file: Option<Value>, latest: &Value) {
    let body = if notes.trim().is_empty() { format!("当前 {}。", limon_client::core_version()) } else { format!("当前 {}。\n\n{}", limon_client::core_version(), notes.trim()) };
    let d = adw::AlertDialog::new(Some(&format!("发现新版本 {ver}")), Some(&body));
    d.set_body_use_markup(false);
    if file.is_some() {
        d.add_responses(&[("skip", "跳过这个版本"), ("later", "以后再说"), ("download", "下载")]);
        d.set_response_appearance("download", adw::ResponseAppearance::Suggested);
        d.set_default_response(Some("download"));
    } else {
        d.add_responses(&[("skip", "跳过这个版本"), ("later", "好")]);
        d.set_body(&format!("{body}\n\n服务器上没有 Linux 版安装包，请联系管理员。"));
    }
    d.set_close_response("later");
    let (ver, latest) = (ver.to_string(), latest.clone());
    d.connect_response(None, move |_, r| match r {
        "skip" => {
            app().cfg.borrow_mut().skipped_update = ver.clone();
            app().save_cfg();
        }
        "download" => {
            if let Some(f) = file.clone() {
                download(f, latest.clone());
            }
        }
        _ => {}
    });
    d.present(Some(&app().win));
}

fn download(file: Value, latest: Value) {
    let name = s(&file, "name");
    toast(&format!("正在下载 {name}…"));
    spawn(async move {
        let r = async {
            // 先验签名清单
            let sums = app::download(&s(&latest, "sums_url")).await.map_err(|e| e.message)?;
            let sig = app::download(&s(&latest, "sig_url")).await.map_err(|e| e.message)?;
            let sig = String::from_utf8_lossy(&sig).trim().to_string();
            limon_crypto::verify_release(&limon_update::public_key(Component::Control), &sums, &sig).map_err(|_| "发布签名不对，已停止下载".to_string())?;
            let sums_text = String::from_utf8_lossy(&sums).to_string();
            let want = limon_crypto::parse_sums(&sums_text).into_iter().find(|(_, n)| *n == name).map(|(h, _)| h).ok_or("签名清单里没有这个文件")?;
            let data = app::download(&s(&file, "url")).await.map_err(|e| e.message)?;
            let got = hex(&Sha256::digest(&data));
            if !got.eq_ignore_ascii_case(&want) {
                return Err("下载的文件校验不对，请重试".to_string());
            }
            let dir = glib::user_special_dir(glib::UserDirectory::Downloads).unwrap_or_else(glib::home_dir);
            let _ = std::fs::create_dir_all(&dir);
            let path = dir.join(&name);
            std::fs::write(&path, &data).map_err(|e| format!("保存失败：{e}"))?;
            Ok::<_, String>(path)
        }
        .await;
        match r {
            Ok(path) => {
                let d = adw::AlertDialog::new(Some("下载完成"), Some(&format!("已保存到 {}。打开它用软件中心安装，或运行 sudo apt install 加文件路径。", path.display())));
                d.add_responses(&[("folder", "打开所在文件夹"), ("open", "打开")]);
                d.set_response_appearance("open", adw::ResponseAppearance::Suggested);
                d.connect_response(None, move |_, r| {
                    let f = gio::File::for_path(&path);
                    let l = gtk::FileLauncher::new(Some(&f));
                    if r == "folder" {
                        l.open_containing_folder(Some(&app().win), gio::Cancellable::NONE, |_| {});
                    } else {
                        l.launch(Some(&app().win), gio::Cancellable::NONE, |_| {});
                    }
                });
                d.present(Some(&app().win));
            }
            Err(e) => toast(&e),
        }
    });
}

fn hex(b: &[u8]) -> String {
    b.iter().map(|x| format!("{x:02x}")).collect()
}
