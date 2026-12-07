//! 反向代理模式：服务器用明文 HTTP 监听，由前面的 Nginx 等终结 HTTPS（证书续期只在代理上换，服务器不用动）。
//!
//! 真实客户端 IP 取自 X-Forwarded-For，但只采信可信代理（默认本机 127.0.0.1 / ::1）发来的：
//! 从对端地址开始，从右往左跳过可信代理，第一个不可信的地址就是客户端。客户端自己伪造的 X-Forwarded-For
//! 排在最左边，跳不到那里，伪造无效。

use crate::tls::PeerAddr;
use axum::extract::{ConnectInfo, Request, State};
use axum::middleware::Next;
use axum::response::Response;
use std::net::{IpAddr, SocketAddr};
use std::sync::Arc;

/// 默认的可信代理：本机。
pub const DEFAULT_TRUSTED: &str = "127.0.0.1,::1";

/// IP 或网段（CIDR）。
#[derive(Clone, Debug, PartialEq)]
pub struct Net {
    addr: IpAddr,
    prefix: u8,
}

/// IPv4 映射的 IPv6 地址按 IPv4 算。
fn canon(ip: IpAddr) -> IpAddr {
    match ip {
        IpAddr::V6(v) => v.to_ipv4_mapped().map(IpAddr::V4).unwrap_or(IpAddr::V6(v)),
        v => v,
    }
}

impl Net {
    pub fn parse(s: &str) -> anyhow::Result<Net> {
        let s = s.trim();
        let (a, p) = match s.split_once('/') {
            Some((a, p)) => (a, Some(p)),
            None => (s, None),
        };
        let addr = canon(a.trim().parse::<IpAddr>().map_err(|_| anyhow::anyhow!("可信代理地址不对：{s}"))?);
        let max = if addr.is_ipv4() { 32 } else { 128 };
        let prefix = match p {
            Some(p) => p.trim().parse::<u8>().ok().filter(|n| *n <= max).ok_or_else(|| anyhow::anyhow!("可信代理网段不对：{s}"))?,
            None => max,
        };
        Ok(Net { addr, prefix })
    }

    pub fn contains(&self, ip: IpAddr) -> bool {
        match (self.addr, canon(ip)) {
            (IpAddr::V4(n), IpAddr::V4(i)) => mask_eq(&n.octets(), &i.octets(), self.prefix),
            (IpAddr::V6(n), IpAddr::V6(i)) => mask_eq(&n.octets(), &i.octets(), self.prefix),
            _ => false,
        }
    }
}

fn mask_eq(a: &[u8], b: &[u8], prefix: u8) -> bool {
    let full = (prefix / 8) as usize;
    if a[..full] != b[..full] {
        return false;
    }
    let rest = prefix % 8;
    if rest == 0 {
        return true;
    }
    let m = 0xffu8 << (8 - rest);
    a[full] & m == b[full] & m
}

/// 逗号或空白分隔的列表；空串用默认值。
pub fn parse_list(s: &str) -> anyhow::Result<Vec<Net>> {
    let s = if s.trim().is_empty() { DEFAULT_TRUSTED } else { s };
    s.split(|c: char| c == ',' || c.is_whitespace()).filter(|x| !x.is_empty()).map(Net::parse).collect()
}

fn parse_hop(s: &str) -> Option<IpAddr> {
    let s = s.trim();
    s.parse::<IpAddr>().ok().or_else(|| s.parse::<SocketAddr>().ok().map(|a| a.ip())).map(canon)
}

/// 由对端地址与 X-Forwarded-For（可能有多条头，按出现顺序）算出真实客户端地址。
pub fn real_client(peer: IpAddr, xff: &[&str], trusted: &[Net]) -> IpAddr {
    let is_trusted = |ip: IpAddr| trusted.iter().any(|n| n.contains(ip));
    let mut cur = canon(peer);
    if !is_trusted(cur) {
        return cur;
    }
    let hops: Vec<&str> = xff.iter().flat_map(|v| v.split(',')).collect();
    for h in hops.iter().rev() {
        let Some(ip) = parse_hop(h) else { return cur };
        cur = ip;
        if !is_trusted(cur) {
            return cur;
        }
    }
    cur
}

/// 中间件：把请求里的对端地址换成真实客户端地址，后面取 IP 的地方（限流、审计、登录记录、worker 地址）不用改。
pub async fn real_ip(State(trusted): State<Arc<Vec<Net>>>, mut req: Request, next: Next) -> Response {
    let fixed = req.extensions().get::<ConnectInfo<PeerAddr>>().and_then(|c| {
        let peer = c.0 .0;
        let vals: Vec<&str> = req.headers().get_all("x-forwarded-for").iter().filter_map(|v| v.to_str().ok()).collect();
        let ip = real_client(peer.ip(), &vals, &trusted);
        (ip != canon(peer.ip())).then(|| SocketAddr::new(ip, 0))
    });
    if let Some(a) = fixed {
        req.extensions_mut().insert(ConnectInfo(PeerAddr(a)));
    }
    next.run(req).await
}

#[cfg(test)]
mod tests {
    use super::*;

    fn ip(s: &str) -> IpAddr {
        s.parse().unwrap()
    }

    #[test]
    fn nets() {
        let l = parse_list("").unwrap();
        assert!(l.iter().any(|n| n.contains(ip("127.0.0.1"))));
        assert!(l.iter().any(|n| n.contains(ip("::ffff:127.0.0.1"))));
        assert!(l.iter().any(|n| n.contains(ip("::1"))));
        assert!(!l.iter().any(|n| n.contains(ip("127.0.0.2"))));
        let n = Net::parse("10.1.0.0/16").unwrap();
        assert!(n.contains(ip("10.1.200.3")));
        assert!(!n.contains(ip("10.2.0.1")));
        let n = Net::parse("192.168.1.128/25").unwrap();
        assert!(n.contains(ip("192.168.1.200")));
        assert!(!n.contains(ip("192.168.1.100")));
        assert!(Net::parse("fd00::/8").unwrap().contains(ip("fd12::1")));
        assert!(Net::parse("0.0.0.0/0").unwrap().contains(ip("8.8.8.8")));
        assert!(Net::parse("1.2.3.4/33").is_err());
        assert!(Net::parse("nginx").is_err());
    }

    #[test]
    fn client() {
        let t = parse_list("").unwrap();
        // 不是可信代理连进来：XFF 一律不认
        assert_eq!(real_client(ip("8.8.8.8"), &["1.1.1.1"], &t), ip("8.8.8.8"));
        // 本机 Nginx 转发
        assert_eq!(real_client(ip("127.0.0.1"), &["203.0.113.9"], &t), ip("203.0.113.9"));
        assert_eq!(real_client(ip("::ffff:127.0.0.1"), &["203.0.113.9"], &t), ip("203.0.113.9"));
        // 客户端自己带了伪造的 XFF，Nginx 追加真实地址在最右边
        assert_eq!(real_client(ip("127.0.0.1"), &["6.6.6.6, 203.0.113.9"], &t), ip("203.0.113.9"));
        // 多条头
        assert_eq!(real_client(ip("127.0.0.1"), &["6.6.6.6", "203.0.113.9"], &t), ip("203.0.113.9"));
        // 没有 XFF：就是代理本身
        assert_eq!(real_client(ip("127.0.0.1"), &[], &t), ip("127.0.0.1"));
        // 两级代理
        let t2 = parse_list("127.0.0.1, 10.0.0.0/8").unwrap();
        assert_eq!(real_client(ip("127.0.0.1"), &["203.0.113.9, 10.0.0.5"], &t2), ip("203.0.113.9"));
        // 认不出的条目：停在最后一个可信跳
        assert_eq!(real_client(ip("127.0.0.1"), &["unknown"], &t), ip("127.0.0.1"));
        // 带端口
        assert_eq!(real_client(ip("127.0.0.1"), &["[2001:db8::1]:5555"], &t), ip("2001:db8::1"));
    }
}
