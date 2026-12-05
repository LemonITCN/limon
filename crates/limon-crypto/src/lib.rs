//! Limon 密码学工具（docs/security.md）。

use anyhow::{anyhow, bail, Result};
use base64::engine::general_purpose::{STANDARD as B64, URL_SAFE_NO_PAD as B64URL};
use base64::Engine;
use chacha20poly1305::aead::{Aead, KeyInit, Payload};
use chacha20poly1305::{ChaCha20Poly1305, Key, Nonce};
use ed25519_dalek::{Signature, Signer, SigningKey, Verifier, VerifyingKey};
use hkdf::Hkdf;
use rand::RngCore;
use sha2::{Digest, Sha256};
use zeroize::Zeroizing;

pub fn b64(data: &[u8]) -> String {
    B64.encode(data)
}

pub fn unb64(s: &str) -> Result<Vec<u8>> {
    B64.decode(s.trim()).or_else(|_| B64URL.decode(s.trim().trim_end_matches('='))).map_err(|e| anyhow!("base64: {e}"))
}

pub fn b64url(data: &[u8]) -> String {
    B64URL.encode(data)
}

pub fn random_bytes<const N: usize>() -> [u8; N] {
    let mut b = [0u8; N];
    rand::rngs::OsRng.fill_bytes(&mut b);
    b
}

/// 随机令牌（base64url，无填充）。
pub fn random_token(n: usize) -> String {
    let mut b = vec![0u8; n];
    rand::rngs::OsRng.fill_bytes(&mut b);
    b64url(&b)
}

pub fn sha256(data: &[u8]) -> [u8; 32] {
    Sha256::digest(data).into()
}

pub fn sha256_hex(data: &[u8]) -> String {
    hex::encode(sha256(data))
}

/// 常数时间比较。
pub fn ct_eq(a: &[u8], b: &[u8]) -> bool {
    if a.len() != b.len() {
        return false;
    }
    let mut r = 0u8;
    for (x, y) in a.iter().zip(b) {
        r |= x ^ y;
    }
    r == 0
}

// ---------- Ed25519 ----------

pub struct SignKey(SigningKey);

impl SignKey {
    pub fn generate() -> Self {
        SignKey(SigningKey::from_bytes(&random_bytes::<32>()))
    }
    pub fn from_bytes(b: &[u8]) -> Result<Self> {
        let arr: [u8; 32] = b.try_into().map_err(|_| anyhow!("签名私钥长度不对"))?;
        Ok(SignKey(SigningKey::from_bytes(&arr)))
    }
    pub fn from_b64(s: &str) -> Result<Self> {
        let v = Zeroizing::new(unb64(s)?);
        // 兼容 64 字节（私钥 + 公钥）格式
        let k = if v.len() == 64 { &v[..32] } else { &v[..] };
        Self::from_bytes(k)
    }
    pub fn to_bytes(&self) -> [u8; 32] {
        self.0.to_bytes()
    }
    pub fn public(&self) -> [u8; 32] {
        self.0.verifying_key().to_bytes()
    }
    pub fn sign(&self, msg: &[u8]) -> [u8; 64] {
        self.0.sign(msg).to_bytes()
    }
}

pub fn verify(public: &[u8], msg: &[u8], sig: &[u8]) -> Result<()> {
    let pk: [u8; 32] = public.try_into().map_err(|_| anyhow!("公钥长度不对"))?;
    let vk = VerifyingKey::from_bytes(&pk).map_err(|_| anyhow!("公钥无效"))?;
    let s: [u8; 64] = sig.try_into().map_err(|_| anyhow!("签名长度不对"))?;
    vk.verify(msg, &Signature::from_bytes(&s)).map_err(|_| anyhow!("签名不对"))
}

// ---------- X25519 密封盒 ----------

pub struct KxKey(x25519_dalek::StaticSecret);

impl KxKey {
    pub fn generate() -> Self {
        KxKey(x25519_dalek::StaticSecret::from(random_bytes::<32>()))
    }
    pub fn from_bytes(b: &[u8]) -> Result<Self> {
        let arr: [u8; 32] = b.try_into().map_err(|_| anyhow!("密钥交换私钥长度不对"))?;
        Ok(KxKey(x25519_dalek::StaticSecret::from(arr)))
    }
    pub fn to_bytes(&self) -> [u8; 32] {
        self.0.to_bytes()
    }
    pub fn public(&self) -> [u8; 32] {
        x25519_dalek::PublicKey::from(&self.0).to_bytes()
    }
}

fn seal_key(shared: &[u8; 32], eph_pub: &[u8; 32], recipient: &[u8; 32], info: &str) -> Zeroizing<[u8; 32]> {
    let mut salt = Vec::with_capacity(64);
    salt.extend_from_slice(eph_pub);
    salt.extend_from_slice(recipient);
    let hk = Hkdf::<Sha256>::new(Some(&salt), shared);
    let mut out = Zeroizing::new([0u8; 32]);
    hk.expand(info.as_bytes(), out.as_mut()).expect("hkdf");
    out
}

/// 用对方 X25519 公钥密封：`临时公钥(32) ‖ nonce(12) ‖ 密文`，再 base64。
pub fn seal(recipient_pub: &[u8], info: &str, plaintext: &[u8]) -> Result<String> {
    let rp: [u8; 32] = recipient_pub.try_into().map_err(|_| anyhow!("公钥长度不对"))?;
    let eph = x25519_dalek::StaticSecret::from(random_bytes::<32>());
    let eph_pub = x25519_dalek::PublicKey::from(&eph).to_bytes();
    let shared = Zeroizing::new(eph.diffie_hellman(&x25519_dalek::PublicKey::from(rp)).to_bytes());
    let key = seal_key(&shared, &eph_pub, &rp, info);
    let nonce = random_bytes::<12>();
    let ct = ChaCha20Poly1305::new(Key::from_slice(key.as_ref()))
        .encrypt(Nonce::from_slice(&nonce), plaintext)
        .map_err(|_| anyhow!("加密失败"))?;
    let mut out = Vec::with_capacity(44 + ct.len());
    out.extend_from_slice(&eph_pub);
    out.extend_from_slice(&nonce);
    out.extend_from_slice(&ct);
    Ok(b64(&out))
}

pub fn open(key: &KxKey, info: &str, sealed_b64: &str) -> Result<Zeroizing<Vec<u8>>> {
    let raw = unb64(sealed_b64)?;
    if raw.len() < 44 + 16 {
        bail!("密文太短");
    }
    let eph_pub: [u8; 32] = raw[..32].try_into().unwrap();
    let nonce = &raw[32..44];
    let shared = Zeroizing::new(key.0.diffie_hellman(&x25519_dalek::PublicKey::from(eph_pub)).to_bytes());
    let k = seal_key(&shared, &eph_pub, &key.public(), info);
    let pt = ChaCha20Poly1305::new(Key::from_slice(k.as_ref()))
        .decrypt(Nonce::from_slice(nonce), &raw[44..])
        .map_err(|_| anyhow!("解密失败"))?;
    Ok(Zeroizing::new(pt))
}

pub fn provider_key_info(agent_id: &str) -> String {
    format!("limon-provider-key-v1|{agent_id}")
}

// ---------- 主密钥对称加密 ----------

/// `nonce(12) ‖ 密文` base64。
pub fn encrypt(master: &[u8; 32], aad: &str, plaintext: &[u8]) -> String {
    let nonce = random_bytes::<12>();
    let ct = ChaCha20Poly1305::new(Key::from_slice(master))
        .encrypt(Nonce::from_slice(&nonce), Payload { msg: plaintext, aad: aad.as_bytes() })
        .expect("encrypt");
    let mut out = nonce.to_vec();
    out.extend_from_slice(&ct);
    b64(&out)
}

pub fn decrypt(master: &[u8; 32], aad: &str, data_b64: &str) -> Result<Zeroizing<Vec<u8>>> {
    let raw = unb64(data_b64)?;
    if raw.len() < 28 {
        bail!("密文太短");
    }
    let pt = ChaCha20Poly1305::new(Key::from_slice(master))
        .decrypt(Nonce::from_slice(&raw[..12]), Payload { msg: &raw[12..], aad: aad.as_bytes() })
        .map_err(|_| anyhow!("解密失败（主密钥不对或数据损坏）"))?;
    Ok(Zeroizing::new(pt))
}

// ---------- P-256 ECDSA（生物识别解锁） ----------

/// 校验 ECDSA P-256 SHA-256 签名。公钥可以是 65 字节未压缩点、33 字节压缩点或 SPKI DER；
/// 签名可以是 DER 或 64 字节 r‖s。
pub fn verify_p256(public: &[u8], msg: &[u8], sig: &[u8]) -> Result<()> {
    use p256::ecdsa::signature::Verifier as _;
    use p256::ecdsa::{Signature as PSig, VerifyingKey as PVk};
    use p256::pkcs8::DecodePublicKey;
    let vk = if public.len() == 65 || public.len() == 33 {
        PVk::from_sec1_bytes(public).map_err(|_| anyhow!("公钥无效"))?
    } else {
        PVk::from_public_key_der(public).map_err(|_| anyhow!("公钥无效"))?
    };
    let s = if sig.len() == 64 { PSig::from_slice(sig) } else { PSig::from_der(sig) }.map_err(|_| anyhow!("签名格式不对"))?;
    vk.verify(msg, &s).map_err(|_| anyhow!("签名不对"))
}

/// 规范化 P-256 公钥为 65 字节未压缩点（存库用）。
pub fn normalize_p256(public: &[u8]) -> Result<Vec<u8>> {
    use p256::pkcs8::DecodePublicKey;
    let vk = if public.len() == 65 || public.len() == 33 {
        p256::ecdsa::VerifyingKey::from_sec1_bytes(public).map_err(|_| anyhow!("公钥无效"))?
    } else {
        p256::ecdsa::VerifyingKey::from_public_key_der(public).map_err(|_| anyhow!("公钥无效"))?
    };
    Ok(vk.to_encoded_point(false).as_bytes().to_vec())
}

// ---------- 生物识别密钥（P-256 或 Windows Hello 的 RSA） ----------

/// 规范化生物识别公钥（存库用）：P-256 存 65 字节未压缩点；RSA（Windows Hello，2048–4096 位）存 SPKI DER。
pub fn normalize_bio_key(public: &[u8]) -> Result<Vec<u8>> {
    if let Ok(k) = normalize_p256(public) {
        return Ok(k);
    }
    use rsa::pkcs1::DecodeRsaPublicKey;
    use rsa::pkcs8::{DecodePublicKey, EncodePublicKey};
    use rsa::traits::PublicKeyParts;
    let k = rsa::RsaPublicKey::from_public_key_der(public).or_else(|_| rsa::RsaPublicKey::from_pkcs1_der(public)).map_err(|_| anyhow!("公钥无效（需要 P-256 或 RSA）"))?;
    let bits = k.n().bits();
    if !(2048..=4096).contains(&bits) {
        bail!("RSA 公钥需要 2048–4096 位");
    }
    Ok(k.to_public_key_der().map_err(|_| anyhow!("公钥无效"))?.as_bytes().to_vec())
}

/// 校验生物识别签名：65 字节公钥按 P-256 ECDSA，其余按 RSA PKCS#1 v1.5 SHA-256。
pub fn verify_bio(public: &[u8], msg: &[u8], sig: &[u8]) -> Result<()> {
    if public.len() == 65 || public.len() == 33 {
        return verify_p256(public, msg, sig);
    }
    use rsa::pkcs8::DecodePublicKey;
    use rsa::signature::Verifier as _;
    let k = rsa::RsaPublicKey::from_public_key_der(public).map_err(|_| anyhow!("公钥无效"))?;
    let vk = rsa::pkcs1v15::VerifyingKey::<sha2::Sha256>::new(k);
    let s = rsa::pkcs1v15::Signature::try_from(sig).map_err(|_| anyhow!("签名格式不对"))?;
    vk.verify(msg, &s).map_err(|_| anyhow!("签名不对"))
}

// ---------- 发布签名 ----------

/// 签名清单：对 `SHA256SUMS.txt` 原文签名，签名文件内容是 base64。
pub fn verify_release(public: &[u8], sums: &[u8], sig_b64: &str) -> Result<()> {
    verify(public, sums, &unb64(sig_b64)?)
}

/// 解析 `SHA256SUMS.txt`：`<hex>  <文件名>` 每行一个。
pub fn parse_sums(text: &str) -> Vec<(String, String)> {
    text.lines()
        .filter_map(|l| {
            let l = l.trim();
            let (h, n) = l.split_once(char::is_whitespace)?;
            let n = n.trim().trim_start_matches('*');
            if h.len() == 64 && !n.is_empty() {
                Some((h.to_lowercase(), n.to_string()))
            } else {
                None
            }
        })
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn sealed_box_roundtrip() {
        let k = KxKey::generate();
        let s = seal(&k.public(), "info", b"sk-secret").unwrap();
        assert_eq!(&open(&k, "info", &s).unwrap()[..], b"sk-secret");
        assert!(open(&k, "other", &s).is_err());
        assert!(open(&KxKey::generate(), "info", &s).is_err());
    }

    #[test]
    fn sign_verify() {
        let k = SignKey::generate();
        let sig = k.sign(b"hi");
        verify(&k.public(), b"hi", &sig).unwrap();
        assert!(verify(&k.public(), b"ho", &sig).is_err());
    }

    #[test]
    fn master_encrypt() {
        let m = random_bytes::<32>();
        let c = encrypt(&m, "providers:1", b"key");
        assert_eq!(&decrypt(&m, "providers:1", &c).unwrap()[..], b"key");
        assert!(decrypt(&m, "providers:2", &c).is_err());
    }

    #[test]
    fn p256_verify() {
        use p256::ecdsa::signature::Signer as _;
        let sk = p256::ecdsa::SigningKey::random(&mut rand::rngs::OsRng);
        let pk = sk.verifying_key().to_encoded_point(false).as_bytes().to_vec();
        let sig: p256::ecdsa::Signature = sk.sign(b"msg");
        verify_p256(&pk, b"msg", sig.to_der().as_bytes()).unwrap();
        verify_p256(&pk, b"msg", &sig.to_bytes()).unwrap();
        assert!(verify_p256(&pk, b"x", &sig.to_bytes()).is_err());
        assert_eq!(normalize_bio_key(&pk).unwrap(), pk);
        verify_bio(&pk, b"msg", sig.to_der().as_bytes()).unwrap();
    }

    #[test]
    fn rsa_bio_verify() {
        use rsa::pkcs8::EncodePublicKey;
        use rsa::signature::{SignatureEncoding, Signer as _};
        let sk = rsa::RsaPrivateKey::new(&mut rand::rngs::OsRng, 2048).unwrap();
        let spki = sk.to_public_key().to_public_key_der().unwrap().as_bytes().to_vec();
        let pk = normalize_bio_key(&spki).unwrap();
        let signer = rsa::pkcs1v15::SigningKey::<sha2::Sha256>::new(sk);
        let sig = signer.sign(b"limon-unlock-v1|t|n").to_vec();
        verify_bio(&pk, b"limon-unlock-v1|t|n", &sig).unwrap();
        assert!(verify_bio(&pk, b"other", &sig).is_err());
        let small = rsa::RsaPrivateKey::new(&mut rand::rngs::OsRng, 1024).unwrap();
        assert!(normalize_bio_key(small.to_public_key().to_public_key_der().unwrap().as_bytes()).is_err());
    }
}
