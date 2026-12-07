//! 服务器密钥：TLS 证书、主密钥。首次启动生成，权限 0600。

use std::path::{Path, PathBuf};
use std::sync::Arc;

pub struct Keys {
    pub master: [u8; 32],
    /// 反向代理模式（明文 HTTP，由前面的 Nginx 等终结 TLS）时为 None
    pub tls: Option<Arc<rustls::ServerConfig>>,
    /// 反向代理模式时为空
    pub fingerprint: String,
    /// 是否自签证书（客户端地址要带指纹）
    pub self_signed: bool,
}

pub fn write_secret(path: &Path, data: &[u8]) -> anyhow::Result<()> {
    if let Some(p) = path.parent() {
        std::fs::create_dir_all(p)?;
    }
    std::fs::write(path, data)?;
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        std::fs::set_permissions(path, std::fs::Permissions::from_mode(0o600))?;
    }
    Ok(())
}

fn load_or<F: FnOnce() -> Vec<u8>>(path: &Path, gen: F) -> anyhow::Result<Vec<u8>> {
    if path.exists() {
        Ok(std::fs::read(path)?)
    } else {
        let v = gen();
        write_secret(path, &v)?;
        Ok(v)
    }
}

pub struct TlsSource {
    pub cert_path: Option<PathBuf>,
    pub key_path: Option<PathBuf>,
    /// 反向代理模式：不加载也不生成证书
    pub behind_proxy: bool,
}

impl Keys {
    pub fn load(data_dir: &Path, public_host: &str, tls_src: &TlsSource) -> anyhow::Result<Self> {
        let kd = data_dir.join("keys");
        std::fs::create_dir_all(&kd)?;
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            let _ = std::fs::set_permissions(&kd, std::fs::Permissions::from_mode(0o700));
        }
        let master_v = load_or(&kd.join("master.key"), || limon_crypto::random_bytes::<32>().to_vec())?;
        let master: [u8; 32] = master_v.as_slice().try_into().map_err(|_| anyhow::anyhow!("master.key 损坏"))?;
        if tls_src.behind_proxy {
            return Ok(Self { master, tls: None, fingerprint: String::new(), self_signed: false });
        }

        let (cert_pem, key_pem, self_signed) = match (&tls_src.cert_path, &tls_src.key_path) {
            (Some(c), Some(k)) => (std::fs::read(c)?, std::fs::read(k)?, false),
            _ => {
                let cp = kd.join("tls-cert.pem");
                let kp = kd.join("tls-key.pem");
                if !cp.exists() || !kp.exists() {
                    let mut names = vec!["localhost".to_string(), "127.0.0.1".to_string(), "::1".to_string()];
                    if !public_host.is_empty() && !names.contains(&public_host.to_string()) {
                        names.insert(0, public_host.to_string());
                    }
                    let ck = rcgen::generate_simple_self_signed(names)?;
                    write_secret(&cp, ck.cert.pem().as_bytes())?;
                    write_secret(&kp, ck.key_pair.serialize_pem().as_bytes())?;
                }
                (std::fs::read(&cp)?, std::fs::read(&kp)?, true)
            }
        };

        let certs: Vec<rustls::pki_types::CertificateDer<'static>> = rustls_pemfile::certs(&mut cert_pem.as_slice()).collect::<Result<_, _>>()?;
        let key = rustls_pemfile::private_key(&mut key_pem.as_slice())?.ok_or_else(|| anyhow::anyhow!("TLS 私钥文件里没有私钥"))?;
        let leaf = certs.first().ok_or_else(|| anyhow::anyhow!("TLS 证书文件为空"))?.to_vec();
        let fingerprint = limon_net::cert_fingerprint(&leaf);

        #[allow(deprecated)]
        let provider = Arc::new(rustls::crypto::ring::default_provider());
        let mut cfg = rustls::ServerConfig::builder_with_provider(provider)
            .with_protocol_versions(&[&rustls::version::TLS13])?
            .with_no_client_auth()
            .with_single_cert(certs, key)?;
        cfg.alpn_protocols = vec![b"h2".to_vec(), b"http/1.1".to_vec()];
        Ok(Self { master, tls: Some(Arc::new(cfg)), fingerprint, self_signed })
    }

    pub fn seal(&self, aad: &str, plain: &[u8]) -> String {
        limon_crypto::encrypt(&self.master, aad, plain)
    }

    pub fn open(&self, aad: &str, data: &str) -> anyhow::Result<String> {
        let v = limon_crypto::decrypt(&self.master, aad, data)?;
        Ok(String::from_utf8_lossy(&v).into_owned())
    }
}
