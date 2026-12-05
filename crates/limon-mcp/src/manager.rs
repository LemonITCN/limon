//! 一组 MCP 服务器的连接管理：按配置连接、断线重连、汇报状态与工具。

use crate::{CallOutput, Client, ToolDef};
use anyhow::{anyhow, Result};
use limon_proto::api::McpServerInput;
use parking_lot::RwLock;
use serde_json::Value;
use std::collections::HashMap;
use std::sync::Arc;
use std::time::Duration;

#[derive(Clone, Debug, Default)]
pub struct ServerState {
    /// connected / connecting / error / disabled
    pub state: String,
    pub error: String,
    pub tools: Vec<ToolDef>,
}

struct Entry {
    config: McpServerInput,
    client: Option<Arc<Client>>,
    state: ServerState,
    generation: u64,
}

#[derive(Clone)]
pub struct Manager {
    inner: Arc<RwLock<HashMap<String, Entry>>>,
    http: reqwest::Client,
    on_change: Arc<dyn Fn() + Send + Sync>,
    gen: Arc<std::sync::atomic::AtomicU64>,
}

fn same(a: &McpServerInput, b: &McpServerInput) -> bool {
    serde_json::to_string(a).ok() == serde_json::to_string(b).ok()
}

impl Manager {
    pub fn new(http: reqwest::Client, on_change: impl Fn() + Send + Sync + 'static) -> Self {
        Manager { inner: Default::default(), http, on_change: Arc::new(on_change), gen: Default::default() }
    }

    /// 应用新配置：新增的连接，变了的重连，删掉的关闭。
    pub fn apply(&self, configs: Vec<(String, McpServerInput)>) {
        let mut to_connect = Vec::new();
        let mut to_close = Vec::new();
        {
            let mut m = self.inner.write();
            let ids: Vec<String> = configs.iter().map(|(i, _)| i.clone()).collect();
            let gone: Vec<String> = m.keys().filter(|k| !ids.contains(k)).cloned().collect();
            for g in gone {
                if let Some(e) = m.remove(&g) {
                    to_close.extend(e.client);
                }
            }
            for (id, cfg) in configs {
                let changed = m.get(&id).map(|e| !same(&e.config, &cfg)).unwrap_or(true);
                if !changed {
                    continue;
                }
                let g = self.gen.fetch_add(1, std::sync::atomic::Ordering::Relaxed) + 1;
                if let Some(old) = m.remove(&id) {
                    to_close.extend(old.client);
                }
                let state = if cfg.enabled { ServerState { state: "connecting".into(), ..Default::default() } } else { ServerState { state: "disabled".into(), ..Default::default() } };
                if cfg.enabled {
                    to_connect.push((id.clone(), cfg.clone(), g));
                }
                m.insert(id, Entry { config: cfg, client: None, state, generation: g });
            }
        }
        for c in to_close {
            tokio::spawn(async move { c.close().await });
        }
        for (id, cfg, g) in to_connect {
            self.spawn_connect(id, cfg, g, Duration::ZERO);
        }
        (self.on_change)();
    }

    fn spawn_connect(&self, id: String, cfg: McpServerInput, generation: u64, delay: Duration) {
        let me = self.clone();
        tokio::spawn(async move {
            tokio::time::sleep(delay).await;
            if me.inner.read().get(&id).map(|e| e.generation) != Some(generation) {
                return;
            }
            let r = async {
                let c = tokio::time::timeout(Duration::from_secs(90), Client::connect(&cfg, me.http.clone())).await.map_err(|_| anyhow!("连接超时"))??;
                let tools = c.list_tools().await?;
                Ok::<_, anyhow::Error>((c, tools))
            }
            .await;
            let mut retry = None;
            {
                let mut m = me.inner.write();
                let Some(e) = m.get_mut(&id).filter(|e| e.generation == generation) else { return };
                match r {
                    Ok((c, tools)) => {
                        e.client = Some(Arc::new(c));
                        e.state = ServerState { state: "connected".into(), error: String::new(), tools };
                    }
                    Err(err) => {
                        e.client = None;
                        e.state = ServerState { state: "error".into(), error: format!("{err:#}"), tools: vec![] };
                        retry = Some(Duration::from_secs(60));
                    }
                }
            }
            (me.on_change)();
            if let Some(d) = retry {
                me.spawn_connect(id, cfg, generation, d);
            }
        });
    }

    pub fn states(&self) -> Vec<(String, ServerState)> {
        self.inner.read().iter().map(|(k, e)| (k.clone(), e.state.clone())).collect()
    }

    pub fn state(&self, id: &str) -> Option<ServerState> {
        self.inner.read().get(id).map(|e| e.state.clone())
    }

    pub fn config(&self, id: &str) -> Option<McpServerInput> {
        self.inner.read().get(id).map(|e| e.config.clone())
    }

    pub async fn call(&self, id: &str, tool: &str, args: Value, timeout: Duration) -> Result<CallOutput> {
        let (client, cfg, generation) = {
            let m = self.inner.read();
            let e = m.get(id).ok_or_else(|| anyhow!("MCP 服务器不存在"))?;
            (e.client.clone(), e.config.clone(), e.generation)
        };
        let client = client.ok_or_else(|| anyhow!("MCP 服务器还没有连上"))?;
        let r = client.call(tool, args, timeout).await;
        if let Err(e) = &r {
            let s = format!("{e:#}");
            if s.contains("已退出") || s.contains("断开") {
                // 连接坏了：标出错并重连
                {
                    let mut m = self.inner.write();
                    if let Some(en) = m.get_mut(id).filter(|en| en.generation == generation) {
                        en.client = None;
                        en.state.state = "connecting".into();
                    }
                }
                (self.on_change)();
                self.spawn_connect(id.to_string(), cfg, generation, Duration::from_secs(2));
            }
        }
        r
    }
}
