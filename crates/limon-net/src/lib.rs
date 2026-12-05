//! 服务器地址解析与固定指纹的 TLS（docs/security.md 3）。

use anyhow::{anyhow, bail, Context, Result};
use rustls::client::danger::{HandshakeSignatureValid, ServerCertVerified, ServerCertVerifier};
use rustls::pki_types::{CertificateDer, ServerName, UnixTime};
use rustls::{ClientConfig, DigitallySignedStruct, SignatureScheme};
use sha2::{Digest, Sha256};
use std::sync::Arc;
use std::time::Duration;

/// 服务器地址：`host[:port][#sha256-<指纹>]`，也接受前面带 `https://`。
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ServerAddr {
    pub host: String,
    pub port: u16,
    /// 证书 DER 的 SHA-256（小写十六进制）；None 表示按系统 CA 校验
    pub fingerprint: Option<String>,
}

impl ServerAddr {
    pub fn parse(s: &str) -> Result<Self> {
        let s = s.trim();
        if s.is_empty() {
            bail!("请填写服务器地址");
        }
        let (main, fp) = match s.split_once('#') {
            Some((m, f)) => (m, Some(f)),
            None => (s, None),
        };
        let main = main.trim_start_matches("https://").trim_start_matches("wss://").trim_end_matches('/');
        let main = main.split('/').next().unwrap_or(main);
        let fingerprint = match fp {
            Some(f) => {
                let f = f.trim().trim_start_matches("sha256-").trim_start_matches("sha256:").replace(':', "").to_lowercase();
                if f.len() != 64 || !f.chars().all(|c| c.is_ascii_hexdigit()) {
                    bail!("服务器地址里的证书指纹不对（应为 #sha256- 加 64 位十六进制）");
                }
                Some(f)
            }
            None => None,
        };
        let (host, port) = if let Some(rest) = main.strip_prefix('[') {
            // [IPv6]:port
            let (h, p) = rest.split_once(']').ok_or_else(|| anyhow!("服务器地址格式不对"))?;
            let port = p.strip_prefix(':').map(|p| p.parse::<u16>()).transpose().map_err(|_| anyhow!("端口不对"))?;
            (h.to_string(), port.unwrap_or(limon_proto::DEFAULT_PORT))
        } else {
            match main.rsplit_once(':') {
                Some((h, p)) if !h.contains(':') => (h.to_string(), p.parse::<u16>().map_err(|_| anyhow!("端口不对"))?),
                _ => (main.to_string(), limon_proto::DEFAULT_PORT),
            }
        };
        if host.is_empty() {
            bail!("服务器地址格式不对");
        }
        Ok(ServerAddr { host, port, fingerprint })
    }

    fn host_for_url(&self) -> String {
        if self.host.contains(':') {
            format!("[{}]", self.host)
        } else {
            self.host.clone()
        }
    }

    pub fn base_url(&self) -> String {
        format!("https://{}:{}", self.host_for_url(), self.port)
    }

    pub fn ws_url(&self, path: &str) -> String {
        format!("wss://{}:{}{}", self.host_for_url(), self.port, path)
    }

    pub fn to_string_full(&self) -> String {
        let mut s = format!("{}:{}", self.host_for_url(), self.port);
        if let Some(f) = &self.fingerprint {
            s.push_str("#sha256-");
            s.push_str(f);
        }
        s
    }

    pub fn tls_config(&self) -> Arc<ClientConfig> {
        tls_config(self.fingerprint.clone())
    }

    /// 带固定指纹的 HTTP 客户端。
    pub fn http_client(&self, timeout: Option<Duration>) -> Result<reqwest::Client> {
        let mut cfg = (*self.tls_config()).clone();
        cfg.alpn_protocols = vec![b"h2".to_vec(), b"http/1.1".to_vec()];
        let mut b = reqwest::Client::builder()
            .use_preconfigured_tls(cfg)
            .user_agent(format!("Limon/{}", limon_proto::version()))
            .connect_timeout(Duration::from_secs(15))
            .pool_idle_timeout(Duration::from_secs(60));
        if let Some(t) = timeout {
            b = b.timeout(t);
        }
        b.build().context("创建 HTTP 客户端")
    }
}

#[allow(deprecated)]
fn provider() -> Arc<rustls::crypto::CryptoProvider> {
    Arc::new(rustls::crypto::ring::default_provider())
}

/// 系统 CA（内置 webpki 根）或固定指纹的 TLS 配置。
pub fn tls_config(fingerprint: Option<String>) -> Arc<ClientConfig> {
    let builder = ClientConfig::builder_with_provider(provider()).with_safe_default_protocol_versions().expect("tls versions");
    let cfg = match fingerprint {
        Some(fp) => builder
            .dangerous()
            .with_custom_certificate_verifier(Arc::new(PinnedVerifier { fingerprint: fp, provider: provider() }))
            .with_no_client_auth(),
        None => {
            let mut roots = rustls::RootCertStore::empty();
            roots.extend(webpki_roots::TLS_SERVER_ROOTS.iter().cloned());
            builder.with_root_certificates(roots).with_no_client_auth()
        }
    };
    Arc::new(cfg)
}

pub fn cert_fingerprint(der: &[u8]) -> String {
    hex::encode(Sha256::digest(der))
}

#[derive(Debug)]
struct PinnedVerifier {
    fingerprint: String,
    provider: Arc<rustls::crypto::CryptoProvider>,
}

impl ServerCertVerifier for PinnedVerifier {
    fn verify_server_cert(
        &self,
        end_entity: &CertificateDer<'_>,
        _intermediates: &[CertificateDer<'_>],
        _server_name: &ServerName<'_>,
        _ocsp: &[u8],
        _now: UnixTime,
    ) -> Result<ServerCertVerified, rustls::Error> {
        if cert_fingerprint(end_entity.as_ref()) == self.fingerprint {
            Ok(ServerCertVerified::assertion())
        } else {
            Err(rustls::Error::General("服务器证书指纹与地址里的不一致".into()))
        }
    }

    fn verify_tls12_signature(&self, message: &[u8], cert: &CertificateDer<'_>, dss: &DigitallySignedStruct) -> Result<HandshakeSignatureValid, rustls::Error> {
        rustls::crypto::verify_tls12_signature(message, cert, dss, &self.provider.signature_verification_algorithms)
    }

    fn verify_tls13_signature(&self, message: &[u8], cert: &CertificateDer<'_>, dss: &DigitallySignedStruct) -> Result<HandshakeSignatureValid, rustls::Error> {
        rustls::crypto::verify_tls13_signature(message, cert, dss, &self.provider.signature_verification_algorithms)
    }

    fn supported_verify_schemes(&self) -> Vec<SignatureScheme> {
        self.provider.signature_verification_algorithms.supported_schemes()
    }
}

pub type WsStream = tokio_tungstenite::WebSocketStream<tokio_tungstenite::MaybeTlsStream<tokio::net::TcpStream>>;

/// 连接 WebSocket，附带额外请求头。
pub async fn ws_connect(addr: &ServerAddr, path: &str, headers: &[(&'static str, String)]) -> Result<WsStream> {
    use tokio_tungstenite::tungstenite::client::IntoClientRequest;
    let mut req = addr.ws_url(path).into_client_request()?;
    for (k, v) in headers {
        req.headers_mut().insert(*k, v.parse().map_err(|_| anyhow!("请求头不对"))?);
    }
    req.headers_mut().insert("user-agent", format!("Limon/{}", limon_proto::version()).parse()?);
    let mut cfg = (*addr.tls_config()).clone();
    cfg.alpn_protocols = vec![b"http/1.1".to_vec()];
    let connector = tokio_tungstenite::Connector::Rustls(Arc::new(cfg));
    let ws_cfg = tokio_tungstenite::tungstenite::protocol::WebSocketConfig::default()
        .max_message_size(Some(32 << 20))
        .max_frame_size(Some(32 << 20));
    let (ws, _) = tokio::time::timeout(
        Duration::from_secs(20),
        tokio_tungstenite::connect_async_tls_with_config(req, Some(ws_cfg), false, Some(connector)),
    )
    .await
    .map_err(|_| anyhow!("连接服务器超时"))??;
    Ok(ws)
}

/// 把服务器的错误响应转成中文错误。
pub async fn api_error(resp: reqwest::Response) -> anyhow::Error {
    let status = resp.status();
    let text = resp.text().await.unwrap_or_default();
    match serde_json::from_str::<limon_proto::api::ApiErrorBody>(&text) {
        Ok(b) => ApiFailure { status: status.as_u16(), code: b.error.code, message: b.error.message }.into(),
        Err(_) => ApiFailure { status: status.as_u16(), code: "http".into(), message: format!("服务器返回 {status}") }.into(),
    }
}

#[derive(Debug, Clone)]
pub struct ApiFailure {
    pub status: u16,
    pub code: String,
    pub message: String,
}

impl std::fmt::Display for ApiFailure {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(&self.message)
    }
}

impl std::error::Error for ApiFailure {}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn parse_addr() {
        let fp = "a".repeat(64);
        let a = ServerAddr::parse(&format!("limon.example.com:9443#sha256-{fp}")).unwrap();
        assert_eq!(a.host, "limon.example.com");
        assert_eq!(a.port, 9443);
        assert_eq!(a.fingerprint.as_deref(), Some(fp.as_str()));
        let b = ServerAddr::parse("https://1.2.3.4/").unwrap();
        assert_eq!((b.host.as_str(), b.port, b.fingerprint), ("1.2.3.4", 8443, None));
        let c = ServerAddr::parse("[::1]:7000").unwrap();
        assert_eq!((c.host.as_str(), c.port), ("::1", 7000));
        assert_eq!(c.base_url(), "https://[::1]:7000");
        assert!(ServerAddr::parse("x#sha256-12").is_err());
    }
}
