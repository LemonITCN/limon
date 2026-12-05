//! 通知：落库、推给在线客户端、按用户偏好发邮件（docs/spec.md 9）。

use crate::db::params;
use crate::state::{new_id, now_ms, Smtp, St};
use limon_proto::api::{Notification, ServerWs};

pub async fn notify(st: &St, user_id: &str, kind: &str, title: &str, body: &str, session_id: Option<&str>, task_id: Option<&str>) {
    let n = Notification {
        id: new_id(),
        kind: kind.to_string(),
        title: crate::auth::clip(title, 120),
        body: body.chars().take(1000).collect(),
        session_id: session_id.map(|s| s.to_string()),
        task_id: task_id.map(|s| s.to_string()),
        read: false,
        created_at: now_ms(),
    };
    let (uid, n2) = (user_id.to_string(), n.clone());
    let user = st
        .db
        .call(move |c| {
            c.execute(
                "INSERT INTO notifications(id, user_id, kind, title, body, session_id, task_id, created_at) VALUES(?1,?2,?3,?4,?5,?6,?7,?8)",
                params![n2.id, uid, n2.kind, n2.title, n2.body, n2.session_id, n2.task_id, n2.created_at],
            )?;
            // 每人最多留 500 条
            c.execute("DELETE FROM notifications WHERE user_id = ?1 AND id NOT IN (SELECT id FROM notifications WHERE user_id = ?1 ORDER BY created_at DESC LIMIT 500)", params![uid])?;
            crate::auth::load_user(c, &uid)
        })
        .await;
    st.to_user(user_id, ServerWs::Notification { notification: n.clone() });
    let Ok(Some(user)) = user else { return };
    if user.email.is_empty() {
        return;
    }
    let p = crate::auth::prefs_of(&user).email;
    let want = match kind {
        "task_done" => p.task_done,
        "task_failed" => p.task_failed,
        "confirm" => p.confirm,
        "session_error" => p.session_error,
        _ => false,
    };
    if !want {
        return;
    }
    let smtp = st.settings.read().smtp.clone();
    if smtp.host.is_empty() {
        return;
    }
    let st2 = st.clone();
    tokio::spawn(async move {
        let body = format!("{}\n\n{}\n\n—— Limon", n.title, n.body);
        if let Err(e) = send_mail(&st2, &smtp, &user.email, &format!("[Limon] {}", n.title), &body).await {
            tracing::warn!("发邮件给 {} 失败：{e:#}", user.username);
        }
    });
}

pub async fn send_mail(st: &St, smtp: &Smtp, to: &str, subject: &str, body: &str) -> anyhow::Result<()> {
    use lettre::message::header::ContentType;
    use lettre::transport::smtp::authentication::Credentials;
    use lettre::{AsyncSmtpTransport, AsyncTransport, Message, Tokio1Executor};
    anyhow::ensure!(!smtp.host.is_empty(), "还没有配置 SMTP");
    let from = if smtp.from.is_empty() { smtp.username.clone() } else { smtp.from.clone() };
    let msg = Message::builder()
        .from(from.parse().map_err(|e| anyhow::anyhow!("发件人格式不对：{e}"))?)
        .to(to.parse().map_err(|e| anyhow::anyhow!("收件人格式不对：{e}"))?)
        .subject(subject)
        .header(ContentType::TEXT_PLAIN)
        .body(body.to_string())?;
    let mut b = match smtp.security.as_str() {
        "tls" => AsyncSmtpTransport::<Tokio1Executor>::relay(&smtp.host)?,
        "none" => AsyncSmtpTransport::<Tokio1Executor>::builder_dangerous(&smtp.host),
        _ => AsyncSmtpTransport::<Tokio1Executor>::starttls_relay(&smtp.host)?,
    }
    .port(smtp.port)
    .timeout(Some(std::time::Duration::from_secs(20)));
    if !smtp.username.is_empty() {
        let pw = if smtp.password_enc.is_empty() { String::new() } else { st.keys.open("settings:smtp", &smtp.password_enc)? };
        b = b.credentials(Credentials::new(smtp.username.clone(), pw));
    }
    b.build().send(msg).await?;
    Ok(())
}
