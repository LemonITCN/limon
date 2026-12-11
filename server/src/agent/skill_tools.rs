//! 在聊天里创建和修改个人 Skill（docs/platform.md 2）。
//! 定时任务自己的执行里没有这些工具，避免无人值守时改掉 Skill。

use super::task_tools::confirm_card;
use super::tools::{ExecCtx, Outcome};
use crate::skills::{self, Row};
use limon_proto::api::*;
use serde_json::{json, Value};

const MAX_TOOL_FILE: usize = 256 * 1024;

pub fn handles(name: &str) -> bool {
    matches!(
        name,
        "skill_list"
            | "skill_get"
            | "skill_create"
            | "skill_update"
            | "skill_delete"
            | "skill_file_write"
            | "skill_file_delete"
    )
}

pub fn defs(manage: bool) -> Vec<(&'static str, &'static str, Value)> {
    if !manage {
        return Vec::new();
    }
    let file = json!({"type": "object", "properties": {
        "path": {"type": "string", "description": "相对路径，如 scripts/save.sh。不能是 SKILL.md"},
        "content": {"type": "string", "description": "文件全文（文本，最长 256 KB）"}
    }, "required": ["path", "content"]});
    vec![
        ("skill_list", "列出用户能看到的 Skill（名字、谁的、是否启用、描述）。", json!({"type": "object", "properties": {}})),
        (
            "skill_get",
            "查看一个 Skill 的全文和附件清单。修改前先调用，避免改丢内容。",
            json!({"type": "object", "properties": {"name": {"type": "string", "description": "Skill 名字"}}, "required": ["name"]}),
        ),
        (
            "skill_create",
            "把一件已经做完、以后还会重复的事写成个人 Skill。名字只能用小写字母、数字和 -（如 download-show），描述写做什么、什么时候用，正文按步骤写清：用哪台电脑、哪个 MCP 插件的哪个工具、怎么判断、结果放哪、怎样避免重复。调用后弹卡片，用户确认才保存。系统 Skill 不能用这个改。",
            json!({"type": "object", "properties": {
                "name": {"type": "string"},
                "title": {"type": "string", "description": "给人看的显示名，可以用中文"},
                "description": {"type": "string", "description": "做什么、什么时候用。模型靠它决定要不要 use_skill"},
                "body": {"type": "string", "description": "Markdown 步骤说明，最长 64 KB"},
                "files": {"type": "array", "items": file, "description": "可选的文本附件（脚本、模板、备忘）"}
            }, "required": ["name", "description", "body"]}),
        ),
        (
            "skill_update",
            "修改自己的个人 Skill。name 是现在的名字；只传要改的字段。改正文时先 skill_get，再提交完整的新正文（不是补丁）。改名用 new_name。调用后弹卡片，确认才生效。",
            json!({"type": "object", "properties": {
                "name": {"type": "string"},
                "new_name": {"type": "string"},
                "title": {"type": "string"},
                "description": {"type": "string"},
                "body": {"type": "string", "description": "完整的新正文"},
                "files": {"type": "array", "items": file, "description": "要新增或覆盖的文本附件，不会删掉没提到的附件"}
            }, "required": ["name"]}),
        ),
        (
            "skill_delete",
            "删除自己的个人 Skill（附件一起删）。调用后弹卡片，确认才删。系统 Skill 不能删。",
            json!({"type": "object", "properties": {"name": {"type": "string"}}, "required": ["name"]}),
        ),
        (
            "skill_file_write",
            "给自己的个人 Skill 新增或覆盖一个文本附件。调用后弹卡片，确认才写入。",
            json!({"type": "object", "properties": {
                "name": {"type": "string"},
                "path": {"type": "string"},
                "content": {"type": "string"}
            }, "required": ["name", "path", "content"]}),
        ),
        (
            "skill_file_delete",
            "删掉自己的个人 Skill 的一个附件。调用后弹卡片，确认才删。",
            json!({"type": "object", "properties": {"name": {"type": "string"}, "path": {"type": "string"}}, "required": ["name", "path"]}),
        ),
    ]
}

pub fn title(name: &str) -> Option<&'static str> {
    Some(match name {
        "skill_list" => "列出 Skill",
        "skill_get" => "查看 Skill",
        "skill_create" => "新建 Skill",
        "skill_update" => "修改 Skill",
        "skill_delete" => "删除 Skill",
        "skill_file_write" => "写入 Skill 附件",
        "skill_file_delete" => "删除 Skill 附件",
        _ => return None,
    })
}

pub fn summarize(name: &str, args: &Value) -> String {
    let g = |k: &str| {
        args.get(k)
            .and_then(|v| v.as_str())
            .unwrap_or("")
            .to_string()
    };
    match name {
        "skill_file_write" | "skill_file_delete" => format!("{} / {}", g("name"), g("path")),
        _ => g("name"),
    }
}

pub async fn execute(ctx: &ExecCtx<'_>, name: &str, args: &Value) -> Outcome {
    match run(ctx, name, args).await {
        Ok(o) => o,
        Err(e) => Outcome::err(e),
    }
}

fn g(args: &Value, k: &str) -> String {
    args.get(k)
        .and_then(|v| v.as_str())
        .unwrap_or("")
        .trim()
        .to_string()
}

fn preview(s: &str) -> String {
    let n = s.chars().count();
    let head: String = s.chars().take(600).collect();
    if n <= 600 {
        if head.is_empty() {
            "（空）".into()
        } else {
            head
        }
    } else {
        format!("{head}…（共 {n} 字）")
    }
}

struct FileIn {
    path: String,
    content: String,
}

fn parse_files(args: &Value) -> Result<Vec<FileIn>, String> {
    let Some(arr) = args.get("files").and_then(|v| v.as_array()) else {
        return Ok(Vec::new());
    };
    if arr.len() > 20 {
        return Err("一次最多 20 个附件".into());
    }
    let mut out = Vec::new();
    for f in arr {
        let raw = f.get("path").and_then(|v| v.as_str()).unwrap_or("");
        let path = skills::clean_path(raw).map_err(|e| e.message)?;
        let content = f.get("content").and_then(|v| v.as_str()).unwrap_or("");
        if content.is_empty() {
            return Err(format!("附件 {path} 是空的"));
        }
        if content.len() > MAX_TOOL_FILE {
            return Err(format!(
                "附件 {path} 超过 256 KB。更长的文件请到设置里的 Skill 页面上传"
            ));
        }
        out.push(FileIn {
            path,
            content: content.to_string(),
        });
    }
    Ok(out)
}

fn files_detail(files: &[FileIn]) -> String {
    files
        .iter()
        .map(|f| {
            let line = f.content.lines().next().unwrap_or("");
            let line: String = line.chars().take(40).collect();
            format!(
                "{}（{} 字）{}",
                f.path,
                f.content.chars().count(),
                if line.is_empty() {
                    String::new()
                } else {
                    format!(" {line}")
                }
            )
        })
        .collect::<Vec<_>>()
        .join("\n")
}

async fn refresh(ctx: &ExecCtx<'_>) {
    if let Ok(v) = skills::usable(ctx.st, ctx.user_id, ctx.skill_only).await {
        *ctx.skills.lock() = v;
    }
}

async fn listed(ctx: &ExecCtx<'_>) -> Result<Vec<(Row, bool)>, String> {
    skills::visible(ctx.st, ctx.user_id)
        .await
        .map_err(|e| e.message)
}

/// 用户自己的 Skill。系统 Skill 给出明确原因。
async fn own(ctx: &ExecCtx<'_>, name: &str) -> Result<Row, String> {
    let name = name.trim().to_lowercase();
    if name.is_empty() {
        return Err("缺少 Skill 名字".into());
    }
    let rows = listed(ctx).await?;
    if let Some((r, _)) = rows
        .iter()
        .find(|(r, _)| r.scope == "user" && r.name == name)
    {
        return Ok(r.clone());
    }
    if rows.iter().any(|(r, _)| r.name == name) {
        return Err(format!("「{name}」是系统 Skill，不能改或删除。需要的话用 skill_create 新建一个同名的个人 Skill，个人的会优先被用到"));
    }
    Err(format!("没有叫「{name}」的个人 Skill，用 skill_list 看看"))
}

fn input_from(row: &Row) -> SkillInput {
    SkillInput {
        name: row.name.clone(),
        title: row.title.clone(),
        description: row.description.clone(),
        body: row.body.clone(),
        all_users: false,
        users: vec![],
    }
}

async fn write_files(ctx: &ExecCtx<'_>, id: &str, files: &[FileIn]) -> Result<(), String> {
    for f in files {
        skills::write_personal_file(
            ctx.st,
            ctx.user_id,
            id,
            &f.path,
            f.content.as_bytes().to_vec(),
        )
        .await
        .map_err(|e| e.message)?;
    }
    Ok(())
}

fn saved_hint(name: &str) -> String {
    format!("已保存。之后这个会话和定时任务里，判断用得上时先 use_skill，名字是 {name}。若要定时做：task_create 的 prompt 写明先调用 use_skill，名字是 {name}，并带上用过的电脑；会增减的清单用 task_data_put 写进该任务的数据表，不要写死在 prompt 里。没人看着时要调用插件或写文件，任务档位填 full。")
}

async fn run(ctx: &ExecCtx<'_>, name: &str, args: &Value) -> Result<Outcome, String> {
    match name {
        "skill_list" => {
            let rows = listed(ctx).await?;
            if rows.is_empty() {
                return Ok(Outcome::ok("还没有 Skill"));
            }
            let mut s = String::new();
            for (r, en) in &rows {
                let who = if r.scope == "user" {
                    "我的"
                } else {
                    "系统"
                };
                s.push_str(&format!(
                    "- {}（{who}，{}）：{}\n",
                    r.name,
                    if *en { "启用" } else { "已停用" },
                    r.description.replace('\n', " ")
                ));
            }
            Ok(Outcome::ok(s))
        }
        "skill_get" => {
            let key = g(args, "name").to_lowercase();
            let rows = listed(ctx).await?;
            let Some((r, en)) = rows.iter().find(|(r, _)| r.name == key) else {
                return Err(format!("没有叫「{key}」的 Skill"));
            };
            let mut s = format!("# {}\n", r.name);
            if !r.title.is_empty() {
                s.push_str(&format!("显示名：{}\n", r.title));
            }
            s.push_str(&format!(
                "描述：{}\n归属：{}\n状态：{}\nid：{}\n\n{}\n",
                r.description,
                if r.scope == "user" {
                    "我的，可以改"
                } else {
                    "系统，不能改"
                },
                if *en { "启用" } else { "已停用" },
                r.id,
                r.body
            ));
            if r.files.is_empty() {
                s.push_str("\n（没有附件）\n");
            } else {
                s.push_str("\n附件：\n");
                for f in &r.files {
                    s.push_str(&format!("- {}（{} 字节）\n", f.path, f.size));
                }
            }
            Ok(Outcome::ok(s))
        }
        "skill_create" => {
            let files = parse_files(args)?;
            let mut input = SkillInput {
                name: g(args, "name"),
                title: g(args, "title"),
                description: g(args, "description"),
                body: g(args, "body"),
                ..Default::default()
            };
            skills::validate(&mut input).map_err(|e| e.message)?;
            if input.body.trim().is_empty() {
                return Err("正文要写下具体步骤，不能是空的".into());
            }
            let rows = listed(ctx).await?;
            if rows
                .iter()
                .any(|(r, _)| r.scope == "user" && r.name == input.name)
            {
                return Err(format!(
                    "已经有个人 Skill「{}」，用 skill_update 改",
                    input.name
                ));
            }
            let mut details = vec![
                ConfirmDetail {
                    label: "名字".into(),
                    value: input.name.clone(),
                    old: None,
                },
                ConfirmDetail {
                    label: "什么时候用".into(),
                    value: input.description.clone(),
                    old: None,
                },
                ConfirmDetail {
                    label: "正文".into(),
                    value: preview(&input.body),
                    old: None,
                },
            ];
            if !input.title.is_empty() {
                details.insert(
                    1,
                    ConfirmDetail {
                        label: "显示名".into(),
                        value: input.title.clone(),
                        old: None,
                    },
                );
            }
            if !files.is_empty() {
                details.push(ConfirmDetail {
                    label: "附件".into(),
                    value: files_detail(&files),
                    old: None,
                });
            }
            confirm_card(
                ctx,
                "skill",
                "Skill",
                format!("保存 Skill「{}」", input.name),
                details,
            )
            .await?;
            let row = skills::create_personal(ctx.st, ctx.user_id, input.clone())
                .await
                .map_err(|e| e.message)?;
            if let Err(e) = write_files(ctx, &row.id, &files).await {
                refresh(ctx).await;
                return Err(format!(
                    "Skill「{}」已保存，但附件没写完：{e}。可以用 skill_file_write 补。",
                    row.name
                ));
            }
            refresh(ctx).await;
            let shadow = rows
                .iter()
                .any(|(r, _)| r.scope != "user" && r.name == row.name);
            let extra = if shadow {
                "有同名的系统 Skill，你的个人 Skill 优先。"
            } else {
                ""
            };
            Ok(Outcome {
                ok: true,
                text: format!(
                    "已新建个人 Skill「{}」（id {}）。{extra}{}",
                    row.name,
                    row.id,
                    saved_hint(&row.name)
                ),
                notice: Some(format!("已保存 Skill：{}", row.name)),
                ..Default::default()
            })
        }
        "skill_update" => {
            let row = own(ctx, &g(args, "name")).await?;
            let files = parse_files(args)?;
            let mut input = input_from(&row);
            let mut details = vec![ConfirmDetail {
                label: "名字".into(),
                value: row.name.clone(),
                old: None,
            }];
            let mut changed = false;
            if args.get("new_name").is_some() {
                input.name = g(args, "new_name");
            }
            if args.get("title").is_some() {
                input.title = g(args, "title");
            }
            if args.get("description").is_some() {
                input.description = g(args, "description");
            }
            if args.get("body").is_some() {
                input.body = g(args, "body");
                if input.body.trim().is_empty() {
                    return Err("正文不能改成空的".into());
                }
            }
            skills::validate(&mut input).map_err(|e| e.message)?;
            if input.name != row.name {
                changed = true;
                details[0] = ConfirmDetail {
                    label: "名字".into(),
                    value: input.name.clone(),
                    old: Some(row.name.clone()),
                };
            }
            if input.title != row.title {
                changed = true;
                details.push(ConfirmDetail {
                    label: "显示名".into(),
                    value: preview(&input.title),
                    old: Some(preview(&row.title)),
                });
            }
            if input.description != row.description {
                changed = true;
                details.push(ConfirmDetail {
                    label: "什么时候用".into(),
                    value: preview(&input.description),
                    old: Some(preview(&row.description)),
                });
            }
            if input.body != row.body {
                changed = true;
                details.push(ConfirmDetail {
                    label: "正文".into(),
                    value: preview(&input.body),
                    old: Some(preview(&row.body)),
                });
            }
            if !files.is_empty() {
                changed = true;
                details.push(ConfirmDetail {
                    label: "附件".into(),
                    value: files_detail(&files),
                    old: None,
                });
            }
            if !changed {
                return Ok(Outcome::ok("没有要改的地方"));
            }
            confirm_card(
                ctx,
                "skill",
                "Skill",
                format!("修改 Skill「{}」", row.name),
                details,
            )
            .await?;
            let saved = skills::update_personal(ctx.st, ctx.user_id, &row.id, input)
                .await
                .map_err(|e| e.message)?;
            if let Err(e) = write_files(ctx, &saved.id, &files).await {
                refresh(ctx).await;
                return Err(format!("正文已改，但附件没写完：{e}"));
            }
            refresh(ctx).await;
            Ok(Outcome {
                ok: true,
                text: format!(
                    "已修改 Skill「{}」。{}",
                    saved.name,
                    saved_hint(&saved.name)
                ),
                notice: Some(format!("已更新 Skill：{}", saved.name)),
                ..Default::default()
            })
        }
        "skill_delete" => {
            let row = own(ctx, &g(args, "name")).await?;
            let mut details = vec![
                ConfirmDetail {
                    label: "名字".into(),
                    value: row.name.clone(),
                    old: None,
                },
                ConfirmDetail {
                    label: "什么时候用".into(),
                    value: preview(&row.description),
                    old: None,
                },
            ];
            if !row.files.is_empty() {
                details.push(ConfirmDetail {
                    label: "一起删掉".into(),
                    value: format!("{} 个附件", row.files.len()),
                    old: None,
                });
            }
            confirm_card(
                ctx,
                "skill",
                "Skill",
                format!("删除 Skill「{}」", row.name),
                details,
            )
            .await?;
            skills::delete_personal(ctx.st, ctx.user_id, &row.id)
                .await
                .map_err(|e| e.message)?;
            refresh(ctx).await;
            Ok(Outcome {
                ok: true,
                text: format!("已删除 Skill「{}」", row.name),
                notice: Some(format!("已删除 Skill：{}", row.name)),
                ..Default::default()
            })
        }
        "skill_file_write" => {
            let row = own(ctx, &g(args, "name")).await?;
            let path = skills::clean_path(&g(args, "path")).map_err(|e| e.message)?;
            let content = args.get("content").and_then(|v| v.as_str()).unwrap_or("");
            if content.is_empty() {
                return Err("附件内容是空的".into());
            }
            if content.len() > MAX_TOOL_FILE {
                return Err("附件超过 256 KB。更长的文件请到设置里的 Skill 页面上传".into());
            }
            confirm_card(
                ctx,
                "skill",
                "Skill",
                format!("写入 Skill「{}」的附件", row.name),
                vec![
                    ConfirmDetail {
                        label: "文件".into(),
                        value: path.clone(),
                        old: None,
                    },
                    ConfirmDetail {
                        label: "内容".into(),
                        value: preview(content),
                        old: None,
                    },
                ],
            )
            .await?;
            skills::write_personal_file(
                ctx.st,
                ctx.user_id,
                &row.id,
                &path,
                content.as_bytes().to_vec(),
            )
            .await
            .map_err(|e| e.message)?;
            refresh(ctx).await;
            Ok(Outcome {
                ok: true,
                text: format!("已写入 {} / {path}", row.name),
                notice: Some(format!("已更新 Skill 附件：{path}")),
                ..Default::default()
            })
        }
        "skill_file_delete" => {
            let row = own(ctx, &g(args, "name")).await?;
            let path = skills::clean_path(&g(args, "path")).map_err(|e| e.message)?;
            confirm_card(
                ctx,
                "skill",
                "Skill",
                format!("删除 Skill「{}」的附件", row.name),
                vec![ConfirmDetail {
                    label: "文件".into(),
                    value: path.clone(),
                    old: None,
                }],
            )
            .await?;
            skills::delete_personal_file(ctx.st, ctx.user_id, &row.id, &path)
                .await
                .map_err(|e| e.message)?;
            refresh(ctx).await;
            Ok(Outcome {
                ok: true,
                text: format!("已删除 {} / {path}", row.name),
                notice: Some(format!("已删除 Skill 附件：{path}")),
                ..Default::default()
            })
        }
        _ => Err("未知工具".into()),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn tool_sets() {
        let chat: Vec<&str> = defs(true).iter().map(|d| d.0).collect();
        assert!(
            chat.contains(&"skill_create")
                && chat.contains(&"skill_file_write")
                && chat.contains(&"skill_delete")
        );
        assert!(defs(false).is_empty());
    }

    #[test]
    fn previews_long_text() {
        let s = "字".repeat(700);
        let p = preview(&s);
        assert!(p.contains("共 700 字"));
        assert!(p.chars().count() < 700);
    }
}
