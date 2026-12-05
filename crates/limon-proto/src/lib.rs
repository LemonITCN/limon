//! Limon 各端共用的数据结构：HTTP 接口、WebSocket 消息、server↔worker 协议、发布清单。
//! 接口说明见 docs/api.md。

pub mod api;
pub mod release;
pub mod risk;
pub mod worker;

/// 产品版本（构建时 `LIMON_VERSION` 覆盖 Cargo 版本）。
pub fn version() -> &'static str {
    option_env!("LIMON_VERSION").unwrap_or(env!("CARGO_PKG_VERSION"))
}

pub const DEFAULT_PORT: u16 = 8443;
